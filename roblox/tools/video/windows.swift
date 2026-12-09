// windows.swift [owner]: prints the windows (owner, id, bounds in points, whether on screen)
// whose owner name contains `owner`, as JSON lines; studio-record.ts finds Studio's with
// it. Window titles come back empty without Screen Recording permission.
import CoreGraphics
import Foundation

let want = CommandLine.arguments.count > 1 ? CommandLine.arguments[1].lowercased() : ""
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for window in list {
  let owner = window[kCGWindowOwnerName as String] as? String ?? ""
  guard want.isEmpty || owner.lowercased().contains(want) else { continue }
  let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
  let id = window[kCGWindowNumber as String] as? Int ?? 0
  let layer = window[kCGWindowLayer as String] as? Int ?? 0
  let onscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
  let name = window[kCGWindowName as String] as? String ?? ""
  print("{\"owner\":\"\(owner)\",\"id\":\(id),\"layer\":\(layer),\"onscreen\":\(onscreen),\"name\":\"\(name)\",\"x\":\(bounds["X"] ?? 0),\"y\":\(bounds["Y"] ?? 0),\"w\":\(bounds["Width"] ?? 0),\"h\":\(bounds["Height"] ?? 0)}")
}
