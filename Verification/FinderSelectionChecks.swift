// Run in a macOS desktop session with Accessibility permission.
// swiftc Sources/{Target,Shortcut,Personalization,Language,DictationList,DictationCorrection}.swift Verification/FinderSelectionChecks.swift -o /tmp/yuji-finder && /tmp/yuji-finder
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}
let now = { ProcessInfo.processInfo.systemUptime }

@main struct FinderSelectionChecks {
  @MainActor static func main() throws {
    guard AXIsProcessTrusted() else { throw VoiceError("Accessibility permission required") }
    let workspace = NSWorkspace.shared
    let previous = workspace.frontmostApplication
    let manager = FileManager.default
    let dir = manager.temporaryDirectory.appendingPathComponent("Yuji-Finder-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: dir) }
    let first = dir.appendingPathComponent("中文 #50% 📝.txt")
    let second = dir.appendingPathComponent("second.txt")
    let folder = dir.appendingPathComponent("folder", isDirectory: true)
    try Data("not an input".utf8).write(to: first)
    try Data().write(to: second)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    let version = NSPasteboard.general.changeCount

    func select(_ urls: [URL], matching predicate: (FinderSelection) -> Bool) throws -> FinderSelection {
      workspace.activateFileViewerSelecting(urls)
      let deadline = Date().addingTimeInterval(3)
      repeat {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if let value = FinderSelection.capture(in: workspace.frontmostApplication), predicate(value) {
          return value
        }
      } while Date() < deadline
      throw VoiceError("Finder selection did not match \(urls.map(\.lastPathComponent))")
    }
    defer {
      if workspace.frontmostApplication?.bundleIdentifier == "com.apple.finder" { previous?.activate() }
    }
    let locked = try select([first]) {
      if case .file(let path, _) = $0 { return path == (first as NSURL).fileReferenceURL()?.path }
      return false
    }
    _ = try select([second]) {
      if case .file(let path, _) = $0 { return path == (second as NSURL).fileReferenceURL()?.path }
      return false
    }
    guard case .file(let path, let originalVersion) = locked,
      path == (first as NSURL).fileReferenceURL()?.path, version == originalVersion
    else { throw VoiceError("The first input changed after selecting the second file") }
    _ = try select([first, second]) {
      if case .unavailable(let message) = $0 { return message.contains("只选中一个") }
      return false
    }
    _ = try select([folder]) {
      if case .unavailable(let message) = $0 { return message.contains("文件夹") }
      return false
    }
    precondition(FinderSelection.capture(in: .current) == nil)
    precondition(NSPasteboard.general.changeCount == version)
    print("PASS Finder path snapshot, special characters, multiple items, directory, and unchanged clipboard")
  }
}
