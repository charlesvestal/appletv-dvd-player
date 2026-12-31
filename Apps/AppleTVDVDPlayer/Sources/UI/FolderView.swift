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
                List(items, id: \.name) { item in
                    Button { open(item) } label: {
                        HStack {
                            Row(item.name, icon: item.isDirectory ? (location.share == nil ? "externaldrive" : "folder") : "opticaldisc")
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
            content = .items(try await list(location))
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

    private func open(_ item: SMBItem) {
        guard opening == nil else { return }
        let target = location.appending(item.name)
        guard item.isDirectory, target.share != nil, !target.path.isEmpty else {
            if item.isDirectory { library.path.append(target) } else { play(target) }
            return
        }
        // Look inside first. A folder with a disc plays at once.
        opening = item
        Task {
            defer { opening = nil }
            do {
                let isDisc = try await list(target).contains { $0.isDVDFile || $0.isDirectory && $0.name.uppercased() == "VIDEO_TS" }
                if isDisc { play(target) } else { library.path.append(target) }
            } catch {
                problem = error.explanation
            }
        }
    }

    private func play(_ location: Location) {
        guard let share = library.share(for: location) else { return }
        // VIDEO_TS says nothing. Use the name of the folder around it.
        let names = location.path.split(separator: "/").map(String.init)
        let title = names.last { !["VIDEO_TS", "VIDEO_TS.IFO"].contains($0.uppercased()) } ?? location.title
        PlayerViewController.present(Disc(location: location, title: title), share: share)
    }
}

/// A list row. The icons have a fixed width, so the names line up.
struct Row: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 24) {
            Image(systemName: icon).frame(width: 50)
            Text(title)
        }
    }
}

private extension SMBItem {
    var isDVDFile: Bool { !isDirectory && name.uppercased() == "VIDEO_TS.IFO" }
}
