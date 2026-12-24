import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if !ok { failures += 1; print("FAIL: \(name)") }
}
func at(_ hour: Int, _ minute: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: hour, minute: minute))!
}

var monitor = Monitor()
check(monitor.isDue(now: at(9)), "a script that never ran is due")
monitor.lastRun = at(9)
check(!monitor.isDue(now: at(9, 30)), "interval not elapsed")
check(monitor.isDue(now: at(10)), "interval elapsed")
monitor.repeats = .daily
monitor.hour = 9
monitor.lastRun = at(8)
check(!monitor.isDue(now: at(8, 30)), "daily before its time")
check(monitor.isDue(now: at(9)), "daily at its time")
monitor.lastRun = at(9)
check(!monitor.isDue(now: at(23)), "daily runs once")
monitor.paused = false
monitor.lastRun = at(8)
check(monitor.nextRun(after: at(8)) == at(9), "next daily run is today")
check(monitor.nextRun(after: at(10)) == at(9).addingTimeInterval(86_400), "next daily run is tomorrow")
monitor.repeats = .interval
monitor.minutes = 30
check(monitor.nextRun(after: at(8)) == at(8, 30), "next interval run")
check(monitor.nextRun(after: at(12)) == at(12), "overdue interval runs now")
monitor.repeats = .manual
check(monitor.nextRun() == nil, "manual has no next run")
monitor.repeats = .daily
monitor.paused = true
monitor.lastRun = nil
check(!monitor.isDue(), "paused is never due")

let items = parseItems("plain\n\n{\"title\":\"T\",\"url\":\"https://example.com\"}\n{broken")
check(items.map(\.headline) == ["plain", "T", "{broken"], "lines and JSON parse")

let pretty = parseItems("""
[
  {"id": 1, "name": "api", "status": "up", "ms": 12},
  {"id": 2, "name": "db", "description": "slow"},
  "text entry", 7
]
""")
check(pretty.map(\.headline) == ["api", "db", "text entry", "7"], "pretty printed array")
check(pretty[0].body == "ms: 12 · status: up", "other fields become the detail")
check(pretty[1].body == "slow", "description is the detail")
check(parseItems(#"{"results": [{"title": "a"}, {"title": "b"}]}"#).count == 2, "wrapped list")
check(parseItems("[]").isEmpty && parseItems(#"{"data": []}"#).isEmpty, "empty list has no results")
check(parseItems(#"{"ok": true, "count": 3}"#).map(\.headline) == ["count: 3 · ok: true"], "object without a title")
check(parseItems("{\"title\": \"a\"}\n{\"title\": \"b\"}").count == 2, "JSON lines")
check(parseItems("42").map(\.body) == ["42"], "a number is a line")
check(parseItems("[INFO] started").map(\.body) == ["[INFO] started"], "a log line with brackets")
check(newItems(parseItems(#"[{"id": 1, "name": "api", "ms": 99}]"#),
               since: parseItems(#"[{"id": 1, "name": "api", "ms": 12}]"#)).isEmpty, "same id is not new")
check(items[1].url == "https://example.com", "JSON link")
check(parseItems("a\nb\nc", limit: 2).count == 2, "result limit")
check(newItems(parseItems("a\nb"), since: parseItems("a")).map(\.body) == ["b"], "only new lines")
check(tail("aaa\nbbb\nccc", limit: 6) == "ccc", "trim at a line break")

let ok = runCommand("echo hi; echo warn >&2", in: NSTemporaryDirectory())
check(ok.output == "hi\n" && ok.errorOutput == "warn\n" && ok.error == nil, "successful command")
check(runCommand("echo boom >&2; exit 3", in: NSTemporaryDirectory()).error == "boom", "failed command")
check(runCommand("sleep 5", in: NSTemporaryDirectory(), timeout: 0.5).error?.hasPrefix("Timed out") == true, "timeout")

let storage = Storage(folder: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
var job = Monitor()
job.name = "job"
job.command = "echo one"
_ = try! storage.update { $0.monitors = [job] }
check(try! storage.perform(job.id)?.fresh.map(\.body) == ["one"], "first run announces its results")
check(try! storage.perform(job.id)?.fresh.isEmpty == true, "same results are not announced again")
_ = try! storage.update { $0.monitors[0].command = "echo one; echo two" }
check(try! storage.perform(job.id)?.fresh.map(\.body) == ["two"], "only the new line is announced")
check(storage.load().runs?[job.id.uuidString]?.count == 3, "runs are recorded")
check(try! storage.perform(UUID()) == nil, "unknown script is skipped")
check(!storage.isRunning(job.id), "lock is released after a run")

// Two writers must not lose each other's changes.
DispatchQueue.concurrentPerform(iterations: 40) { i in
    var extra = Monitor()
    extra.name = "extra \(i)"
    _ = try! storage.update { $0.monitors.append(extra) }
}
check(storage.load().monitors.count == 41, "concurrent saves all survive")
try? FileManager.default.removeItem(at: storage.folder)

var scheduled = Monitor()
scheduled.minutes = 15
let every = Schedules.agent(for: scheduled, executable: "/x", log: "/l")
check(every?["StartInterval"] as? Int == 900, "interval schedule")
check(every?["ProgramArguments"] as? [String] == ["/x", "--run", scheduled.id.uuidString], "agent arguments")
scheduled.repeats = .daily
check(Schedules.agent(for: scheduled, executable: "/x", log: "/l")?["StartCalendarInterval"] as? [String: Int]
      == ["Hour": 9, "Minute": 0], "daily schedule")
scheduled.paused = true
check(Schedules.agent(for: scheduled, executable: "/x", log: "/l") == nil, "paused has no agent")

print(failures == 0 ? "All tests passed" : "\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
