import Foundation
import Combine

enum ScriptPackageStatus: Equatable {
  case bundled, available, downloading(Double), installed, failed(String)
}

struct ScriptPackageIssue: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Prefer the signed runtime, then a verified local wheel. Concurrent tasks needing the
/// same missing module share one transfer, with independent cancellation.
@MainActor final class ScriptPackageManager: ObservableObject {
  static let shared = ScriptPackageManager()
  private let storage: ScriptPackageStorage
  private let bundled: Set<ScriptPackage>
  @Published private var states: [ScriptPackage: ScriptPackageStatus] = [:]
  private struct Transfer {
    let token = UUID()
    var job: Task<Void, Never>?
    var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
  }
  private var transfers: [ScriptPackage: Transfer] = [:]
  private var displayed: ScriptPackage?
  var onDownload: ((String, Double?) -> Void)?
  var onDownloadEnd: (() -> Void)?

  init(storage: ScriptPackageStorage = ScriptPackageStorage(), bundled: Set<ScriptPackage>? = nil) {
    self.storage = storage
    let office = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/YujiPython.app/Contents/Resources/lib/office")
    self.bundled = bundled ?? Set(ScriptPackage.allCases.filter {
      FileManager.default.isReadableFile(atPath: office.appendingPathComponent($0.rawValue + "/__init__.py").path)
    })
    for package in ScriptPackage.allCases {
      states[package] = self.bundled.contains(package) ? .bundled :
        storage.verifiedData(package) == nil ? .available : .installed
    }
  }

  func status(_ package: ScriptPackage) -> ScriptPackageStatus { states[package] ?? .available }

  func verifiedData(_ package: ScriptPackage) -> Data? {
    let data = storage.verifiedData(package)
    if data == nil && states[package] == .installed { states[package] = .available }
    return data
  }

  func require(_ package: ScriptPackage) async throws -> Data {
    try Task.checkCancellation()
    guard !bundled.contains(package) else { throw ScriptPackageIssue("该扩展已内置") }
    if let data = verifiedData(package) { return data }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if transfers[package] == nil { start(package) }
        transfers[package]?.waiters[id] = continuation
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let waiter = self.transfers[package]?.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if let transfer = self.transfers[package], transfer.waiters.isEmpty {
          transfer.job?.cancel()
          self.finish(package, token: transfer.token, result: .failure(CancellationError()))
        }
      }
    }
  }

  private func start(_ package: ScriptPackage) {
    var transfer = Transfer()
    let token = transfer.token
    transfer.job = Task { [weak self] in
      guard let self else { return }
      do {
        let data = try await storage.download(package) { [weak self] fraction in
          Task { @MainActor in
            guard let self, self.transfers[package]?.token == token,
              case .downloading(let old) = self.states[package], old < fraction else { return }
            self.states[package] = .downloading(fraction)
            if self.displayed == package { self.onDownload?(package.name, fraction) }
          }
        }
        try Task.checkCancellation()
        try await PythonSandbox.probe(package, wheel: data)
        guard transfers[package]?.token == token else { return }
        try storage.install(data, for: package)
        finish(package, token: token, result: .success(data))
      } catch {
        finish(package, token: token, result: .failure(error))
      }
    }
    transfers[package] = transfer
    states[package] = .downloading(0)
    if displayed == nil {
      displayed = package
      onDownload?(package.name, nil)
    }
  }

  private func finish(_ package: ScriptPackage, token: UUID, result: Result<Data, Error>) {
    guard transfers[package]?.token == token, let transfer = transfers.removeValue(forKey: package) else { return }
    let outcome: Result<Data, Error>
    switch result {
    case .success:
      states[package] = .installed
      outcome = result
    case .failure(is CancellationError):
      states[package] = .available
      outcome = result
    case .failure(let error):
      let message = "\(package.name) 下载或校验失败。\(error.localizedDescription)"
      states[package] = .failed(message)
      outcome = .failure(ScriptPackageIssue(message))
    }
    if displayed == package {
      displayed = transfers.keys.first
      if let next = displayed, case .downloading(let fraction) = states[next] {
        onDownload?(next.name, fraction)
      } else { onDownloadEnd?() }
    }
    for waiter in transfer.waiters.values { waiter.resume(with: outcome) }
  }
}
