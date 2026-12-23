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
monitor.paused = true
monitor.lastRun = nil
check(!monitor.isDue(), "paused is never due")

let items = parseItems("plain\n\n{\"title\":\"T\",\"url\":\"https://example.com\"}\n{broken")
check(items.map(\.headline) == ["plain", "T", "{broken"], "lines and JSON parse")
check(items[1].url == "https://example.com", "JSON link")
check(parseItems("a\nb\nc", limit: 2).count == 2, "result limit")
check(newItems(parseItems("a\nb"), since: parseItems("a")).map(\.body) == ["b"], "only new lines")
check(tail("aaa\nbbb\nccc", limit: 6) == "ccc", "trim at a line break")

let ok = runCommand("echo hi; echo warn >&2", in: NSTemporaryDirectory())
check(ok.output == "hi\n" && ok.errorOutput == "warn\n" && ok.error == nil, "successful command")
check(runCommand("echo boom >&2; exit 3", in: NSTemporaryDirectory()).error == "boom", "failed command")
check(runCommand("sleep 5", in: NSTemporaryDirectory(), timeout: 0.5).error?.hasPrefix("Timed out") == true, "timeout")

print(failures == 0 ? "All tests passed" : "\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
