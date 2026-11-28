// 冒烟用窗口探针（无需屏幕录制权限）
//   swift winprobe.swift lock        → 输出 locked=0|1
//   swift winprobe.swift <pid>       → 每个属于该进程、在屏幕上的普通层窗口输出一行 "<窗口号> <宽> <高>"
import CoreGraphics
import Foundation

let arg = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
if arg == "lock" {
    let d = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    let locked = (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    let onConsole = (d["kCGSSessionOnConsoleKey"] as? Bool) ?? true
    print("locked=\(locked || !onConsole ? 1 : 0)")
    exit(0)
}
guard let pid = Int32(arg) else { exit(2) }
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
    guard (w[kCGWindowLayer as String] as? Int) == 0 else { continue }
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let wd = (b["Width"] as? Double) ?? 0, ht = (b["Height"] as? Double) ?? 0
    if wd > 1 && ht > 1 { print("\(w[kCGWindowNumber as String] ?? 0) \(Int(wd)) \(Int(ht))") }
}
