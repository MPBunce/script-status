import AppKit
import SwiftUI

/// What the sheet shows about the chosen folder.
private struct FolderState {
    var problem: String?
    var remote: String?
    var files: [String] = []

    static func read(_ folder: String) -> FolderState {
        let sync = GitSync(folder: folder)
        if let problem = sync.problem { return FolderState(problem: problem) }
        return FolderState(remote: sync.remote, files: sync.files())
    }

    /// The repository's page, when the address is a GitHub one.
    var page: URL? {
        guard var address = remote else { return nil }
        address = address.replacingOccurrences(of: "git@github.com:", with: "https://github.com/")
        if address.hasSuffix(".git") { address.removeLast(4) }
        return address.hasPrefix("https://github.com/") ? URL(string: address) : nil
    }
}

struct GitHubSheet: View {
    /// Called after scripts may have changed, to reload them and their schedules.
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("syncFolder") private var folder = ""
    @State private var state = FolderState()
    @State private var name = "my-scripts"
    @State private var address = ""
    @State private var message = ""
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sync scripts with GitHub").font(.title3.bold())
            HStack {
                Text(folder.isEmpty ? "No folder chosen" : (folder as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(folder.isEmpty ? .secondary : .primary)
                Spacer()
                Button("Choose Folder…", action: choose)
            }

            if folder.isEmpty {
                Text("Pick the folder that holds your scripts. Only that folder is synced.").foregroundStyle(.secondary)
            } else if let problem = state.problem {
                Text(problem).foregroundStyle(.red)
            } else {
                GroupBox("\(state.files.count) file\(state.files.count == 1 ? "" : "s") to sync") {
                    ScrollView {
                        Text(state.files.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }
                    .frame(height: 90)
                }
                Text("Check the list for passwords or tokens written into a script. .env and key files are left out.")
                    .font(.caption).foregroundStyle(.secondary)

                if let remote = state.remote {
                    Text(remote).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    HStack {
                        Button("Sync") { perform(upload: true) { try $0.sync() } }.keyboardShortcut(.defaultAction)
                        Button("Pull") { perform(upload: false) { try $0.pull() } }
                        if let page = state.page { Button("Open on GitHub") { NSWorkspace.shared.open(page) } }
                        Spacer()
                        Button("Disconnect") { perform { $0.disconnect(); return "Disconnected. No files were removed." } }
                    }
                    Text("Sync saves your changes, pulls and then uploads. Commands, schedules, results and run history are included, so keep passwords out of commands and output.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        TextField("Repository name", text: $name)
                        Button("Create Private Repository") { let name = name; perform(upload: true) { try $0.create(name: name) } }
                    }
                    HStack {
                        TextField("Or an existing one: https://github.com/you/scripts", text: $address)
                        Button("Connect") { let address = address; perform(upload: false) { try $0.connect(address) } }
                            .disabled(address.isEmpty)
                    }
                }
            }

            if !message.isEmpty {
                Text(message).foregroundStyle(failed ? .red : .secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .disabled(busy)
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: refresh)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url.path
        message = ""
        refresh()
    }

    private func refresh() {
        guard !folder.isEmpty else { return }
        let folder = folder
        Task { state = await Task.detached { FolderState.read(folder) }.value }
    }

    /// Git can take a while, so it runs off the main thread.
    /// `upload` also shares the script list: true saves this Mac's changes, false only reads.
    private func perform(upload: Bool? = nil, _ work: @escaping @Sendable (GitSync) throws -> String) {
        busy = true
        message = ""
        let folder = folder
        Task {
            let result = await Task.detached { () -> (String, Bool, FolderState) in
                do {
                    let sync = GitSync(folder: folder)
                    var text = try work(sync)
                    if let upload {
                        let note = try ScriptList.share(sync, storage: .standard, upload: upload)
                        if !note.isEmpty { text += " " + note }
                    }
                    return (text, false, FolderState.read(folder))
                } catch {
                    return (error.localizedDescription, true, FolderState.read(folder))
                }
            }.value
            (message, failed, state) = result
            changed()
            busy = false
        }
    }
}
