import AppKit
import Foundation
import Network

enum NetworkInterruption {
  static func matches(_ error: Error) -> Bool {
    guard let error = error as? URLError else { return false }
    switch error.code {
    case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
      .cannotFindHost, .dnsLookupFailed, .timedOut, .resourceUnavailable:
      return true
    default:
      return false
    }
  }
}

/// Waits until the Mac is online again. A wake notification also shortens the
/// backoff, because networking often recovers just after the display turns on.
@MainActor
final class NetworkRecovery {
  private let monitor = NWPathMonitor()
  private var observer: NSObjectProtocol?
  private var online = false
  private var earliestRetry = Date.distantPast
  private var serverRetry = Date.distantPast

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      let online = path.status == .satisfied
      Task { @MainActor in self?.pathChanged(online) }
    }
    monitor.start(queue: DispatchQueue(label: "Yuji.network.recovery"))
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.woke() }
    }
  }

  func noteFailure() { earliestRetry = Date().addingTimeInterval(2) }

  func noteRateLimit(_ error: DownloadRateLimit) {
    serverRetry = max(Date().addingTimeInterval(2), error.retryAt ?? .distantPast)
  }

  func waitForConnection() async throws {
    while true {
      try Task.checkCancellation()
      if online, Date() >= max(earliestRetry, serverRetry) { return }
      try await Task.sleep(for: .milliseconds(500))
    }
  }

  func close() {
    monitor.cancel()
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observer = nil
  }

  private func pathChanged(_ online: Bool) {
    if online, !self.online { earliestRetry = Date().addingTimeInterval(0.5) }
    self.online = online
  }

  private func woke() { earliestRetry = Date().addingTimeInterval(0.5) }
}
