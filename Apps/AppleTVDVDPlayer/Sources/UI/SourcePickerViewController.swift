import UIKit

final class SourcePickerViewController: UIViewController {
    var onSourceSelected: ((DVDSource) -> Void)?

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private var servers: [SMBServer] = []
    private var browser: SMBServerBrowser?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Select DVD Source"
        view.backgroundColor = .black

        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ServerCell")
        view.addSubview(tableView)

        startBrowsing()
    }

    private func startBrowsing() {
        #if canImport(Network)
        Task { @MainActor in
            let transport = NWBrowserTransport()
            let b = SMBServerBrowser(transport: transport)
            self.browser = b
            b.startBrowsing()
            // Poll for updates (a real implementation would use Combine/observation)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let newServers = b.discoveredServers
                if newServers != self.servers {
                    self.servers = newServers
                    self.tableView.reloadData()
                }
            }
        }
        #endif
    }
}

extension SourcePickerViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        servers.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ServerCell", for: indexPath)
        let server = servers[indexPath.row]
        cell.textLabel?.text = server.name
        cell.detailTextLabel?.text = server.host
        return cell
    }
}

extension SourcePickerViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let server = servers[indexPath.row]

        // Present a share/folder browser for this server
        let alert = UIAlertController(title: "Connect to \(server.name)",
                                      message: "Enter the SMB share path (e.g. /Movies/MY_DISC/VIDEO_TS/)",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "/ShareName/Path/VIDEO_TS/"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self] _ in
            guard let path = alert.textFields?.first?.text, !path.isEmpty else { return }
            let urlString = "smb://\(server.host)\(path)"
            if let source = DVDSource(string: urlString) {
                self?.onSourceSelected?(source)
            }
        })
        present(alert, animated: true)
    }
}
