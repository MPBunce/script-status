import Foundation

struct SyncError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Keeps one folder of scripts in step with a private Git repository.
struct GitSync {
    let folder: URL

    init(folder: String) {
        self.folder = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).resolvingSymlinksInPath()
    }

    /// Never uploaded, whatever the folder holds.
    static let excluded = [".env", ".env.*", "*.env", "*.pem", "*.key", "*.p12", "id_rsa*", "id_ed25519*",
                           "*.log", ".DS_Store", "__pycache__/", "node_modules/", ".venv/"]

    /// Why this folder should not be synced, if it should not.
    var problem: String? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            return "That folder does not exist."
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let tooBroad = [URL(fileURLWithPath: "/"), home]
            + ["Desktop", "Documents", "Downloads", "Programming"].map { home.appendingPathComponent($0) }
        if tooBroad.contains(where: { $0.path == folder.path }) {
            return "Pick a folder that holds only your scripts. This one is too broad to upload."
        }
        if !isRepository, git("rev-parse --is-inside-work-tree").error == nil {
            let tracked = git("ls-files").output.split(separator: "\n").filter { $0 != ".gitkeep" }
            if !tracked.isEmpty { return "This folder is part of another repository. Pick a separate one." }
        }
        return nil
    }

    /// Whether the folder is the top of its own repository.
    var isRepository: Bool {
        let top = git("rev-parse --show-toplevel")
        return top.error == nil
            && URL(fileURLWithPath: top.output.trimmed).resolvingSymlinksInPath().path == folder.path
    }

    var remote: String? {
        guard isRepository else { return nil }
        let result = git("remote get-url origin")
        return result.error == nil ? result.output.trimmed : nil
    }

    /// The files a sync would hold.
    func files() -> [String] {
        let list = "ls-files --cached --others --exclude-standard"
        if isRepository {
            exclude()
            return git(list).output.split(separator: "\n").map(String.init)
        }
        // Look through a throwaway repository, so nothing is added to the folder yet.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        _ = run("git init -q --bare \(quoted(temporary.path))")
        try? Self.excluded.joined(separator: "\n").write(to: temporary.appendingPathComponent("info/exclude"),
                                                         atomically: true, encoding: .utf8)
        return git("--git-dir=\(quoted(temporary.path)) --work-tree=. ls-files --others --exclude-standard")
            .output.split(separator: "\n").map(String.init)
    }

    /// Makes a new private GitHub repository and uploads the folder to it.
    func create(name: String) throws -> String {
        guard name.range(of: "^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$", options: .regularExpression) != nil else {
            throw SyncError(message: "Use letters, numbers, dots, dashes and underscores in the name.")
        }
        try prepare()
        guard remote == nil else { throw SyncError(message: "This folder is already connected.") }
        try commit()
        guard git("rev-parse --verify -q HEAD").error == nil else {
            throw SyncError(message: "Add a script to the folder first.")
        }
        guard run("command -v gh").error == nil else {
            throw SyncError(message: "Creating a repository needs the GitHub CLI. Install it with “brew install gh”, run “gh auth login”, or create the repository on github.com and connect its address.")
        }
        try check(run("gh repo create \(quoted(name)) --private --source . --remote origin"))
        try check(git("push -u origin HEAD"))
        return "Created a private repository and uploaded your scripts."
    }

    /// Joins the folder to an existing repository, keeping the files on both sides.
    func connect(_ address: String) throws -> String {
        let address = address.trimmed
        guard !address.isEmpty, !address.hasPrefix("-") else { throw SyncError(message: "Enter the repository’s address.") }
        try requirePrivate(address)
        try prepare()
        guard remote == nil else { throw SyncError(message: "This folder is already connected.") }
        try check(git("remote add origin \(quoted(address))"))
        do {
            try check(git("fetch -q origin"))
            let head = git("ls-remote --symref origin HEAD").output
            if let line = head.split(separator: "\n").first(where: { $0.hasPrefix("ref: refs/heads/") }),
               let branch = line.dropFirst("ref: refs/heads/".count).split(separator: "\t").first.map(String.init),
               git("rev-parse --verify -q \(quoted("origin/" + branch))").error == nil {
                try commit()
                if git("rev-parse --verify -q HEAD").error == nil {
                    try check(git("branch -M \(quoted(branch))"))
                    try rebase(onto: "origin/" + branch)
                } else {
                    try check(git("checkout -q -B \(quoted(branch)) \(quoted("origin/" + branch))"))
                }
                try check(git("branch -q --set-upstream-to=\(quoted("origin/" + branch))"))
            }
        } catch {
            _ = git("remote remove origin")
            throw error
        }
        return "Connected. Press Sync to upload your changes."
    }

    /// Gets changes from the repository. Local edits are saved first.
    func pull() throws -> String {
        guard remote != nil else { throw SyncError(message: "Connect a repository first.") }
        exclude()
        try commit()
        try check(git("fetch -q origin"))
        let branch = git("symbolic-ref --short HEAD").output.trimmed
        let theirs = "origin/" + branch
        guard git("rev-parse --verify -q \(quoted(theirs))").error == nil else { return "Nothing to pull yet." }
        let before = git("rev-parse HEAD").output.trimmed
        try rebase(onto: theirs)
        return git("rev-parse HEAD").output.trimmed == before ? "Already up to date." : "Pulled the latest changes."
    }

    /// Pull, then upload.
    func sync() throws -> String {
        guard let address = remote else { throw SyncError(message: "Connect a repository first.") }
        try requirePrivate(address)
        _ = try pull()
        guard git("rev-parse --verify -q HEAD").error == nil else { return "Nothing to upload yet." }
        try check(git("push -q -u origin HEAD"))
        return "Your scripts are up to date on both sides."
    }

    /// Writes these files, commits them and pushes. Undone if the push fails.
    func upload(_ files: [(name: String, data: Data)]) throws {
        let urls = files.map { folder.appendingPathComponent($0.name) }
        let previous = urls.map { try? Data(contentsOf: $0) }
        let head = git("rev-parse --verify -q HEAD").output.trimmed
        do {
            for (url, file) in zip(urls, files) {
                try file.data.write(to: url, options: .atomic)
                try check(git("add -- \(quoted(file.name))"))
            }
            if git("diff --cached --quiet").error != nil {
                try check(git("commit -q -m 'Update script list and history'"))
            }
            try check(git("push -q -u origin HEAD"))
        } catch {
            _ = git(head.isEmpty ? "update-ref -d HEAD" : "reset -q \(quoted(head))")
            for (url, data) in zip(urls, previous) {
                if let data { try? data.write(to: url) } else { try? FileManager.default.removeItem(at: url) }
            }
            throw error
        }
    }

    func disconnect() { _ = git("remote remove origin") }

    // MARK: -

    private func prepare() throws {
        if let problem { throw SyncError(message: problem) }
        if !isRepository { try check(git("init -q -b main")) }
        exclude()
    }

    /// Written to the repository's own exclude file, so no file is added to the scripts.
    private func exclude() {
        let file = folder.appendingPathComponent(".git/info/exclude")
        let current = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = Set(current.split(separator: "\n").map(String.init))
        let missing = Self.excluded.filter { !lines.contains($0) }
        if missing.isEmpty { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (current + "\n" + missing.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private func commit() throws {
        try check(git("add -A"))
        if git("diff --cached --quiet").error != nil {
            try check(git("commit -q -m 'Update scripts'"))
        }
    }

    private func rebase(onto branch: String) throws {
        if git("rebase -q \(quoted(branch))").error != nil {
            _ = git("rebase --abort")
            throw SyncError(message: "The same file changed here and in the repository. Nothing was overwritten. Resolve it with git in \(folder.path).")
        }
    }

    /// Scripts are only uploaded to repositories that are not public.
    private func requirePrivate(_ address: String) throws {
        guard address.contains("github.com") else { return }
        let result = run("gh repo view \(quoted(address)) --json visibility -q .visibility")
        if result.output.trimmed == "PUBLIC" {
            throw SyncError(message: "That repository is public. Scripts only sync to private ones.")
        }
    }

    private typealias Result = (output: String, errorOutput: String, error: String?, code: Int32?)

    private func git(_ arguments: String) -> Result { run("git " + arguments) }

    private func run(_ command: String) -> Result {
        // Fail rather than wait for a password nobody can type.
        runCommand("export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1; " + command, in: folder.path)
    }

    private func check(_ result: Result) throws {
        guard let error = result.error else { return }
        let lines = result.errorOutput.split(separator: "\n").map(String.init)
        let cause = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
        throw SyncError(message: cause ?? error)
    }

    private func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
