import Foundation
import MLX

enum MLXPriority: Int, Comparable, Sendable {
  case high = 0
  case background = 1

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct MemoryProfile: Sendable {
  let physicalBytes: Int
  let cacheLimitBytes: Int
  let eagerWarmWriter: Bool
  let writerIdleSeconds: TimeInterval
  let speechIdleSeconds: TimeInterval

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
    let defaultMB = constrained ? 64 : 128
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
  private var waiters:
    [(priority: MLXPriority, seq: UInt64, continuation: CheckedContinuation<Void, Never>)] = []
  private var sequence: UInt64 = 0

  func run<T: Sendable>(
    priority: MLXPriority = .high,
    clearCacheAfter: Bool = false,
    _ work: @Sendable () async throws -> T
  ) async throws -> T {
    MemoryProfile.ensureApplied()
    try Task.checkCancellation()
    if busy {
      sequence &+= 1
      let seq = sequence
      await withCheckedContinuation { continuation in
        waiters.append((priority, seq, continuation))
        waiters.sort {
          $0.priority == $1.priority ? $0.seq < $1.seq : $0.priority < $1.priority
        }
      }
    } else {
      busy = true
    }
    defer {
      if clearCacheAfter { GPU.clearCache() }
      if waiters.isEmpty {
        busy = false
      } else {
        let next = waiters.removeFirst()
        next.continuation.resume()
      }
    }
    try Task.checkCancellation()
    return try await work()
  }
}
