import UIKit

final class SourcePickerViewController: UIViewController {
    var onSourceSelected: ((DVDSource) -> Void)?

    private let tableView = UITableView(frame: .zero, style: .grouped)

    // Hardcoded NAS config
    private static let nasHost = "vestnas"
    private static let nasShare = "Media"
    private static let nasUser = "charlesvestal"
    private static let nasPassword = ""
    private static let basePath = "downloads/Other/incoming"

    private let currentPath: String
    private let client: SMBClientProtocol?
    private var entries: [DirectoryEntry] = []

    private struct DirectoryEntry {
        let name: String
        let isDirectory: Bool
        let isPlayDVDAction: Bool
        var isISO: Bool { name.lowercased().hasSuffix(".iso") }
        var isVideoTS: Bool { isDirectory && name.uppercased() == "VIDEO_TS" }

        init(name: String, isDirectory: Bool, isPlayDVDAction: Bool = false) {
            self.name = name
            self.isDirectory = isDirectory
            self.isPlayDVDAction = isPlayDVDAction
        }
    }

    /// Root initializer — connects to NAS automatically.
    init() {
        self.currentPath = Self.basePath
        self.client = nil
        super.init(nibName: nil, bundle: nil)
    }

    /// Sub-directory initializer — reuses existing SMB connection.
    init(client: SMBClientProtocol, path: String, onSourceSelected: ((DVDSource) -> Void)?) {
        self.currentPath = path
        self.client = client
        self.onSourceSelected = onSourceSelected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = (currentPath as NSString).lastPathComponent
        view.backgroundColor = .black

        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
        view.addSubview(tableView)

        if client != nil {
            Task { await loadDirectory() }
        } else {
            connectAndBrowse()
        }
    }

    private func connectAndBrowse() {
        Task { @MainActor in
            do {
                let c = try await SMBClientFactory.createClient(
                    host: Self.nasHost, share: Self.nasShare,
                    username: Self.nasUser, password: Self.nasPassword)
                self.loadDirectoryWith(client: c)
            } catch {
                self.showError("Connection failed: \(error.localizedDescription)")
            }
        }
    }

    private func loadDirectoryWith(client: SMBClientProtocol) {
        Task { @MainActor in
            do {
                let items = try await client.contentsOfDirectory(atPath: currentPath)
                parseEntries(items)
                // Store client for pushing sub-directories
                objc_setAssociatedObject(self, &AssociatedKeys.client, client, .OBJC_ASSOCIATION_RETAIN)
            } catch {
                showError("Failed to list directory: \(error.localizedDescription)")
            }
        }
    }

    private func loadDirectory() async {
        guard let client else { return }
        do {
            let items = try await client.contentsOfDirectory(atPath: currentPath)
            parseEntries(items)
        } catch {
            showError("Failed to list directory: \(error.localizedDescription)")
        }
    }

    private func parseEntries(_ items: [[URLResourceKey: Any]]) {
        var newEntries: [DirectoryEntry] = []
        var hasVideoTSIFO = false

        for item in items {
            guard let name = item[.nameKey] as? String else { continue }
            if name == "." || name == ".." { continue }
            let isDir = (item[.isDirectoryKey] as? Bool) ?? false
            newEntries.append(DirectoryEntry(name: name, isDirectory: isDir))
            if name.uppercased() == "VIDEO_TS.IFO" { hasVideoTSIFO = true }
        }

        // Sort: folders first, then ISOs, then other files; alphabetical within each group
        newEntries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            if lhs.isISO != rhs.isISO { return lhs.isISO }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // If this directory contains VIDEO_TS.IFO, it's a DVD — add a play action at the top
        if hasVideoTSIFO {
            newEntries.insert(
                DirectoryEntry(name: "▶ Play DVD", isDirectory: false, isPlayDVDAction: true),
                at: 0)
        }

        self.entries = newEntries
        self.tableView.reloadData()
    }

    private var resolvedClient: SMBClientProtocol? {
        client ?? (objc_getAssociatedObject(self, &AssociatedKeys.client) as? SMBClientProtocol)
    }

    private func navigateTo(_ subpath: String) {
        guard let c = resolvedClient else { return }
        let vc = SourcePickerViewController(client: c, path: subpath, onSourceSelected: onSourceSelected)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func selectISO(name: String) {
        let isoPath = currentPath.isEmpty ? name : "\(currentPath)/\(name)"
        let source = DVDSource(
            kind: .iso,
            host: Self.nasHost,
            share: Self.nasShare,
            path: isoPath,
            user: Self.nasUser,
            password: Self.nasPassword
        )
        onSourceSelected?(source)
    }

    private func selectVideoTS(path: String) {
        let source = DVDSource(
            kind: .videoTSDirectory,
            host: Self.nasHost,
            share: Self.nasShare,
            path: path,
            user: Self.nasUser,
            password: Self.nasPassword
        )
        onSourceSelected?(source)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "Error", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

private struct AssociatedKeys {
    static var client = 0
}

extension SourcePickerViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        cell.accessoryType = .none

        let entry = entries[indexPath.row]
        cell.textLabel?.text = entry.name
        if entry.isPlayDVDAction || entry.isISO || entry.isVideoTS {
            cell.textLabel?.textColor = .systemBlue
        } else {
            cell.textLabel?.textColor = .white
        }
        if entry.isDirectory && !entry.isVideoTS {
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }
}

extension SourcePickerViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        let entry = entries[indexPath.row]
        if entry.isPlayDVDAction {
            selectVideoTS(path: currentPath)
        } else if entry.isVideoTS {
            let subpath = currentPath.isEmpty ? entry.name : "\(currentPath)/\(entry.name)"
            selectVideoTS(path: subpath)
        } else if entry.isDirectory {
            let subpath = currentPath.isEmpty ? entry.name : "\(currentPath)/\(entry.name)"
            navigateTo(subpath)
        } else if entry.isISO {
            selectISO(name: entry.name)
        }
    }
}
