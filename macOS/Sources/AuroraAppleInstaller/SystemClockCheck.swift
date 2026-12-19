#if os(macOS)
  import Foundation
  import Network

  /// Errors raised by the lightweight SNTP datagram exchange.
  public enum SNTPError: Error, Equatable, Sendable {
    case timedOut
    case invalidResponse
  }

  /// Pure RFC 4330 SNTP v4 48-byte packet encoder and decoder.
  public enum SNTPPacket {
    public static let packetLength = 48
    /// Seconds between the NTP epoch (1900-01-01T00:00:00Z) and Unix epoch
    /// (1970-01-01T00:00:00Z).
    public static let ntpToUnixEpochOffset: TimeInterval = 2_208_988_800
    private static let ntpEraDuration: TimeInterval = 4_294_967_296

    /// Parsed server timing fields from a validated SNTP reply.
    public struct Response: Equatable, Sendable {
      public let stratum: UInt8
      public let receiveTime: Date
      public let transmitTime: Date

      public init(stratum: UInt8, receiveTime: Date, transmitTime: Date) {
        self.stratum = stratum
        self.receiveTime = receiveTime
        self.transmitTime = transmitTime
      }
    }

    /// Builds a 48-byte SNTP v4 client request (`LI=0`, `VN=4`, `Mode=3`).
    ///
    /// Places `transmitToken` big-endian in bytes 40..47 so the server echoes it in the
    /// Originate Timestamp field (bytes 24..31), preventing stale or spoofed UDP replies from
    /// matching this exchange.
    public static func makeRequest(transmitToken: UInt64) -> Data {
      var bytes = [UInt8](repeating: 0, count: packetLength)
      bytes[0] = 0x23
      var bigEndian = transmitToken.bigEndian
      withUnsafeBytes(of: &bigEndian) { raw in
        for index in 0..<8 {
          bytes[40 + index] = raw[index]
        }
      }
      return Data(bytes)
    }

    /// Parses and validates an RFC 4330 SNTP server response packet.
    ///
    /// Returns `nil` for truncated packets, unsynchronized servers (`LI=3` or stratum outside
    /// `1...15`), Kiss-o'-Death packets (stratum `0`), non-server modes, mismatched originate
    /// timestamps, or zeroed server timestamps.
    public static func parseResponse(
      _ data: Data,
      expectedOriginateToken: UInt64? = nil
    ) -> Response? {
      guard data.count >= packetLength else {
        return nil
      }
      let bytes = [UInt8](data.prefix(packetLength))
      let leapIndicator = (bytes[0] >> 6) & 0x03
      let version = (bytes[0] >> 3) & 0x07
      let mode = bytes[0] & 0x07
      let stratum = bytes[1]

      guard leapIndicator != 3,
        version == 3 || version == 4,
        mode == 4,
        (1...15).contains(stratum)
      else {
        return nil
      }

      if let expectedOriginateToken {
        let originate = readUInt64BigEndian(bytes, offset: 24)
        guard originate == expectedOriginateToken else {
          return nil
        }
      }

      guard let receiveTime = decodeTimestamp(bytes, offset: 32),
        let transmitTime = decodeTimestamp(bytes, offset: 40)
      else {
        return nil
      }

      return Response(
        stratum: stratum,
        receiveTime: receiveTime,
        transmitTime: transmitTime
      )
    }

    /// Encodes a `Date` into an 8-byte big-endian NTP 64-bit fixed-point timestamp.
    public static func encodeTimestamp(_ date: Date) -> Data {
      let ntpSeconds = date.timeIntervalSince1970 + ntpToUnixEpochOffset
      let wrapped = ntpSeconds.truncatingRemainder(dividingBy: ntpEraDuration)
      let positive = wrapped < 0 ? wrapped + ntpEraDuration : wrapped
      let wholeSeconds = positive.rounded(.down)
      let whole = UInt32(UInt64(wholeSeconds) & 0xFFFF_FFFF)
      let fractional = ((positive - wholeSeconds) * ntpEraDuration).rounded(.down)
      let fraction = UInt32(min(UInt64(UInt32.max), UInt64(max(0, fractional))))
      var bytes = [UInt8](repeating: 0, count: 8)
      var wholeBigEndian = whole.bigEndian
      var fractionBigEndian = fraction.bigEndian
      withUnsafeBytes(of: &wholeBigEndian) { raw in
        for index in 0..<4 {
          bytes[index] = raw[index]
        }
      }
      withUnsafeBytes(of: &fractionBigEndian) { raw in
        for index in 0..<4 {
          bytes[4 + index] = raw[index]
        }
      }
      return Data(bytes)
    }

    /// Decodes an 8-byte big-endian NTP 64-bit timestamp to `Date`.
    ///
    /// Uses standard NTP era disambiguation (MSB set for era 0: 1968-2036; MSB clear for era 1:
    /// 2036-2104) and returns `nil` for all-zero timestamps.
    public static func decodeTimestamp(_ bytes: [UInt8], offset: Int) -> Date? {
      guard offset >= 0, offset + 8 <= bytes.count else {
        return nil
      }
      let whole = readUInt32BigEndian(bytes, offset: offset)
      let fraction = readUInt32BigEndian(bytes, offset: offset + 4)
      guard whole != 0 || fraction != 0 else {
        return nil
      }
      let eraAdjustedSeconds =
        (whole & 0x8000_0000) != 0
        ? Double(whole)
        : Double(whole) + ntpEraDuration
      let unixSeconds =
        eraAdjustedSeconds - ntpToUnixEpochOffset + (Double(fraction) / ntpEraDuration)
      return Date(timeIntervalSince1970: unixSeconds)
    }

    private static func readUInt32BigEndian(_ bytes: [UInt8], offset: Int) -> UInt32 {
      (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
    }

    private static func readUInt64BigEndian(_ bytes: [UInt8], offset: Int) -> UInt64 {
      (UInt64(readUInt32BigEndian(bytes, offset: offset)) << 32)
        | UInt64(readUInt32BigEndian(bytes, offset: offset + 4))
    }
  }

  /// Sends one UDP datagram to `host:port` and returns the first reply within `timeout`.
  public protocol SNTPDatagramTransport: Sendable {
    func exchange(
      request: Data,
      host: String,
      port: UInt16,
      timeout: Duration
    ) async throws -> Data
  }

  /// Live UDP transport built on `Network.framework`.
  public struct NetworkSNTPDatagramTransport: SNTPDatagramTransport {
    public init() {}

    public func exchange(
      request: Data,
      host: String,
      port: UInt16,
      timeout: Duration
    ) async throws -> Data {
      guard let nwPort = NWEndpoint.Port(rawValue: port) else {
        throw SNTPError.invalidResponse
      }
      let connection = NWConnection(
        host: NWEndpoint.Host(host),
        port: nwPort,
        using: .udp
      )
      let queue = DispatchQueue(label: "\(InstallerProductIdentity.appIdentifier).sntp")
      let gate = ExchangeGate(connection: connection)

      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          gate.start(
            request: request,
            queue: queue,
            timeout: timeout,
            continuation: continuation
          )
        }
      } onCancel: {
        gate.finish(.failure(CancellationError()))
      }
    }
  }

  /// Serializes one-shot continuation resumption across receive, timeout, and cancellation.
  private final class ExchangeGate: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NWConnection
    private var continuation: CheckedContinuation<Data, any Error>?
    private var timeoutItem: DispatchWorkItem?
    private var finishedResult: Result<Data, any Error>?

    init(connection: NWConnection) {
      self.connection = connection
    }

    func start(
      request: Data,
      queue: DispatchQueue,
      timeout: Duration,
      continuation: CheckedContinuation<Data, any Error>
    ) {
      let alreadyFinished: Result<Data, any Error>? = lock.withLock {
        if let existing = finishedResult {
          return existing
        }
        self.continuation = continuation
        let item = DispatchWorkItem { [weak self] in
          self?.finish(.failure(SNTPError.timedOut))
        }
        self.timeoutItem = item
        let components = timeout.components
        let millis =
          Double(components.seconds) * 1_000.0
          + Double(components.attoseconds) / 1_000_000_000_000_000.0
        let delayMs = max(1, Int(millis.rounded()))
        queue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
        return nil
      }
      if let alreadyFinished {
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: alreadyFinished)
        return
      }
      connection.stateUpdateHandler = { [weak self] state in
        guard let self else { return }
        switch state {
        case .ready:
          self.connection.receiveMessage { [weak self] content, _, _, receiveError in
            guard let self else { return }
            if let receiveError {
              self.finish(.failure(receiveError))
            } else if let content, !content.isEmpty {
              self.finish(.success(content))
            } else {
              self.finish(.failure(SNTPError.invalidResponse))
            }
          }
          self.connection.send(
            content: request,
            completion: .contentProcessed { [weak self] sendError in
              if let sendError {
                self?.finish(.failure(sendError))
              }
            }
          )
        case .failed(let error):
          self.finish(.failure(error))
        case .waiting(let error):
          // Offline or no route: fail open right away instead of stalling startup.
          self.finish(.failure(error))
        case .cancelled:
          self.finish(.failure(CancellationError()))
        default:
          break
        }
      }
      connection.start(queue: queue)
    }

    func finish(_ result: Result<Data, any Error>) {
      let (pending, timer): (CheckedContinuation<Data, any Error>?, DispatchWorkItem?) =
        lock.withLock {
          guard finishedResult == nil else {
            return (nil, nil)
          }
          finishedResult = result
          let cont = continuation
          continuation = nil
          let item = timeoutItem
          timeoutItem = nil
          return (cont, item)
        }
      timer?.cancel()
      if let pending {
        connection.stateUpdateHandler = nil
        connection.cancel()
        pending.resume(with: result)
      }
    }
  }

  /// Outcome of comparing this Mac's clock against live SNTP servers.
  public enum SystemClockStatus: Equatable, Sendable {
    /// Clock agrees with SNTP time within `SystemClockCheck.skewThreshold`.
    case valid
    /// Clock differs from SNTP time beyond `SystemClockCheck.skewThreshold`.
    ///
    /// `skew` is `localTime - serverTime`: negative when this Mac's clock is in the past,
    /// positive when it is in the future.
    case skewed(skew: TimeInterval, server: String)
    /// No SNTP server could be reached or parsed (offline, UDP/123 blocked, or timeout).
    ///
    /// Strictly fail-open: never surfaced as a warning on its own.
    case unavailable

    public var isSkewed: Bool {
      if case .skewed = self {
        return true
      }
      return false
    }
  }

  /// Checks Mac clock accuracy via SNTP and classifies TLS certificate-date errors.
  ///
  /// Both mechanisms are strictly silent on Macs with a healthy clock so normal installs show
  /// zero extra UI noise.
  public enum SystemClockCheck {
    /// Primary and fallback public SNTP servers (UDP/123).
    public static let defaultServers = ["time.nist.gov", "time.apple.com"]
    public static let ntpPort: UInt16 = 123
    public static let defaultTimeout: Duration = .milliseconds(2_500)
    /// Minimum absolute clock offset (10 minutes) before alerting the user.
    public static let skewThreshold: TimeInterval = 10 * 60
    /// Discard samples whose round-trip time exceeds 10 seconds.
    public static let maxRoundTripDelay: TimeInterval = 10

    /// Underlying SSL/Security status codes that indicate a certificate validity-date mismatch.
    ///
    /// Covers `errSSLCertExpired` (`-9814`), `errSSLCertNotYetValid` (`-9815`),
    /// `errSSLPeerCertExpired` (`-9828`), and `errSecCertificateExpired` (`-67818`).
    private static let certificateDateStatusCodes: Set<Int> = [
      -9814, -9815, -9828, -67818,
    ]

    /// `kCFStreamErrorDomainSSL` (`3`), matched numerically without deprecated symbols.
    private static let cfStreamErrorDomainSSL = 3

    /// Queries `servers` in order over SNTP v4 and returns whether the Mac's clock is skewed.
    ///
    /// Fails open (`.unavailable`) if all servers time out, fail, or return unusable replies,
    /// so offline Macs or networks that block UDP/123 never get a false warning.
    public static func check(
      servers: [String] = defaultServers,
      port: UInt16 = ntpPort,
      timeout: Duration = defaultTimeout,
      threshold: TimeInterval = skewThreshold,
      transport: any SNTPDatagramTransport = NetworkSNTPDatagramTransport(),
      now: @Sendable () -> Date = { Date() },
      makeToken: @Sendable () -> UInt64 = { UInt64.random(in: 1...UInt64.max) }
    ) async -> SystemClockStatus {
      for server in servers {
        if Task.isCancelled {
          return .unavailable
        }
        let token = makeToken()
        let request = SNTPPacket.makeRequest(transmitToken: token)
        let localSend = now()
        guard
          let response = try? await transport.exchange(
            request: request,
            host: server,
            port: port,
            timeout: timeout
          )
        else {
          continue
        }
        let localReceive = now()
        let roundTrip = localReceive.timeIntervalSince(localSend)
        guard roundTrip >= 0, roundTrip <= maxRoundTripDelay,
          let sample = SNTPPacket.parseResponse(response, expectedOriginateToken: token)
        else {
          continue
        }
        let localMidpoint = localSend.addingTimeInterval(roundTrip / 2)
        let serverMidpoint = sample.receiveTime.addingTimeInterval(
          sample.transmitTime.timeIntervalSince(sample.receiveTime) / 2
        )
        let skew = localMidpoint.timeIntervalSince(serverMidpoint)
        if abs(skew) > threshold {
          return .skewed(skew: skew, server: server)
        }
        return .valid
      }
      return .unavailable
    }

    /// Returns `true` when `error` is a TLS certificate-date failure.
    ///
    /// Matches `URLError.serverCertificateHasBadDate` (`-1201`),
    /// `URLError.serverCertificateNotYetValid` (`-1204`), and
    /// `URLError.secureConnectionFailed` (`-1200`) when its underlying error chain names a
    /// certificate-date status code or when `clockStatus` already confirmed a skewed clock.
    /// Ordinary network, DNS, timeout, or unrelated TLS failures on a healthy clock return
    /// `false`.
    public static func isCertificateDateError(
      _ error: any Error,
      clockStatus: SystemClockStatus = .unavailable
    ) -> Bool {
      guard let urlError = error as? URLError else {
        return false
      }
      switch urlError.code {
      case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
        return true
      case .secureConnectionFailed:
        if hasCertificateDateUnderlyingError(urlError as NSError) {
          return true
        }
        return clockStatus.isSkewed
      default:
        return false
      }
    }

    /// Returns `true` when a raw `URLError.Code` value directly names a certificate-date error
    /// or is `.secureConnectionFailed` paired with a confirmed skewed SNTP clock.
    public static func isCertificateDateURLErrorCode(
      _ rawCode: Int,
      clockStatus: SystemClockStatus = .unavailable
    ) -> Bool {
      switch rawCode {
      case URLError.serverCertificateHasBadDate.rawValue,
        URLError.serverCertificateNotYetValid.rawValue:
        return true
      case URLError.secureConnectionFailed.rawValue:
        return clockStatus.isSkewed
      default:
        return false
      }
    }

    /// Returns `true` when `error` is a bare `.secureConnectionFailed` (`-1200`) whose cause
    /// could be a bad system clock and is worth checking with SNTP.
    public static func isAmbiguousSecureConnectionFailure(_ error: any Error) -> Bool {
      if let urlError = error as? URLError, urlError.code == .secureConnectionFailed {
        return !hasCertificateDateUnderlyingError(urlError as NSError)
      }
      if case InstallerReleaseConfigurationError.catalogUnreachable(let code) = error {
        return code == URLError.secureConnectionFailed.rawValue
      }
      return false
    }

    private static func hasCertificateDateUnderlyingError(
      _ error: NSError,
      depth: Int = 0
    ) -> Bool {
      guard depth < 8 else {
        return false
      }

      if error.domain == NSURLErrorDomain,
        error.code == URLError.serverCertificateHasBadDate.rawValue
          || error.code == URLError.serverCertificateNotYetValid.rawValue
      {
        return true
      }

      if let domain = (error.userInfo["_kCFStreamErrorDomainKey"] as? NSNumber)?.intValue,
        domain == cfStreamErrorDomainSSL,
        let code = (error.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber)?.intValue,
        certificateDateStatusCodes.contains(code)
      {
        return true
      }

      if error.domain == NSOSStatusErrorDomain,
        certificateDateStatusCodes.contains(error.code)
      {
        return true
      }

      if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
        hasCertificateDateUnderlyingError(underlying, depth: depth + 1)
      {
        return true
      }

      if let multiple = error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
        for child in multiple where hasCertificateDateUnderlyingError(child, depth: depth + 1) {
          return true
        }
      }

      return false
    }
  }
#endif
