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

// MARK: - Notifications

/// At most five banners per run, so a noisy command cannot flood the screen.
func banners(for items: [Item], from monitor: Monitor) -> [UNNotificationRequest] {
    guard monitor.style != .list else { return [] }
    var shown = Array(items.prefix(5))
    if items.count > 5 {
        shown[4] = Item(title: monitor.name, body: "\(items.count - 4) more in Script Status")
    }
    return shown.map { item in
        let content = UNMutableNotificationContent()
        content.title = item.title.isEmpty ? monitor.name : item.title
        content.body = item.body
        if monitor.style == .sound { content.sound = .default }
        if let url = item.url { content.userInfo = ["url": url] }
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }
}

/// Records in the scheduler log whether macOS allows banners, to explain ones that never show.
func logNotificationState(_ stamp: String) {
    let done = DispatchSemaphore(value: 0)
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
        center.getDeliveredNotifications { delivered in
            // 2 is authorized or enabled; alert style 0 is none, 1 banner, 2 alert.
            print("\(stamp) permission \(settings.authorizationStatus.rawValue), alerts \(settings.alertSetting.rawValue), "
                  + "style \(settings.alertStyle.rawValue), in Notification Center \(delivered.count): "
                  + delivered.map(\.request.content.title).joined(separator: ", "))
            done.signal()
        }
    }
    _ = done.wait(timeout: .now() + 10)
}

/// Waits a few seconds so there is time to look away from the app and watch for the banner.
func sendTestNotification() {
    let content = UNMutableNotificationContent()
    content.title = "Script Status test"
    content.body = "Notifications are working."
    content.sound = .default
    UNUserNotificationCenter.current().add(UNNotificationRequest(
        identifier: UUID().uuidString, content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)))
}

/// What launchd starts: run one script, announce what is new and exit. No window or menu bar item.
func runInBackground(_ id: UUID) {
    let stamp = Date().formatted(date: .abbreviated, time: .standard)
    do {
        guard Storage.standard.load().monitors.contains(where: { $0.id == id && !$0.paused }),
              let outcome = try Storage.standard.perform(id) else {
            print("\(stamp) \(id): skipped")
            return
        }
        let requests = banners(for: outcome.fresh, from: outcome.monitor)
        print("\(stamp) \(outcome.monitor.name): ran, \(requests.count) banner(s)")
        if !requests.isEmpty { logNotificationState(stamp) }
        for request in requests {
            let done = DispatchSemaphore(value: 0)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { print("\(stamp) banner failed: \(error.localizedDescription)") }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 10)
        }
        if !requests.isEmpty { logNotificationState(stamp) }
    } catch {
        print("\(stamp) \(id): could not save, \(error.localizedDescription)")
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    @Published var saved = Saved()
    @Published var running: Set<UUID> = []
    @Published var notificationsAllowed = true
    @Published var saveError: String?
    @Published var scheduleError: String?
    /// Unsaved edits, by script id.
    @Published var drafts: [UUID: Monitor] = [:]

    private let storage = Storage.standard
    private var started: Set<UUID> = []
    private var modified: Date?
    private var timer: Timer?

    /// Schedules point at the app's path, so they are only set up once it is installed.
    let installed = Bundle.main.bundlePath.hasPrefix("/Applications/")

    init() {
        saved = storage.load()
        syncSchedules()
        Task {
            let center = UNUserNotificationCenter.current()
            notificationsAllowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            // Catch up on anything missed while the Mac was off.
            saved.monitors.filter { $0.isDue() }.forEach { run($0.id) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Reloads after something else changed the scripts, and updates their schedules.
    func reload() {
        saved = storage.load()
        syncSchedules()
    }

    /// Picks up what background runs have done.
    func refresh() {
        let date = (try? FileManager.default.attributesOfItem(atPath: storage.file.path))?[.modificationDate] as? Date
        if date != modified {
            modified = date
            saved = storage.load()
        }
        let now = started.union(saved.monitors.map(\.id).filter { !started.contains($0) && storage.isRunning($0) })
        if now != running { running = now }
    }

    func refreshPermission() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAllowed = settings.authorizationStatus == .authorized
        }
    }

    func runs(of id: UUID) -> [Run] { saved.runs?[id.uuidString] ?? [] }

    /// The current results of a script: what its last successful run printed.
    func latest(of id: UUID) -> (run: Run?, previous: Run?) {
        let good = runs(of: id).filter { $0.error == nil }
        return (good.first, good.dropFirst().first)
    }

    func run(_ id: UUID) {
        guard !running.contains(id) else { return }
        started.insert(id)
        running.insert(id)
        let storage = storage
        Task {
            let result = await Task.detached { Result { try storage.perform(id) } }.value
            started.remove(id)
            running.remove(id)
            saved = storage.load()
            switch result {
            case .success(let outcome):
                if let outcome {
                    banners(for: outcome.fresh, from: outcome.monitor)
                        .forEach { UNUserNotificationCenter.current().add($0) }
                }
            case .failure(let error):
                saveError = error.localizedDescription
            }
        }
    }

    func edit(_ draft: Monitor) {
        let current = saved.monitors.first { $0.id == draft.id }
        drafts[draft.id] = draft == current ? nil : draft
    }

    func saveDraft(_ id: UUID) {
        guard var draft = drafts[id] else { return }
        draft.minutes = max(draft.minutes, 1)
        drafts[id] = nil
        upsert(draft)
    }

    /// A new script only runs by hand until a schedule is chosen and saved.
    func addScript() -> UUID {
        var monitor = Monitor()
        monitor.name = "New script"
        monitor.repeats = .manual
        if let folder = UserDefaults.standard.string(forKey: "syncFolder"), !folder.isEmpty {
            monitor.folder = folder
        }
        upsert(monitor)
        return monitor.id
    }

    private func upsert(_ monitor: Monitor) {
        change { saved in
            var monitor = monitor
            if let index = saved.monitors.firstIndex(where: { $0.id == monitor.id }) {
                // Run state may have moved on since editing began.
                let current = saved.monitors[index]
                monitor.lastRun = current.lastRun
                monitor.error = current.error
                monitor.paused = current.paused
                if monitor.name.isEmpty { monitor.name = current.name }
                saved.monitors[index] = monitor
            } else {
                saved.monitors.append(monitor)
            }
        }
        // A newly scheduled script runs once straight away.
        if saved.monitors.first(where: { $0.id == monitor.id })?.isDue() == true && !monitor.command.isEmpty {
            run(monitor.id)
        }
    }

    func delete(_ id: UUID) {
        drafts[id] = nil
        change { saved in
            saved.monitors.removeAll { $0.id == id }
            saved.runs?[id.uuidString] = nil
        }
    }

    func togglePause(_ id: UUID) {
        change { saved in
            guard let index = saved.monitors.firstIndex(where: { $0.id == id }) else { return }
            saved.monitors[index].paused.toggle()
        }
    }

    private func change(_ edit: (inout Saved) -> Void) {
        do {
            saved = try storage.update(edit)
            saveError = nil
            syncSchedules()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func syncSchedules() {
        guard installed, Storage.override == nil, let executable = Bundle.main.executablePath else { return }
        scheduleError = Schedules.sync(saved.monitors, executable: executable,
                                       log: storage.folder.appendingPathComponent("scheduler.log").path)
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

extension Monitor {
    func status(running: Bool) -> (label: String, icon: String, color: Color) {
        if running { return ("Running", "arrow.triangle.2.circlepath.circle.fill", .blue) }
        if paused { return ("Paused", "pause.circle.fill", .gray) }
        if error != nil { return ("Failed", "xmark.circle.fill", .red) }
        if lastRun == nil { return ("Not run yet", "circle.dashed", .gray) }
        return ("OK", "checkmark.circle.fill", .green)
    }

    var scheduleSummary: String {
        if paused { return "Paused" }
        switch repeats {
        case .manual: return "Runs only when you press Run"
        case .interval: return "Every \(minutes) min"
        case .daily:
            let time = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
            return "Daily at \(time.formatted(date: .omitted, time: .shortened))"
        }
    }

    var nextRunLabel: String? {
        guard let next = nextRun() else { return nil }
        let time = next.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(next) { return "Next run today \(time)" }
        if Calendar.current.isDateInTomorrow(next) { return "Next run tomorrow \(time)" }
        return "Next run \(next.formatted(date: .abbreviated, time: .shortened))"
    }

    var lastRunLabel: String {
        lastRun.map { "Last run \($0.formatted(.relative(presentation: .named)))" } ?? "Never run"
    }
}

/// One mark per recent run, oldest on the left.
struct RunStrip: View {
    let runs: [Run]
    var selected: UUID?
    var choose: ((UUID) -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(runs.reversed()) { run in
                let label = "\(run.date.formatted(date: .abbreviated, time: .shortened)): \(run.error == nil ? "OK" : "Failed")"
                let mark = Capsule().fill(run.error == nil ? Color.green : Color.red)
                    .frame(width: 6, height: 16)
                    .opacity(selected == nil || selected == run.id ? 1 : 0.35)
                if let choose {
                    Button { choose(run.id) } label: { mark.padding(.vertical, 2).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help(label).accessibilityLabel(label)
                } else {
                    mark.help(label).accessibilityLabel(label)
                }
            }
        }
    }
}

struct LinkButton: View {
    let url: String?

    var body: some View {
        if let url {
            Button { openWebLink(url) } label: { Image(systemName: "arrow.up.right.square") }
                .buttonStyle(.borderless).help(url).accessibilityLabel("Open link")
        }
    }
}

struct ScriptCard: View {
    @ObservedObject var store: Store
    let monitor: Monitor
    let open: () -> Void

    var body: some View {
        let running = store.running.contains(monitor.id)
        let status = monitor.status(running: running)
        let latest = store.latest(of: monitor.id)
        let items = latest.run?.items ?? []
        let fresh = latest.previous.map { newItems(items, since: $0.items) } ?? []
        let added = fresh.count
        let freshKeys = Set(fresh.map(\.key))
        let preview = fresh + items.filter { !freshKeys.contains($0.key) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: status.icon).foregroundStyle(status.color).accessibilityLabel(status.label)
                Button(action: open) { Text(monitor.name).font(.headline).lineLimit(1) }
                    .buttonStyle(.plain).help("Open")
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button { store.run(monitor.id) } label: { Image(systemName: "play.fill") }
                    .disabled(running || monitor.command.isEmpty).help("Run now").accessibilityLabel("Run")
            }
            Text([monitor.scheduleSummary, monitor.lastRunLabel, monitor.nextRunLabel].compactMap { $0 }
                .joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = monitor.error {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(2)
            }
            if latest.run != nil {
                HStack(spacing: 6) {
                    Text("\(items.count) result\(items.count == 1 ? "" : "s")").font(.callout.bold())
                    if added > 0 {
                        Text("\(added) new").font(.caption.bold()).foregroundStyle(.green)
                    }
                }
                ForEach(preview.prefix(3)) { item in
                    HStack {
                        Text(item.headline).font(.callout).lineLimit(1)
                        Spacer()
                        LinkButton(url: item.url)
                    }
                }
                if items.count > 3 {
                    Button("Show all \(items.count)", action: open).buttonStyle(.link).font(.caption)
                }
            }
            RunStrip(runs: store.runs(of: monitor.id))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Overview: View {
    @ObservedObject var store: Store
    let open: (UUID) -> Void

    var body: some View {
        if store.saved.monitors.isEmpty {
            ContentUnavailableView("No scripts yet", systemImage: "clock.arrow.circlepath",
                                   description: Text("Press New Script to set one up."))
        } else {
            let failed = store.saved.monitors.filter { $0.error != nil }.count
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(failed == 0 ? "No failures" : "\(failed) script\(failed == 1 ? "" : "s") failing")
                        .font(.title2.bold()).foregroundStyle(failed == 0 ? Color.primary : Color.red)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), alignment: .top)], spacing: 14) {
                        ForEach(store.saved.monitors) { monitor in
                            ScriptCard(store: store, monitor: monitor) { open(monitor.id) }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One line of a run, and how it changed since the run before.
struct ResultRow: Identifiable {
    let item: Item
    let change: String
    var id: UUID { item.id }
}

/// What the chosen run returned.
struct Response: View {
    let runs: [Run]
    let running: Bool
    @State private var chosen: UUID?
    @State private var tab = "Results"
    @State private var search = ""
    @State private var byTitle = false

    var body: some View {
        let run = runs.first { $0.id == chosen } ?? runs.first
        VStack(alignment: .leading, spacing: 0) {
            if let run {
                HStack(spacing: 8) {
                    if running {
                        ProgressView().controlSize(.small)
                        Text("Running…")
                    } else {
                        Image(systemName: run.error == nil ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(run.error == nil ? .green : .red)
                        Text(summary(run)).lineLimit(1)
                    }
                    Spacer()
                    RunStrip(runs: runs, selected: run.id) { chosen = $0 }
                }
                .padding(.horizontal).padding(.top, 10)
                Text(run.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal)
                HStack {
                    Picker("Response", selection: $tab) {
                        ForEach(["Results", "Raw", "Errors"], id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if tab == "Results" {
                        Toggle(isOn: $byTitle) { Image(systemName: "textformat.abc") }
                            .toggleStyle(.button).help("Sort by title").accessibilityLabel("Sort by title")
                        TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                    }
                }
                .padding(.horizontal).padding(.vertical, 8)
                if let error = run.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).padding(.horizontal).padding(.bottom, 8)
                }
                Divider()
                switch tab {
                case "Raw": text(run.output)
                case "Errors": text(run.errorOutput)
                default: results(for: run)
                }
            } else {
                ContentUnavailableView(running ? "Running…" : "No response yet", systemImage: "play.circle",
                                       description: Text("Press Run to see what the command returns."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A new run takes over from whichever past one was being viewed.
        .onChange(of: runs.first?.id) { _, _ in chosen = nil }
    }

    @ViewBuilder private func results(for run: Run) -> some View {
        var shown = rows(for: run)
        let _ = {
            if !search.isEmpty {
                shown = shown.filter { "\($0.item.headline) \($0.item.body)".localizedCaseInsensitiveContains(search) }
            }
            if byTitle {
                shown.sort { $0.item.headline.localizedStandardCompare($1.item.headline) == .orderedAscending }
            }
        }()
        if shown.isEmpty {
            Text(search.isEmpty ? "No results" : "Nothing matches the search")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(shown) { row in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.item.headline).textSelection(.enabled)
                        if !row.item.title.isEmpty && !row.item.body.isEmpty {
                            Text(row.item.body).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !row.change.isEmpty {
                        Text(row.change.uppercased()).font(.caption2.bold())
                            .foregroundStyle(row.change == "New" ? .green : .secondary)
                    }
                    LinkButton(url: row.item.url)
                }
                .padding(.vertical, 3)
                .opacity(row.change == "Gone" ? 0.5 : 1)
            }
        }
    }

    /// Compared with the closest earlier successful run; a failed run is not compared.
    private func rows(for run: Run) -> [ResultRow] {
        let results = run.items
        guard run.error == nil, let index = runs.firstIndex(where: { $0.id == run.id }),
              let previous = runs.dropFirst(index + 1).first(where: { $0.error == nil })
        else { return results.map { ResultRow(item: $0, change: "") } }
        let added = Set(newItems(results, since: previous.items).map(\.key))
        return results.map { ResultRow(item: $0, change: added.contains($0.key) ? "New" : "") }
            + newItems(previous.items, since: results).map { ResultRow(item: $0, change: "Gone") }
    }

    private func summary(_ run: Run) -> String {
        let exit = run.code.map { "Exit \($0)" } ?? (run.error == nil ? "OK" : "Failed")
        let count = run.items.count
        return "\(exit) · \(String(format: "%.1f", run.seconds)) s · \(count) result\(count == 1 ? "" : "s")"
    }

    private func text(_ value: String) -> some View {
        ScrollView {
            Text(value.isEmpty ? "(nothing printed)" : value).font(.body.monospaced())
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .frame(maxHeight: .infinity)
    }
}

struct OutputHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Print results to standard output").font(.headline)
            Text("One per line:")
            Text("Backup finished").font(.body.monospaced())
            Text("Or JSON, as lines or as one array:")
            Text(#"[{"id": 1, "title": "Build", "body": "Passed", "url": "https://…"}]"#).font(.caption.monospaced())
            Text("An id stops a result counting as new when other fields change. Send debug messages to standard error.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
        .padding()
        .frame(width: 380)
    }
}

/// Edits are held as a draft until saved, so a half-typed command is never run on schedule.
struct ScriptDetail: View {
    @ObservedObject var store: Store
    let monitor: Monitor
    @State private var showSettings = false
    @State private var showFormat = false
    @State private var confirmingDelete = false

    private var draft: Binding<Monitor> {
        Binding { store.drafts[monitor.id] ?? monitor } set: { store.edit($0) }
    }

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: draft.wrappedValue.hour, minute: draft.wrappedValue.minute,
                                  second: 0, of: Date()) ?? Date()
        } set: {
            draft.wrappedValue.hour = Calendar.current.component(.hour, from: $0)
            draft.wrappedValue.minute = Calendar.current.component(.minute, from: $0)
        }
    }

    var body: some View {
        let running = store.running.contains(monitor.id)
        let status = monitor.status(running: running)
        let edited = store.drafts[monitor.id] != nil
        let empty = draft.wrappedValue.command.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: status.icon).foregroundStyle(status.color).help(status.label)
                        .accessibilityLabel(status.label)
                    TextField("Name", text: draft.name).textFieldStyle(.plain).font(.title2.bold())
                    if edited {
                        Text("Edited").font(.caption).foregroundStyle(.orange)
                        Button("Revert") { store.drafts[monitor.id] = nil }
                        Button("Save") { store.saveDraft(monitor.id) }.keyboardShortcut("s")
                    }
                    Button(monitor.paused ? "Resume" : "Pause") { store.togglePause(monitor.id) }
                    Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete")
                }
                HStack {
                    TextField("Command, for example: node check.js", text: draft.command)
                        .textFieldStyle(.roundedBorder).font(.body.monospaced()).controlSize(.large)
                    Button {
                        store.saveDraft(monitor.id)
                        store.run(monitor.id)
                    } label: { Label("Run", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(running || empty)
                        .help("Save and run (⌘↩)")
                }
                HStack {
                    Text([monitor.scheduleSummary, monitor.nextRunLabel].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { showSettings.toggle() } label: {
                        Label("Settings", systemImage: showSettings ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.borderless)
                }
                if showSettings { settings }
            }
            .padding()
            Divider()
            Response(runs: store.runs(of: monitor.id), running: running)
        }
        .onAppear { showSettings = monitor.command.isEmpty }
        .confirmationDialog("Delete “\(monitor.name)”?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(monitor.id) }
        } message: {
            Text("Its schedule and run history are removed. The script file is not touched.")
        }
    }

    private var settings: some View {
        Grid(alignment: .leading, verticalSpacing: 10) {
            GridRow {
                Text("Run").foregroundStyle(.secondary)
                HStack {
                    Picker("Run", selection: draft.repeats) {
                        ForEach(Repeat.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                    if draft.wrappedValue.repeats == .interval {
                        TextField("Minutes", value: draft.minutes, format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 60)
                        Text("minutes")
                    }
                    if draft.wrappedValue.repeats == .daily {
                        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                            .labelsHidden().fixedSize()
                    }
                }
            }
            GridRow {
                Text("Output").foregroundStyle(.secondary)
                Button("What counts as a result?") { showFormat = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showFormat) { OutputHelp() }
            }
            GridRow {
                Text("Folder").foregroundStyle(.secondary)
                HStack {
                    TextField("Run in folder", text: draft.folder).textFieldStyle(.roundedBorder)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { draft.wrappedValue.folder = url.path }
                    }
                }
            }
            GridRow {
                Text("Notify").foregroundStyle(.secondary)
                HStack {
                    Picker("Notify with", selection: draft.style) {
                        ForEach(Style.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                    Toggle("Only new results", isOn: Binding {
                        draft.wrappedValue.replaces != false
                    } set: { draft.wrappedValue.replaces = $0 })
                }
            }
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
    @State private var selection: Page? = .overview
    @State private var showGitHub = false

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
                VStack(spacing: 0) {
                    Button { showGitHub = true } label: {
                        Label("GitHub", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                Button { selection = .script(store.addScript()) } label: {
                    Label("New Script", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                }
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
                if let error = store.scheduleError {
                    Label(error, systemImage: "calendar.badge.exclamationmark").foregroundStyle(.red).padding(10)
                }
                if !store.installed {
                    Label("Schedules only work once the app is in Applications. Run ./build.sh install.",
                          systemImage: "info.circle").padding(10)
                }
                if let error = store.saveError {
                    Label("Could not save: \(error)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).padding(10)
                }
                if let monitor = store.saved.monitors.first(where: { selection == .script($0.id) }) {
                    ScriptDetail(store: store, monitor: monitor)
                        .id(monitor.id)
                } else {
                    Overview(store: store) { selection = .script($0) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshPermission()
        }
        .sheet(isPresented: $showGitHub) { GitHubSheet { store.reload() } }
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
enum Launcher {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst() == ["--notifications"] {
            logNotificationState(Date().formatted(date: .abbreviated, time: .standard))
            return
        }
        if arguments.count == 3, arguments[1] == "--run", let id = UUID(uuidString: arguments[2]) {
            runInBackground(id)
        } else {
            ScriptStatusApp.main()
        }
    }
}

struct ScriptStatusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Script Status", id: "main") { MainView(store: store) }
            .defaultSize(width: 860, height: 560)
            .commands {
                CommandGroup(after: .appSettings) {
                    LoginToggle()
                    Button("Send Test Notification", action: sendTestNotification)
                }
            }
        MenuBarExtra {
            MenuContent(store: store)
        } label: {
            // A warning sign while any script is failing.
            Image(systemName: store.saved.monitors.contains { $0.error != nil } ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                .accessibilityLabel("Script Status")
        }
    }
}
