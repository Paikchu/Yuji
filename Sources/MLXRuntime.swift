import Foundation
import MLX

struct MemoryProfile: Sendable {
  let physicalBytes: Int
  let cacheLimitBytes: Int
  let eagerWarmWriter: Bool
  let writerIdleSeconds: TimeInterval
  let speechIdleSeconds: TimeInterval

  var physicalGB: Int { Self.gigabytes(from: physicalBytes) }

  static func gigabytes(from bytes: Int) -> Int {
    guard bytes > 0 else { return 0 }
    return Int((Double(bytes) / Double(1024 * 1024 * 1024)).rounded())
  }

  func shouldEagerWarmWriter(modelBytes: Int64) -> Bool {
    guard eagerWarmWriter else { return false }
    guard physicalBytes > 0, modelBytes > 0 else { return true }
    // Avoid pre-loading very large models (> 45% of unified memory) at app launch.
    return Double(modelBytes) <= Double(physicalBytes) * 0.45
  }

  static let shared = MemoryProfile.current()

  private static let applyOnce: Void = {
    GPU.set(cacheLimit: shared.cacheLimitBytes)
  }()

  static func ensureApplied() {
    _ = applyOnce
  }

  static func current(physicalBytes: Int = GPU.deviceInfo().memorySize) -> Self {
    let constrained = physicalBytes > 0 && physicalBytes <= 16 * 1024 * 1024 * 1024
    let envMB = ProcessInfo.processInfo.environment["YUJI_MLX_CACHE_LIMIT_MB"].flatMap(Int.init)
    let physicalGB = gigabytes(from: physicalBytes)
    let defaultMB: Int
    if constrained {
      defaultMB = 64
    } else if physicalGB >= 64 {
      defaultMB = 512
    } else if physicalGB >= 32 {
      defaultMB = 256
    } else {
      defaultMB = 128
    }
    let limitMB = max(0, envMB ?? defaultMB)
    return Self(
      physicalBytes: physicalBytes,
      cacheLimitBytes: limitMB * 1024 * 1024,
      eagerWarmWriter: !constrained,
      writerIdleSeconds: constrained ? 90 : 600,
      speechIdleSeconds: constrained ? 300 : 600
    )
  }
}

actor MLXExecutor {
  static let shared = MLXExecutor()
  private var busy = false
  private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
  private var nextWaiterID: UInt64 = 0

  func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
    MemoryProfile.ensureApplied()
    try Task.checkCancellation()
    if busy {
      let id = nextWaiterID
      nextWaiterID &+= 1
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
          else { waiters.append((id, continuation)) }
        }
      } onCancel: {
        Task { await self.cancelWaiter(id) }
      }
    } else {
      busy = true
    }
    defer {
      if waiters.isEmpty {
        busy = false
      } else {
        waiters.removeFirst().continuation.resume()
      }
    }
    try Task.checkCancellation()
    return try await work()
  }

  private func cancelWaiter(_ id: UInt64) {
    if let index = waiters.firstIndex(where: { $0.id == id }) {
      waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
  }
}
