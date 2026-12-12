// swiftc Sources/ScriptPackage.swift Verification/ScriptPackageChecks.swift -o /tmp/yuji-packages
// /tmp/yuji-packages --online   # Also download the pinned wheels to a disposable test directory.
import Foundation

private final class ProgressLog: @unchecked Sendable {
  private let lock = NSLock()
  private var previous = 0.0

  func append(_ fraction: Double) {
    lock.withLock {
      precondition(previous < fraction && fraction <= 1)
      previous = fraction
    }
  }

  var finished: Bool { lock.withLock { previous == 1 } }
}

@main struct ScriptPackageChecks {
  static func main() async throws {
    let manager = FileManager.default
    let scratch = manager.temporaryDirectory.appendingPathComponent("Yuji-Packages-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: scratch) }
    let directory = scratch.appendingPathComponent("cache", isDirectory: true)
    let storage = ScriptPackageStorage(directory: directory)
    for forbidden in ["other", "PYPDF", "../pypdf", "qrcode==8.2", "https://example.org/pkg.whl", "charset-normalizer"] {
      precondition(ScriptPackage(rawValue: forbidden) == nil)
    }
    for package in ScriptPackage.allCases {
      let source = package.sourceURL
      precondition(source.scheme == "https" && source.host == "files.pythonhosted.org")
      precondition(source.query == nil && source.fragment == nil && source.user == nil)
      precondition(source.lastPathComponent == "\(package.rawValue)-\(package.version)-py3-none-any.whl")
      precondition(storage.verifiedData(package) == nil)
      for invalid in [Data(), Data(count: package.byteCount), Data(count: package.byteCount + 1)] {
        do { try storage.install(invalid, for: package); fatalError("Invalid package installed") }
        catch { precondition(storage.verifiedData(package) == nil) }
      }
    }
    precondition(!manager.fileExists(atPath: directory.path))
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await storage.download(.qrcode) { _ in fatalError("Cancelled request progressed") }
    }
    do { _ = try await cancelled.value; fatalError("Cancelled request returned data") }
    catch is CancellationError {}
    print("PASS catalog boundaries, incorrect lengths and hashes, cancellation before networking")

    guard CommandLine.arguments.contains("--online") else { return }
    let interrupted = Task {
      try await storage.download(.pypdf) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    do { _ = try await interrupted.value; fatalError("Transfer ignored cancellation") }
    catch is CancellationError {}
    precondition(!manager.fileExists(atPath: directory.path))
    print("PASS cancellation during streaming leaves no partial files")
    for package in ScriptPackage.allCases {
      let progress = ProgressLog()
      let data = try await storage.download(package) { progress.append($0) }
      precondition(progress.finished && data.count == package.byteCount && storage.verifiedData(package) == nil)
      try storage.install(data, for: package)
      let reopened = ScriptPackageStorage(directory: directory)
      precondition(reopened.verifiedData(package) == data)
      var corrupted = data
      corrupted[0] ^= 1
      do { try storage.install(corrupted, for: package); fatalError("Corruption was accepted") }
      catch { precondition(reopened.verifiedData(package) == data) }
      let file = directory.appendingPathComponent(package.sourceURL.lastPathComponent)
      try corrupted.write(to: file)
      precondition(reopened.verifiedData(package) == nil)
      try storage.install(data, for: package)
      precondition(storage.verifiedData(package) == data)
      try storage.remove(package)
      try storage.remove(package)
      precondition(storage.verifiedData(package) == nil && !manager.fileExists(atPath: file.path))
      let outside = scratch.appendingPathComponent(package.name)
      try data.write(to: outside)
      try manager.createSymbolicLink(at: file, withDestinationURL: outside)
      precondition(storage.verifiedData(package) == nil)
      do { try storage.install(data, for: package); fatalError("Package symlink accepted") }
      catch { precondition(manager.fileExists(atPath: outside.path)) }
      try manager.removeItem(at: file)
      print("PASS \(package.name) \(package.version), \(data.count) bytes, offline reuse, tamper check and removal")
    }
  }
}
