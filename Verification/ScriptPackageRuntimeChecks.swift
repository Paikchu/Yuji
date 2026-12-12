// Run inside a temporary Check.app with YujiPython.app linked under Contents/Helpers.
// Default checks are offline. --online simulates a runtime missing the three pinned packages.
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
    manager.onDownload = { _, _ in fatalError("Bundled packages must not start a transfer") }
    precondition(ScriptPackage.allCases.allSatisfy { manager.status($0) == .bundled })
    let modules = try await PythonSandbox.run(allModules, input: payload, manager: manager)
    let document = try await PythonSandbox.run(pdf, input: payload, manager: manager)
    precondition(modules == payload && document == payload)
    precondition(!FileManager.default.fileExists(atPath: directory.path))
    print("PASS built-in PDF, QR and encoding packages work offline without a cache or network")

    let fallback = ScriptPackageManager(storage: storage, bundled: [])
    fallback.onDownload = { _, _ in fatalError("Unexpected package request") }
    let inert = """
      # from qrcode import make
      url = 'https://example.invalid/pypdf.whl'
      text = 'import charset_normalizer'
      def process(data): return data
      """
    let echo = try await PythonSandbox.run(inert, input: payload, manager: fallback)
    precondition(echo == payload)
    for other in ["import pypdf_extra", "import missing_package", "import https://example.invalid/qrcode"] {
      do {
        _ = try await PythonSandbox.run(other + "\ndef process(data): return data", input: nil, manager: fallback)
        fatalError("Accepted an unsupported import")
      } catch is ScriptDiagnostic {}
    }
    print("PASS comments, quoted URLs and non-catalog imports do not prompt")

    guard CommandLine.arguments.contains("--online") else { return }
    var downloads: [String] = []
    var ended = 0
    fallback.onDownload = { name, fraction in
      if fraction == nil { downloads.append(name) }
    }
    fallback.onDownloadEnd = { ended += 1 }
    let first = Task { try await fallback.require(.pypdf) }
    let second = Task { try await fallback.require(.pypdf) }
    await Task.yield()
    first.cancel()
    do { _ = try await first.value; fatalError("Cancelled waiter completed") }
    catch is CancellationError {}
    let bytes = try await second.value
    precondition(bytes == storage.verifiedData(.pypdf) && downloads == ["pypdf"] && ended == 1)
    let output = try await PythonSandbox.run(allModules, input: payload, manager: fallback)
    precondition(output == payload && Set(downloads) == Set(ScriptPackage.allCases.map(\.name)))
    precondition(downloads.count == 3 && ended == 3)
    let reopened = ScriptPackageManager(storage: storage, bundled: [])
    reopened.onDownload = { _, _ in fatalError("Cached packages must not download again") }
    let offline = try await PythonSandbox.run(allModules, input: payload, manager: reopened)
    precondition(offline == payload)
    print("PASS automatic sandboxed download, progress, shared waiters, cancellation and offline cache reuse")
  }
}
