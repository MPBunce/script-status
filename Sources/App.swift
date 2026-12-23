import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

func openWebLink(_ string: String?) {
    guard let string, let url = URL(string: string), ["http", "https"].contains(url.scheme?.lowercased())
    else { return }
    NSWorkspace.shared.open(url)
}

/// Shown in the menu bar menu and the app menu.
struct LoginToggle: View {
    var body: some View {
        Toggle("Open at Login", isOn: Binding {
            SMAppService.mainApp.status == .enabled
        } set: { on in
            if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        })
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var saved = Saved()
    @Published var running: Set<UUID> = []
    @Published var notificationsAllowed = true
    @Published var saveError: String?

    private let file: URL
    private var timer: Timer?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScriptStatus", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        file = support.appendingPathComponent("data.json")
        if let data = try? Data(contentsOf: file) {
            if let loaded = try? JSONDecoder().decode(Saved.self, from: data) {
                saved = loaded
            } else {
                // Keep an unreadable file instead of overwriting it on the next save.
                try? FileManager.default.moveItem(at: file, to: support.appendingPathComponent("data.unreadable.json"))
            }
        }
        Task {
            let center = UNUserNotificationCenter.current()
            notificationsAllowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            tick()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func refreshPermission() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAllowed = settings.authorizationStatus == .authorized
        }
    }

    func tick() {
        saved.monitors.filter { $0.isDue() }.forEach { run($0.id) }
    }

    func runs(of id: UUID) -> [Run] { saved.runs?[id.uuidString] ?? [] }

    /// The current results of a script: what its last successful run printed.
    func latest(of id: UUID) -> (run: Run?, previous: Run?) {
        let good = runs(of: id).filter { $0.error == nil }
        return (good.first, good.dropFirst().first)
    }

    func run(_ id: UUID) {
        guard !running.contains(id), let monitor = saved.monitors.first(where: { $0.id == id }) else { return }
        running.insert(id)
        let started = Date()
        Task {
            let result = await Task.detached { runCommand(monitor.command, in: monitor.folder) }.value
            running.remove(id)
            // The monitor may have been edited or deleted while it ran.
            guard let index = saved.monitors.firstIndex(where: { $0.id == id }) else { return }
            let current = saved.monitors[index]
            let items = parseItems(result.output)

            // Banners: new results only, unless the script asks for every line.
            var fresh: [Item] = []
            if current.replaces == false {
                fresh = items
            } else if result.error == nil {
                fresh = newItems(items, since: latest(of: id).run?.items ?? [])
            }
            // Report a failure once, not on every run while it stays broken.
            if let error = result.error, current.error == nil {
                fresh.insert(Item(title: "\(current.name) failed", body: error), at: 0)
            }

            saved.monitors[index].lastRun = Date()
            saved.monitors[index].error = result.error
            let record = Run(date: started, seconds: Date().timeIntervalSince(started), error: result.error,
                             output: tail(result.output), errorOutput: tail(result.errorOutput), results: items)
            var all = saved.runs ?? [:]
            all[id.uuidString] = Array(([record] + (all[id.uuidString] ?? [])).prefix(20))
            saved.runs = all
            save()
            notify(fresh, from: current)
        }
    }

    func upsert(_ monitor: Monitor) {
        if let index = saved.monitors.firstIndex(where: { $0.id == monitor.id }) {
            saved.monitors[index] = monitor
        } else {
            saved.monitors.append(monitor)
        }
        save()
        tick()
    }

    func delete(_ id: UUID) {
        saved.monitors.removeAll { $0.id == id }
        saved.runs?[id.uuidString] = nil
        save()
    }

    func togglePause(_ id: UUID) {
        guard let index = saved.monitors.firstIndex(where: { $0.id == id }) else { return }
        saved.monitors[index].paused.toggle()
        save()
    }

    private func save() {
        do {
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// At most five banners per run, so a noisy command cannot flood the screen.
    private func notify(_ items: [Item], from monitor: Monitor) {
        guard monitor.style != .list else { return }
        var shown = Array(items.prefix(5))
        if items.count > 5 {
            shown[4] = Item(title: monitor.name, body: "\(items.count - 4) more in Script Status")
        }
        for item in shown {
            let content = UNMutableNotificationContent()
            content.title = item.title.isEmpty ? monitor.name : item.title
            content.body = item.body
            if monitor.style == .sound { content.sound = .default }
            if let url = item.url { content.userInfo = ["url": url] }
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

// MARK: - Views

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let url = response.notification.request.content.userInfo["url"] as? String
        await MainActor.run { openWebLink(url) }
    }
}

struct Editor: View {
    @State var monitor: Monitor
    let save: (Monitor) -> Void
    @State private var testResult: String?
    @State private var testing = false
    @Environment(\.dismiss) private var dismiss

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: monitor.hour, minute: monitor.minute, second: 0, of: Date()) ?? Date()
        } set: {
            monitor.hour = Calendar.current.component(.hour, from: $0)
            monitor.minute = Calendar.current.component(.minute, from: $0)
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Form {
                TextField("Name", text: $monitor.name, prompt: Text("Disk space"))
                TextField("Command", text: $monitor.command, prompt: Text("node check.js"))
                    .font(.body.monospaced())
                HStack {
                    TextField("Run in folder", text: $monitor.folder)
                    Button("Choose…", action: chooseFolder)
                }
                Picker("Run", selection: $monitor.repeats) {
                    ForEach(Repeat.allCases, id: \.self) { Text($0.rawValue) }
                }
                if monitor.repeats == .interval {
                    TextField("Minutes between runs", value: $monitor.minutes, format: .number)
                }
                if monitor.repeats == .daily {
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                }
                Picker("Notify with", selection: $monitor.style) {
                    ForEach(Style.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle("Only notify about new results", isOn: Binding {
                    monitor.replaces != false
                } set: { monitor.replaces = $0 })
                Text("Each line the command prints is a result.")
                    .font(.caption).foregroundStyle(.secondary)
                if let testResult {
                    ScrollView {
                        Text(testResult).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 90)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Test", action: test).disabled(monitor.command.isEmpty || testing)
                    .help("Runs the command once without saving or notifying")
                if testing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    monitor.minutes = max(monitor.minutes, 1)
                    save(monitor)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(monitor.name.isEmpty || monitor.command.isEmpty)
            }
            .padding()
        }
        .frame(width: 500, height: 520)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { monitor.folder = url.path }
    }

    private func test() {
        testing = true
        testResult = nil
        let command = monitor.command, folder = monitor.folder
        Task {
            let result = await Task.detached { runCommand(command, in: folder) }.value
            testing = false
            let text = [result.error.map { "Failed: \($0)" }, result.output, result.errorOutput]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            testResult = text.isEmpty ? "Ran successfully and printed nothing." : tail(text, limit: 4_000)
        }
    }
}

extension Monitor {
    func status(running: Bool) -> (label: String, icon: String, color: Color) {
        if running { return ("Running", "arrow.triangle.2.circlepath.circle.fill", .blue) }
        if paused { return ("Paused", "pause.circle.fill", .gray) }
        if error != nil { return ("Failed", "xmark.circle.fill", .red) }
        if lastRun == nil { return ("Not run yet", "circle.dashed", .gray) }
        return ("OK", "checkmark.circle.fill", .green)
    }
}

struct RunList: View {
    let runs: [Run]
    @State private var selected: UUID?

    var body: some View {
        let shown = runs.first { $0.id == selected } ?? runs.first
        if let shown {
            HStack(spacing: 0) {
                List(runs, selection: $selected) { run in
                    Label {
                        VStack(alignment: .leading) {
                            Text(run.date.formatted(date: .abbreviated, time: .shortened))
                            Text("\(String(format: "%.1f", run.seconds)) s").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: run.error == nil ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(run.error == nil ? Color.green : Color.red)
                            .accessibilityLabel(run.error == nil ? "OK" : "Failed")
                    }
                }
                .frame(width: 190)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let error = shown.error { Text(error).foregroundStyle(.red) }
                        RunResults(run: shown, previous: previous(to: shown))
                        DisclosureGroup("Raw output") {
                            block("Output", shown.output).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !shown.errorOutput.isEmpty { block("Error output", shown.errorOutput) }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .background(Color(nsColor: .textBackgroundColor))
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView("No runs yet", systemImage: "clock", description: Text("Press Run to try this script."))
        }
    }

    /// The closest earlier run that succeeded; a failed one has no complete list to compare with.
    private func previous(to run: Run) -> Run? {
        guard let index = runs.firstIndex(where: { $0.id == run.id }) else { return nil }
        return runs.dropFirst(index + 1).first { $0.error == nil }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            Text(text.isEmpty ? "(nothing printed)" : text).font(.body.monospaced())
        }
    }
}

struct ItemRow: View {
    let item: Item
    var isNew = false

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.headline)
                if !item.title.isEmpty && !item.body.isEmpty {
                    Text(item.body).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isNew {
                Text("NEW").font(.caption2.bold()).foregroundStyle(.green)
            }
            if let url = item.url {
                Button { openWebLink(url) } label: { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(.borderless).help(url).accessibilityLabel("Open link")
            }
        }
    }
}

struct RunResults: View {
    let run: Run
    let previous: Run?

    var body: some View {
        let results = run.items
        let before = previous?.items ?? []
        // Compare only when both runs finished, so a failure does not look like everything vanished.
        let comparable = previous != nil && run.error == nil
        let added = comparable ? Set(newItems(results, since: before).map(\.key)) : []
        let gone = comparable ? newItems(before, since: results) : []

        VStack(alignment: .leading, spacing: 8) {
            Text("\(results.count) result\(results.count == 1 ? "" : "s")"
                 + (comparable ? " · \(added.count) new · \(gone.count) gone" : ""))
                .font(.headline)
            ForEach(results) { ItemRow(item: $0, isNew: added.contains($0.key)) }
            if !gone.isEmpty {
                Text("Gone since the run before").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(gone) { ItemRow(item: $0).opacity(0.5) }
            }
        }
    }
}

struct Overview: View {
    @ObservedObject var store: Store

    var body: some View {
        if store.saved.monitors.isEmpty {
            ContentUnavailableView("No scripts yet", systemImage: "terminal",
                                   description: Text("Press Add Script to set one up."))
        } else {
            List(store.saved.monitors) { monitor in
                Section(monitor.name) {
                    if let error = monitor.error {
                        Label(error, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    }
                    let items = store.latest(of: monitor.id).run?.items
                    ForEach(items ?? []) { ItemRow(item: $0) }
                    if items?.isEmpty != false && monitor.error == nil {
                        Text(items == nil ? "Not run yet" : "No results").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct ScriptDetail: View {
    @ObservedObject var store: Store
    let monitor: Monitor
    let edit: () -> Void
    @State private var tab = "Results"
    @State private var confirmingDelete = false

    var body: some View {
        let running = store.running.contains(monitor.id)
        let status = monitor.status(running: running)
        let latest = store.latest(of: monitor.id)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: status.icon).foregroundStyle(status.color).font(.title2)
                    Text(monitor.name).font(.title2.bold())
                    Spacer()
                    if running { ProgressView().controlSize(.small) }
                    Button { store.run(monitor.id) } label: { Label("Run", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).disabled(running)
                    Button(monitor.paused ? "Resume" : "Pause") { store.togglePause(monitor.id) }
                    Button("Edit", action: edit)
                    Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete")
                }
                Text("\(status.label) · \(monitor.scheduleLabel)"
                     + (monitor.lastRun.map { " · last run \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Command") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(monitor.command).font(.body.monospaced())
                        Text("in \((monitor.folder as NSString).abbreviatingWithTildeInPath)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Picker("View", selection: $tab) {
                    Text("Results").tag("Results")
                    Text("History").tag("History")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding()
            Divider()
            Group {
                if tab == "History" {
                    RunList(runs: store.runs(of: monitor.id))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let error = monitor.error {
                                Label("Last run failed: \(error). See History for details.", systemImage: "xmark.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            if let run = latest.run {
                                RunResults(run: run, previous: latest.previous)
                            } else {
                                Text("No successful run yet.").foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog("Delete “\(monitor.name)”?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(monitor.id) }
        } message: {
            Text("Its schedule, alerts and run history are removed. The script file is not touched.")
        }
    }
}

/// A List cannot select a row tagged nil, so Overview needs a value of its own.
enum Page: Hashable {
    case overview
    case script(UUID)
}

struct MainView: View {
    @ObservedObject var store: Store
    @State private var editing: Monitor?
    @State private var selection: Page? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Overview", systemImage: "square.grid.2x2")
                    .tag(Page.overview)
                Section("Scripts") {
                    ForEach(store.saved.monitors) { monitor in
                        let status = monitor.status(running: store.running.contains(monitor.id))
                        Label {
                            Text(monitor.name).lineLimit(1)
                        } icon: {
                            Circle().fill(status.color).frame(width: 8, height: 8)
                                .accessibilityLabel(status.label)
                        }
                        .help("\(status.label) · \(monitor.scheduleLabel)")
                        .tag(Page.script(monitor.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                Button { editing = Monitor() } label: {
                    Label("Add Script", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
        } detail: {
            VStack(spacing: 0) {
                if !store.notificationsAllowed {
                    HStack {
                        Label("Notifications are off for Script Status.", systemImage: "bell.slash.fill")
                        Spacer()
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .padding(10)
                    .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    .padding([.horizontal, .top], 10)
                }
                if let error = store.saveError {
                    Label("Could not save: \(error)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).padding(10)
                }
                if let monitor = store.saved.monitors.first(where: { selection == .script($0.id) }) {
                    ScriptDetail(store: store, monitor: monitor) { editing = monitor }
                        .id(monitor.id)
                } else {
                    Overview(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshPermission()
        }
        .sheet(item: $editing) { monitor in
            Editor(monitor: monitor) {
                store.upsert($0)
                selection = .script($0.id)
            }
        }
    }
}

struct MenuContent: View {
    @ObservedObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Script Status") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Run All Now") { store.saved.monitors.forEach { store.run($0.id) } }
        LoginToggle()
        Divider()
        ForEach(store.saved.monitors) { monitor in
            Menu(monitor.error == nil ? monitor.name : "\(monitor.name) (failed)") {
                ForEach(store.latest(of: monitor.id).run?.items.prefix(8).map { $0 } ?? []) { item in
                    Button(item.headline) { openWebLink(item.url) }
                }
                Divider()
                Button("Run Now") { store.run(monitor.id) }
            }
        }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }
}

@main
struct ScriptStatusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Script Status", id: "main") { MainView(store: store) }
            .defaultSize(width: 860, height: 560)
            .commands { CommandGroup(after: .appSettings) { LoginToggle() } }
        MenuBarExtra("Script Status", systemImage: "terminal") { MenuContent(store: store) }
    }
}
