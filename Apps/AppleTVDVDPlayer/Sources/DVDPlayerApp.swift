import SwiftUI

@main
struct DVDPlayerApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            ServersView()
                .environment(library)
                .preferredColorScheme(.dark)
                #if DEBUG
                .task {
                    // Play a disc from the Mac in the simulator, without a server.
                    guard let path = ProcessInfo.processInfo.environment["LOCAL_DISC"] else { return }
                    PlayerViewController.present(
                        Disc(location: Location(host: "", share: "", path: path), title: "Local Disc"), share: LocalFiles(), library: library)
                }
                #endif
        }
    }
}
