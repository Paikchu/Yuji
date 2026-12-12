// Run in a macOS desktop session with Accessibility permission.
// swiftc Sources/{Target,Shortcut,Personalization,Language}.swift Verification/FinderSelectionChecks.swift -o /tmp/yuji-finder && /tmp/yuji-finder
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}
let now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

@main struct FinderSelectionChecks {
  @MainActor static func main() async throws {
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
    let many = (0..<128).map { dir.appendingPathComponent("item-\($0).txt") }
    try Data("not an input".utf8).write(to: first)
    try Data().write(to: second)
    for file in many { try Data("test".utf8).write(to: file) }
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    let version = NSPasteboard.general.changeCount

    @MainActor func select(_ urls: [URL], matching predicate: (FinderSelection) -> Bool) async throws -> FinderSelection {
      workspace.activateFileViewerSelecting(urls)
      let deadline = Date().addingTimeInterval(6)
      repeat {
        try await Task.sleep(for: .milliseconds(50))
        if let value = await FinderSelection.capture(in: workspace.frontmostApplication), predicate(value) {
          return value
        }
      } while Date() < deadline
      throw VoiceError("Finder selection did not match \(urls.map(\.lastPathComponent))")
    }
    defer {
      if workspace.frontmostApplication?.bundleIdentifier == "com.apple.finder" { previous?.activate() }
    }
    @MainActor func files(_ urls: [URL]) async throws -> [String] {
      let expected = Set(urls.compactMap { ($0 as NSURL).fileReferenceURL()?.path })
      let result = try await select(urls) {
        guard case .files(let paths) = $0 else { return false }
        return paths.count == urls.count && Set(paths) == expected
      }
      guard case .files(let paths) = result else { throw VoiceError("Missing selection") }
      return paths
    }
    let firstSnapshot = try await files([first])
    let both = try await files([first, second])
    guard case .files(let repeated) = await FinderSelection.capture(in: workspace.frontmostApplication),
      repeated == both else { throw VoiceError("Finder order changed without a selection change") }
    let batch = try await files(many + [first, second])
    let cancelled = Task { await FinderSelection.capture(in: workspace.frontmostApplication) }
    cancelled.cancel()
    let cancelledSnapshot = await cancelled.value
    precondition(cancelledSnapshot == nil)
    let secondSnapshot = try await files([second])
    precondition(firstSnapshot != secondSnapshot && both.count == 2 && batch.count == many.count + 2)
    precondition(Set(firstSnapshot + secondSnapshot) == Set(both) && Set(batch).isSuperset(of: both))
    _ = try await select([first, folder]) {
      if case .unavailable(let message) = $0 { return message.contains("文件夹") }
      return false
    }
    let nonFinder = await FinderSelection.capture(in: .current)
    precondition(nonFinder == nil)
    precondition(NSPasteboard.general.changeCount == version)
    print("PASS Finder snapshot, special characters, stable order, \(batch.count) files, cancellation, mixed folder rejection and unchanged clipboard")
  }
}
