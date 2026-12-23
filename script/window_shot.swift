// Captures one of Clonewell's windows by its window ID (no focus change, no input).
//   swift script/window_shot.swift <output.png> [title-substring]
import CoreGraphics
import Foundation
let out = CommandLine.arguments[1]
let wanted = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let match = list.first {
    ($0[kCGWindowOwnerName as String] as? String) == "Clonewell" && ($0[kCGWindowLayer as String] as? Int) == 0
        && (wanted.isEmpty || (($0[kCGWindowName as String] as? String) ?? "").contains(wanted))
        && (($0[kCGWindowBounds as String] as? [String: Double])?["Width"] ?? 0) > 400
        && (($0[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0) > 300
}
guard let id = match?[kCGWindowNumber as String] as? Int else { print("no window"); exit(1) }
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
p.arguments = ["-l", "\(id)", "-o", "-x", out]
try p.run(); p.waitUntilExit()
print("captured window \(id)")
