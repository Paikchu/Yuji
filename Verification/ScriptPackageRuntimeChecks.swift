// Run inside a temporary Check.app with YujiPython.app linked under Contents/Helpers.
// Default checks are offline. --online explicitly grants the three pinned test downloads.
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main @MainActor struct ScriptPackageRuntimeChecks {
  static let pdf = """
    from pypdf import PdfWriter, PdfReader
    import io
    def process(data):
        buf = io.BytesIO()
        writer = PdfWriter()
        writer.add_blank_page(width=72, height=72)
        writer.write(buf)
        assert len(PdfReader(buf).pages) == 1
        return data
    """

  static let allModules = """
    import errno, io, socket, sys
    from pypdf.generic import DictionaryObject
    import qrcode
    from charset_normalizer import from_bytes
    def process(data):
        assert str(from_bytes(data).best()) == 'Yuji'
        assert not DictionaryObject()
        buf = io.BytesIO()
        qrcode.make(data).save(buf, format='PNG')
        assert buf.getvalue().startswith(b'\\x89PNG')
        assert not any('.whl' in item for item in sys.path)
        with socket.socket() as sock:
            assert sock.connect_ex(('127.0.0.1', 1)) in (errno.EPERM, errno.EACCES)
        return data
    """

  static func main() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("Yuji-Package-Runtime-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = ScriptPackageStorage(directory: directory)
    let manager = ScriptPackageManager(storage: storage)
    let payload = Data("Yuji".utf8)

    manager.present = { fatalError("Unexpected package request") }
    let inert = """
      # from qrcode import make
      url = 'https://example.invalid/pypdf.whl'
      text = 'import charset_normalizer'
      def process(data): return data
      """
    let echo = try await PythonSandbox.run(inert, input: payload, manager: manager)
    precondition(echo == payload)
    for other in ["import pypdf_extra", "import missing_package", "import https://example.invalid/qrcode"] {
      do {
        _ = try await PythonSandbox.run(other + "\ndef process(data): return data", input: nil, manager: manager)
        fatalError("Accepted an unsupported import")
      } catch is VoiceError {}
    }
    print("PASS comments, quoted URLs and non-catalog imports do not prompt")

    var presentations = 0
    manager.present = { presentations += 1 }
    for decline in [true, false] {
      let pending = Task { try await PythonSandbox.run(pdf, input: payload, manager: manager) }
      let deadline = ContinuousClock.now + .seconds(5)
      while manager.requested == nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(15))
      }
      precondition(manager.requested == .pypdf && manager.status(.pypdf) == .available)
      precondition(!FileManager.default.fileExists(atPath: directory.path))
      if decline { manager.decline() } else { pending.cancel() }
      do { _ = try await pending.value; fatalError("Ran before approval") }
      catch is CancellationError {}
      precondition(manager.requested == nil && manager.status(.pypdf) == .available)
    }
    precondition(presentations == 2)
    let expired = ScriptPackageManager(storage: storage, approvalTimeout: .milliseconds(100))
    expired.present = { presentations += 1 }
    do {
      _ = try await PythonSandbox.run(pdf, input: nil, manager: expired)
      fatalError("Request without approval did not expire")
    } catch let issue as ScriptPackageIssue { precondition(issue.localizedDescription.contains("超时")) }
    precondition(expired.requested == nil && presentations == 3)
    precondition(!FileManager.default.fileExists(atPath: directory.path))
    print("PASS missing import waits for approval, decline, task cancellation and timeout clean up")

    if CommandLine.arguments.contains("--online") {
      var approvals = Set<ScriptPackage>()
      manager.present = { [weak manager] in
        guard let manager, let package = manager.requested else { fatalError("Missing pending package") }
        precondition(approvals.insert(package).inserted && manager.status(package) == .available)
        manager.download(package)
      }
      var finished = false
      let pending = Task {
        defer { finished = true }
        return try await PythonSandbox.run(allModules, input: payload, manager: manager)
      }
      while !finished {
        if let package = manager.requested, case .failed(let message) = manager.status(package) {
          manager.decline()
          throw ScriptPackageIssue(message)
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      let output = try await pending.value
      precondition(output == payload && approvals == Set(ScriptPackage.allCases))
      print("PASS explicit approval downloads, probes, installs and resumes waiting script")
    } else if let flag = CommandLine.arguments.firstIndex(of: "--wheels"), flag + 1 < CommandLine.arguments.count {
      let source = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
      for package in ScriptPackage.allCases {
        let bytes = try Data(contentsOf: source.appendingPathComponent(package.sourceURL.lastPathComponent))
        try storage.install(bytes, for: package)
      }
    } else { return }

    let reopened = ScriptPackageManager(storage: storage)
    reopened.present = { fatalError("Installed packages must work offline") }
    precondition(ScriptPackage.allCases.allSatisfy { reopened.status($0) == .installed })
    let modules = try await PythonSandbox.run(allModules, input: payload, manager: reopened)
    let document = try await PythonSandbox.run(pdf, input: payload, manager: reopened)
    precondition(modules == payload && document == payload)
    reopened.remove(.pypdf)
    precondition(storage.verifiedData(.pypdf) == nil && reopened.status(.pypdf) == .available)
    reopened.present = { [weak reopened] in
      precondition(reopened?.requested == .pypdf)
      reopened?.decline()
    }
    do { _ = try await PythonSandbox.run(pdf, input: payload, manager: reopened); fatalError("Missing prompt after removal") }
    catch is CancellationError {}
    precondition(reopened.requested == nil)
    print("PASS offline reuse, PDF/QR/charset operations, network isolation and re-request after removal")
  }
}
