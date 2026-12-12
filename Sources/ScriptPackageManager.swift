import Foundation
import Combine

enum ScriptPackageStatus: Equatable {
  case available, downloading(Double), installed, failed(String)
}

struct ScriptPackageIssue: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Only an explicit action in the native window starts a download. The Python process never
/// supplies a URL or participates in the transfer, even when it requests a missing import.
@MainActor final class ScriptPackageManager: ObservableObject {
  static let shared = ScriptPackageManager()
  private let storage: ScriptPackageStorage
  private let approvalTimeout: Duration
  private var jobs: [ScriptPackage: Task<Void, Never>] = [:]
  private var tokens: [ScriptPackage: UUID] = [:]
  private var requests: [UUID: CheckedContinuation<Data, Error>] = [:]
  private var timeout: Task<Void, Never>?
  @Published private var states: [ScriptPackage: ScriptPackageStatus] = [:]
  @Published private(set) var requested: ScriptPackage?
  var present: (() -> Void)?

  init(storage: ScriptPackageStorage = ScriptPackageStorage(), approvalTimeout: Duration = .seconds(120)) {
    self.storage = storage
    self.approvalTimeout = approvalTimeout
    for package in ScriptPackage.allCases {
      states[package] = storage.verifiedData(package) == nil ? .available : .installed
    }
  }

  func status(_ package: ScriptPackage) -> ScriptPackageStatus { states[package] ?? .available }

  func verifiedData(_ package: ScriptPackage) -> Data? {
    let bytes = storage.verifiedData(package)
    if bytes == nil && states[package] == .installed {
      states[package] = .failed("本地扩展缺失或校验失败，请重新下载。")
    }
    return bytes
  }

  func require(_ package: ScriptPackage) async throws -> Data {
    try Task.checkCancellation()
    if let data = verifiedData(package) { return data }
    guard let present else { throw ScriptPackageIssue("缺少扩展 \(package.name)，请在设置中下载。") }
    guard requested == nil || requested == package else {
      throw ScriptPackageIssue("请先完成另一个扩展的下载确认。")
    }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        requests[id] = continuation
        if requested == nil {
          requested = package
          timeout = Task { [weak self, approvalTimeout] in
            do { try await Task.sleep(for: approvalTimeout) } catch { return }
            guard let self, !Task.isCancelled, self.requested == package else { return }
            self.resolve(.failure(ScriptPackageIssue("等待扩展下载超时，请下载后重试。")))
            self.cancel(package)
          }
          present()
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let item = self.requests.removeValue(forKey: id) else { return }
        item.resume(throwing: CancellationError())
        if self.requests.isEmpty { self.decline() }
      }
    }
  }

  func download(_ package: ScriptPackage) {
    guard jobs[package] == nil, states[package] != .installed else { return }
    let token = UUID()
    tokens[package] = token
    states[package] = .downloading(0)
    jobs[package] = Task { [weak self] in
      guard let self else { return }
      defer {
        if tokens[package] == token {
          jobs[package] = nil
          tokens[package] = nil
        }
      }
      do {
        let data = try await storage.download(package) { [weak self] value in
          Task { @MainActor in
            guard let self, self.tokens[package] == token,
              case .downloading(let previous) = self.states[package], value > previous else { return }
            self.states[package] = .downloading(value)
          }
        }
        try Task.checkCancellation()
        try await PythonSandbox.probe(package, wheel: data)
        guard tokens[package] == token else { return }
        try storage.install(data, for: package)
        states[package] = .installed
        if requested == package { resolve(.success(data)) }
      } catch {
        guard tokens[package] == token else { return }
        states[package] = .failed(error.localizedDescription)
      }
    }
  }

  func cancel(_ package: ScriptPackage) {
    tokens[package] = nil
    jobs.removeValue(forKey: package)?.cancel()
    states[package] = storage.verifiedData(package) == nil ? .available : .installed
    if requested == package { resolve(.failure(CancellationError())) }
  }

  func remove(_ package: ScriptPackage) {
    guard jobs[package] == nil else { return }
    do {
      try storage.remove(package)
      states[package] = .available
    } catch { states[package] = .failed(error.localizedDescription) }
  }

  func decline() {
    if let requested { cancel(requested) }
  }

  private func resolve(_ result: Result<Data, Error>) {
    timeout?.cancel()
    timeout = nil
    requested = nil
    let pending = requests
    requests.removeAll()
    for continuation in pending.values { continuation.resume(with: result) }
  }
}
