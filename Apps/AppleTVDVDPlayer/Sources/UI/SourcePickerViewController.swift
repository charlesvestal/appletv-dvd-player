import UIKit
import DVDPlaybackCore

final class SourcePickerViewController: UIViewController {
    var onSourceSelected: ((DVDSource) -> Void)?

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private var servers: [SMBServer] = []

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
    }
}

extension SourcePickerViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        servers.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ServerCell", for: indexPath)
        cell.textLabel?.text = servers[indexPath.row].name
        return cell
    }
}

extension SourcePickerViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // TODO: Browse selected server's shares, navigate to VIDEO_TS or ISO
        tableView.deselectRow(at: indexPath, animated: true)
    }
}
