import DVDNetwork
import SwiftUI

/// The servers on the network. The first screen.
struct ServersView: View {
    @Environment(Library.self) private var library
    @StateObject private var browser = SMBServerBrowser(transport: NWBrowserTransport())
    @State private var signIn: SignIn?
    @State private var showsHelp = false

    private struct SignIn: Identifiable {
        var id: String { host }
        var host = ""
    }

    /// Servers without a saved login.
    private var newServers: [SMBServer] {
        browser.discoveredServers.filter { library.login(for: $0.host) == nil }
    }

    var body: some View {
        @Bindable var library = library
        NavigationStack(path: $library.path) {
            List {
                if !library.places.isEmpty {
                    Section("Continue Watching") {
                        ForEach(library.places.prefix(5)) { place in
                            Button { play(place) } label: { Row(place.title, icon: "play.circle", detail: place.progress) }
                                .contextMenu {
                                    Button("Remove", role: .destructive) { library.forgetPlace(of: place.location) }
                                }
                        }
                    }
                }
                if !library.logins.isEmpty {
                    Section("Servers") {
                        ForEach(library.logins, id: \.host) { login in
                            NavigationLink(value: Location(host: login.host)) { Row(login.host, icon: "externaldrive.connected.to.line.below") }
                                .contextMenu {
                                    Button("Sign In Again") { signIn = SignIn(host: login.host) }
                                    Button("Remove", role: .destructive) { library.remove(login.host) }
                                }
                        }
                    }
                }
                Section("On Your Network") {
                    ForEach(newServers) { server in
                        Button { signIn = SignIn(host: server.host) } label: { Row(server.name, icon: "externaldrive") }
                    }
                    Button { signIn = SignIn() } label: { Row("Other Server…", icon: "plus") }
                }
                Section {
                    Button { showsHelp = true } label: { Row("Help and Licenses", icon: "questionmark.circle") }
                }
            }
            .navigationTitle("DVD Player")
            .navigationDestination(for: Location.self) { FolderView(location: $0) }
        }
        .fullScreenCover(isPresented: $showsHelp) { HelpView() }
        .fullScreenCover(item: $signIn) { SignInView(host: $0.host) }
        .onAppear { browser.startBrowsing() }
    }

    private func play(_ place: SavedPlace) {
        guard let share = library.share(for: place.location) else { return }
        PlayerViewController.present(place.disc, share: share, library: library, asks: false)
    }
}

struct SignInView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var host: String
    @State private var user = ""
    @State private var password = ""
    @State private var message: String?
    @State private var isBusy = false

    var body: some View {
        VStack(spacing: 30) {
            Text("Sign In").font(.title2)
            TextField("Server, such as nas.local", text: $host)
                .textContentType(.URL)
            TextField("User name (empty for guest)", text: $user)
                .textContentType(.username)
            SecureField("Password", text: $password)
                .textContentType(.password)
            Button(action: connect) {
                if isBusy { ProgressView() } else { Text("Connect") }
            }
            .disabled(host.isEmpty || isBusy)
            Text(message ?? " ").foregroundStyle(.secondary)
        }
        .autocorrectionDisabled()
        .frame(width: 900)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .onAppear { user = library.login(for: host)?.user ?? "" }
    }

    private func connect() {
        let login = SMBLogin(host: host.trimmingCharacters(in: .whitespaces),
                             user: user.trimmingCharacters(in: .whitespaces), password: password)
        isBusy = true
        message = nil
        Task {
            defer { isBusy = false }
            do {
                _ = try await login.shares()
                library.save(login)
                library.path = [Location(host: login.host)]
                dismiss()
            } catch {
                message = error.explanation
            }
        }
    }
}

extension Error {
    /// What to tell the viewer.
    var explanation: String {
        switch SMBProblem(self) {
        case .wrongPassword: return "The user name or password is wrong."
        case .noAccess: return "This user has no access."
        case .noSuchShare: return "The share does not exist any more."
        case .serverNotFound: return "The server was not found. Check its name, and that it is on."
        case nil: break
        }
        if (self as? URLError)?.code == .timedOut {
            return "The server does not answer. Check that it is on, and that this app may use the local network."
        }
        let error = self as NSError
        return "The server did not answer. (\(error.localizedFailureReason ?? error.localizedDescription))"
    }
}
