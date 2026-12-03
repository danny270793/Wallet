import Foundation
import Network

/// Reports when the device gains or loses its connection.
public final class NetworkMonitor: Sendable {
  public let updates: AsyncStream<Bool>
  private let monitor: NWPathMonitor

  public init() {
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
    updates = stream
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
    monitor.start(queue: DispatchQueue(label: "wallet.network", qos: .utility))
    self.monitor = monitor
    continuation.onTermination = { _ in monitor.cancel() }
  }

  deinit { monitor.cancel() }
}
