import DVDNetwork
import SwiftUI

/// Folders and discs. Choosing a disc plays it.
struct FolderView: View {
    @Environment(Library.self) private var library
    let location: Location

    private enum Content {
        case loading
        case items([SMBItem])
        case failed(String)
    }
    @State private var content = Content.loading
    @State private var opening: SMBItem?
    @State private var problem: String?
    /// The disc in each folder that has one.
    @State private var discs: [String: Disc] = [:]

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("Cannot Open This Folder", systemImage: "externaldrive.badge.xmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            case .items(let items) where items.isEmpty:
                // Something has to have focus, or Back does not work.
                ContentUnavailableView {
                    Label("No Discs Here", systemImage: "opticaldisc")
                } actions: {
                    Button("Reload") { Task { await load() } }
                }
            case .items(let items):
                List(items, id: \.self) { item in
                    Button { open(item) } label: {
                        HStack {
                            Row(discs[item.name] == nil ? item.name : item.name.asTitle, icon: icon(for: item),
                                detail: (discs[item.name]?.location).flatMap(library.savedPlace)?.progress)
                            Spacer()
                            if opening == item { ProgressView() }
                        }
                    }
                }
            }
        }
        .navigationTitle(location.title)
        .task { if case .loading = content { await load() } }
        .alert("Cannot Open This", isPresented: .init { problem != nil } set: { if !$0 { problem = nil } }) {} message: {
            Text(problem ?? "")
        }
    }

    private func load() async {
        content = .loading
        do {
            let items = try await list(location)
            content = .items(items)
            await findDiscs(in: items)
        } catch is CancellationError {
        } catch {
            content = .failed(error.explanation)
        }
    }

    private func list(_ location: Location) async throws -> [SMBItem] {
        guard let login = library.login(for: location.host) else { throw URLError(.userAuthenticationRequired) }
        guard let share = library.share(for: location) else {
            return try await login.shares().map { SMBItem(name: $0, isDirectory: true, size: 0) }
        }
        return try await share.list(location.path)
            .filter { !$0.name.hasPrefix(".") && ($0.isDirectory || $0.name.lowercased().hasSuffix(".iso")) || $0.isDVDFile }
            .sorted {
                $0.isDirectory != $1.isDirectory ? $0.isDirectory
                    : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    private func icon(for item: SMBItem) -> String {
        if location.share == nil { return "externaldrive" }
        return item.isDirectory && discs[item.name] == nil ? "folder" : "opticaldisc"
    }

    /// Mark the folders that are discs. Looks into one after another, to leave the server time.
    private func findDiscs(in items: [SMBItem]) async {
        guard location.share != nil else { return }
        for item in items where discs[item.name] == nil && !Task.isCancelled {
            discs[item.name] = item.isDirectory ? try? await disc(in: location.appending(item.name)) : disc(at: location.appending(item.name))
        }
    }

    /// The disc in a folder, if that is all it is for: a VIDEO_TS folder, or one ISO image.
    private func disc(in folder: Location) async throws -> Disc? {
        let items = try await list(folder)
        if items.contains(where: { $0.isDVDFile || $0.isDirectory && $0.name.uppercased() == "VIDEO_TS" }) { return disc(at: folder) }
        guard items.count == 1, let image = items.first, !image.isDirectory else { return nil }
        // The folder often has the better name, but not if it is something like "Disc 1".
        let title = folder.title.count > image.name.asTitle.count ? folder.title : image.name
        return Disc(location: folder.appending(image.name), title: title.asTitle)
    }

    private func disc(at location: Location) -> Disc {
        // VIDEO_TS says nothing. Use the name of the folder around it.
        let names = location.path.split(separator: "/").map(String.init)
        let title = names.last { !["VIDEO_TS", "VIDEO_TS.IFO"].contains($0.uppercased()) } ?? location.title
        return Disc(location: location, title: title.asTitle)
    }

    private func open(_ item: SMBItem) {
        guard opening == nil else { return }
        if let disc = discs[item.name] { return play(disc) }
        let target = location.appending(item.name)
        guard item.isDirectory, target.share != nil, !target.path.isEmpty else {
            if item.isDirectory { library.path.append(target) } else { play(disc(at: target)) }
            return
        }
        // Look inside first. A folder with a disc plays at once.
        opening = item
        Task {
            defer { opening = nil }
            do {
                if let disc = try await disc(in: target) { play(disc) } else { library.path.append(target) }
            } catch {
                problem = error.explanation
            }
        }
    }

    private func play(_ disc: Disc) {
        guard let share = library.share(for: disc.location) else { return }
        PlayerViewController.present(disc, share: share, library: library)
    }
}

/// A list row. The icons have a fixed width, so the names line up.
struct Row: View {
    let title: String
    let icon: String
    let detail: String?

    init(_ title: String, icon: String, detail: String? = nil) {
        self.title = title
        self.icon = icon
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 24) {
            Image(systemName: icon).frame(width: 50)
            Text(title)
            if let detail {
                Spacer()
                Text(detail).font(.caption).monospacedDigit().opacity(0.6)
            }
        }
    }
}

private extension String {
    /// Without the ending of an image, and with spaces for underscores.
    var asTitle: String {
        (lowercased().hasSuffix(".iso") ? String(dropLast(4)) : self).replacingOccurrences(of: "_", with: " ")
    }
}

private extension SMBItem {
    var isDVDFile: Bool { !isDirectory && name.uppercased() == "VIDEO_TS.IFO" }
}
