#if os(macOS)
  import CryptoKit
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class SystemClockCheckTests: XCTestCase {
    private let serverNow = Date(timeIntervalSince1970: 1_797_660_000)

    func testSNTPRequestPacketUsesVersion4ClientModeAndTransmitToken() {
      let token: UInt64 = 0x0123_4567_89AB_CDEF
      let packet = SNTPPacket.makeRequest(transmitToken: token)

      XCTAssertEqual(packet.count, SNTPPacket.packetLength)
      XCTAssertEqual(packet[0], 0x23)
      for index in 1..<40 {
        XCTAssertEqual(packet[index], 0, "Byte \(index) should be zero")
      }
      let expectedTokenBytes: [UInt8] = [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF]
      XCTAssertEqual(Array(packet[40..<48]), expectedTokenBytes)
    }

    func testSNTPResponseDecodeValidatesHeaderOriginateAndEraRollover() throws {
      let token: UInt64 = 0xDEAD_BEEF_CAFE_BABE

      // Era 0 (2026) and Era 1 (2040, after the 2036 NTP 32-bit rollover).
      let dates = [
        serverNow,
        Date(timeIntervalSince1970: 2_208_988_800),
      ]
      for date in dates {
        for version: UInt8 in [3, 4] {
          let packet = makeServerResponse(
            version: version,
            stratum: 2,
            originateToken: token,
            receiveTime: date.addingTimeInterval(-0.002),
            transmitTime: date
          )
          let parsed = try XCTUnwrap(
            SNTPPacket.parseResponse(packet, expectedOriginateToken: token)
          )
          XCTAssertEqual(parsed.stratum, 2)
          XCTAssertEqual(
            parsed.receiveTime.timeIntervalSince1970,
            date.addingTimeInterval(-0.002).timeIntervalSince1970,
            accuracy: 0.001
          )
          XCTAssertEqual(
            parsed.transmitTime.timeIntervalSince1970,
            date.timeIntervalSince1970,
            accuracy: 0.001
          )
        }
      }

      // Truncated packet is rejected.
      XCTAssertNil(SNTPPacket.parseResponse(Data(repeating: 0, count: 47)))

      // Unsynchronized LI=3 alarm is rejected.
      XCTAssertNil(
        SNTPPacket.parseResponse(
          makeServerResponse(
            leapIndicator: 3,
            originateToken: token,
            receiveTime: serverNow,
            transmitTime: serverNow
          ),
          expectedOriginateToken: token
        )
      )

      // Kiss-o'-Death (stratum 0) and unsynchronized (stratum 16) are rejected.
      for badStratum: UInt8 in [0, 16, 255] {
        XCTAssertNil(
          SNTPPacket.parseResponse(
            makeServerResponse(
              stratum: badStratum,
              originateToken: token,
              receiveTime: serverNow,
              transmitTime: serverNow
            ),
            expectedOriginateToken: token
          ),
          "Stratum \(badStratum) should be rejected"
        )
      }

      // Non-server mode (e.g. client mode 3) is rejected.
      XCTAssertNil(
        SNTPPacket.parseResponse(
          makeServerResponse(
            mode: 3,
            originateToken: token,
            receiveTime: serverNow,
            transmitTime: serverNow
          ),
          expectedOriginateToken: token
        )
      )

      // Mismatched originate token (stale/spoofed reply) is rejected.
      XCTAssertNil(
        SNTPPacket.parseResponse(
          makeServerResponse(
            originateToken: token ^ 1,
            receiveTime: serverNow,
            transmitTime: serverNow
          ),
          expectedOriginateToken: token
        )
      )

      // Zeroed server transmit timestamp is rejected.
      var zeroTransmit = [UInt8](
        makeServerResponse(
          originateToken: token,
          receiveTime: serverNow,
          transmitTime: serverNow
        )
      )
      for index in 40..<48 {
        zeroTransmit[index] = 0
      }
      XCTAssertNil(
        SNTPPacket.parseResponse(Data(zeroTransmit), expectedOriginateToken: token)
      )
    }

    func testClockCheckIsValidWhenWithinThresholdAndSkipsFallback() async {
      let token: UInt64 = 0x1122_3344_5566_7788
      let reply = makeServerResponse(
        originateToken: token,
        receiveTime: serverNow,
        transmitTime: serverNow
      )
      for offset: TimeInterval in [-540, -30, 0, 45, 599] {
        let transport = MockSNTPTransport(results: ["time.nist.gov": .success(reply)])
        let localDate = serverNow.addingTimeInterval(offset)
        let status = await SystemClockCheck.check(
          transport: transport,
          now: { localDate },
          makeToken: { token }
        )
        XCTAssertEqual(status, .valid, "Offset \(offset)s should be valid")
        XCTAssertFalse(status.isSkewed)
        XCTAssertEqual(transport.queriedHosts, ["time.nist.gov"])
      }
    }

    func testClockCheckDetectsClockInThePastBeyondThreshold() async {
      let token: UInt64 = 0x2233_4455_6677_8899
      let reply = makeServerResponse(
        originateToken: token,
        receiveTime: serverNow,
        transmitTime: serverNow
      )
      let transport = MockSNTPTransport(results: ["time.nist.gov": .success(reply)])
      let localPast = serverNow.addingTimeInterval(-3_600)

      let status = await SystemClockCheck.check(
        transport: transport,
        now: { localPast },
        makeToken: { token }
      )
      guard case .skewed(let skew, let server) = status else {
        return XCTFail("Expected .skewed, got \(status)")
      }
      XCTAssertEqual(server, "time.nist.gov")
      XCTAssertLessThan(skew, -3_599)
      XCTAssertGreaterThan(skew, -3_601)
      XCTAssertTrue(status.isSkewed)
    }

    func testClockCheckDetectsClockInTheFutureBeyondThreshold() async {
      let token: UInt64 = 0x3344_5566_7788_99AA
      let reply = makeServerResponse(
        originateToken: token,
        receiveTime: serverNow,
        transmitTime: serverNow
      )
      let transport = MockSNTPTransport(results: ["time.nist.gov": .success(reply)])
      let localFuture = serverNow.addingTimeInterval(86_400 * 30)

      let status = await SystemClockCheck.check(
        transport: transport,
        now: { localFuture },
        makeToken: { token }
      )
      guard case .skewed(let skew, let server) = status else {
        return XCTFail("Expected .skewed, got \(status)")
      }
      XCTAssertEqual(server, "time.nist.gov")
      XCTAssertGreaterThan(skew, 86_400 * 30 - 1)
      XCTAssertTrue(status.isSkewed)
    }

    func testClockCheckFallsBackToAppleWhenNistTimesOutOrReturnsInvalidReply() async {
      let token: UInt64 = 0x4455_6677_8899_AABB
      let validReply = makeServerResponse(
        originateToken: token,
        receiveTime: serverNow,
        transmitTime: serverNow
      )
      let localPast = serverNow.addingTimeInterval(-7_200)

      let timeoutTransport = MockSNTPTransport(
        results: [
          "time.nist.gov": .failure(SNTPError.timedOut),
          "time.apple.com": .success(validReply),
        ]
      )
      let statusAfterTimeout = await SystemClockCheck.check(
        transport: timeoutTransport,
        now: { localPast },
        makeToken: { token }
      )
      XCTAssertEqual(timeoutTransport.queriedHosts, ["time.nist.gov", "time.apple.com"])
      guard case .skewed(_, let server) = statusAfterTimeout else {
        return XCTFail("Expected .skewed from fallback, got \(statusAfterTimeout)")
      }
      XCTAssertEqual(server, "time.apple.com")

      let kodReply = makeServerResponse(
        stratum: 0,
        originateToken: token,
        receiveTime: serverNow,
        transmitTime: serverNow
      )
      let kodTransport = MockSNTPTransport(
        results: [
          "time.nist.gov": .success(kodReply),
          "time.apple.com": .success(validReply),
        ]
      )
      let currentNow = serverNow
      let statusAfterKoD = await SystemClockCheck.check(
        transport: kodTransport,
        now: { currentNow },
        makeToken: { token }
      )
      XCTAssertEqual(kodTransport.queriedHosts, ["time.nist.gov", "time.apple.com"])
      XCTAssertEqual(statusAfterKoD, .valid)
    }

    func testClockCheckFailsOpenWhenOfflineOrUDP123IsBlocked() async {
      let transport = MockSNTPTransport(
        results: [
          "time.nist.gov": .failure(SNTPError.timedOut),
          "time.apple.com": .failure(SNTPError.timedOut),
        ]
      )
      let staleDate = serverNow.addingTimeInterval(-86_400 * 365)
      let status = await SystemClockCheck.check(
        transport: transport,
        now: { staleDate }
      )
      XCTAssertEqual(transport.queriedHosts, ["time.nist.gov", "time.apple.com"])
      XCTAssertEqual(status, .unavailable)
      XCTAssertFalse(status.isSkewed)
    }

    func testCertificateDateErrorClassificationMatchesOnlyCertDateOrSkewedTLS() {
      let skewed = SystemClockStatus.skewed(skew: -3_600, server: "time.nist.gov")

      // Explicit TLS cert-date URLError codes always trigger, even without SNTP.
      XCTAssertTrue(
        SystemClockCheck.isCertificateDateError(
          URLError(.serverCertificateNotYetValid), clockStatus: .valid)
      )
      XCTAssertTrue(
        SystemClockCheck.isCertificateDateError(
          URLError(.serverCertificateNotYetValid), clockStatus: .unavailable)
      )
      XCTAssertTrue(
        SystemClockCheck.isCertificateDateError(
          URLError(.serverCertificateHasBadDate), clockStatus: .valid)
      )
      XCTAssertTrue(
        SystemClockCheck.isCertificateDateError(
          URLError(.serverCertificateHasBadDate), clockStatus: .unavailable)
      )

      // .secureConnectionFailed (-1200) with underlying cert-date SSL/Sec status triggers.
      for statusCode in [-9814, -9815, -9828, -67818] {
        let osStatusUnderlying = NSError(domain: NSOSStatusErrorDomain, code: statusCode)
        let osStatusError = URLError(
          .secureConnectionFailed,
          userInfo: [NSUnderlyingErrorKey: osStatusUnderlying]
        )
        XCTAssertTrue(
          SystemClockCheck.isCertificateDateError(osStatusError, clockStatus: .valid),
          "OSStatus \(statusCode) should trigger"
        )

        let cfStreamError = URLError(
          .secureConnectionFailed,
          userInfo: [
            "_kCFStreamErrorDomainKey": NSNumber(value: 3),
            "_kCFStreamErrorCodeKey": NSNumber(value: statusCode),
          ]
        )
        XCTAssertTrue(
          SystemClockCheck.isCertificateDateError(cfStreamError, clockStatus: .unavailable),
          "kCFStreamErrorDomainSSL \(statusCode) should trigger"
        )
      }

      // Bare .secureConnectionFailed (-1200) triggers ONLY when SNTP confirmed a skewed clock.
      let bareTLS = URLError(.secureConnectionFailed)
      XCTAssertTrue(SystemClockCheck.isCertificateDateError(bareTLS, clockStatus: skewed))
      XCTAssertFalse(SystemClockCheck.isCertificateDateError(bareTLS, clockStatus: .valid))
      XCTAssertFalse(SystemClockCheck.isCertificateDateError(bareTLS, clockStatus: .unavailable))

      // Unrelated SSL error on a healthy clock does NOT trigger.
      let unrelatedSSL = URLError(
        .secureConnectionFailed,
        userInfo: [
          "_kCFStreamErrorDomainKey": NSNumber(value: 3),
          "_kCFStreamErrorCodeKey": NSNumber(value: -9807),
        ]
      )
      XCTAssertFalse(SystemClockCheck.isCertificateDateError(unrelatedSSL, clockStatus: .valid))
      XCTAssertFalse(
        SystemClockCheck.isCertificateDateError(unrelatedSSL, clockStatus: .unavailable)
      )

      // Ordinary network/DNS/timeout/untrusted errors never trigger.
      for code: URLError.Code in [
        .notConnectedToInternet, .timedOut, .cannotFindHost, .networkConnectionLost,
        .serverCertificateUntrusted,
      ] {
        XCTAssertFalse(
          SystemClockCheck.isCertificateDateError(URLError(code), clockStatus: .valid),
          "\(code) should not trigger on valid clock"
        )
        XCTAssertFalse(
          SystemClockCheck.isCertificateDateError(URLError(code), clockStatus: skewed),
          "\(code) should not trigger as cert-date error"
        )
      }
    }

    func testCatalogFetcherPreservesCertificateDateFailures() async throws {
      let config = try makeConfiguration()

      let certDateErrors: [(URLError, Int)] = [
        (URLError(.serverCertificateNotYetValid), URLError.serverCertificateNotYetValid.rawValue),
        (URLError(.serverCertificateHasBadDate), URLError.serverCertificateHasBadDate.rawValue),
        (
          URLError(
            .secureConnectionFailed,
            userInfo: [
              NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -9828)
            ]
          ),
          URLError.secureConnectionFailed.rawValue
        ),
      ]
      for (error, expectedCode) in certDateErrors {
        let fetcher = InstallerReleaseCatalogFetcher(
          downloader: FailingReleaseDownloader(error: error)
        )
        do {
          _ = try await fetcher.fetch(configuration: config, channel: .testing)
          XCTFail("Expected certificate-date error for \(error.code)")
        } catch let thrown as InstallerReleaseConfigurationError {
          XCTAssertEqual(thrown, .catalogCertificateDateInvalid(expectedCode))
        }
      }

      // Generic offline and bare -1200 stay catalogUnreachable.
      for code: URLError.Code in [.notConnectedToInternet, .timedOut, .secureConnectionFailed] {
        let fetcher = InstallerReleaseCatalogFetcher(
          downloader: FailingReleaseDownloader(error: URLError(code))
        )
        do {
          _ = try await fetcher.fetch(configuration: config, channel: .testing)
          XCTFail("Expected catalogUnreachable for \(code)")
        } catch let thrown as InstallerReleaseConfigurationError {
          XCTAssertEqual(thrown, .catalogUnreachable(code.rawValue))
        }
      }
    }

    func testPayloadPrefetchFailureMentionsClockOnlyForCertificateDateErrors() {
      let certMessage = PayloadPrefetchFailure.reason(
        for: URLError(.serverCertificateNotYetValid)
      )
      XCTAssertTrue(certMessage.contains("date and time"))
      XCTAssertTrue(certMessage.contains("sudo sntp -sS time.apple.com"))

      let badDateMessage = PayloadPrefetchFailure.reason(
        for: URLError(.serverCertificateHasBadDate)
      )
      XCTAssertTrue(badDateMessage.contains("date and time"))

      let skewedTLS = PayloadPrefetchFailure.reason(
        for: URLError(.secureConnectionFailed),
        clockStatus: .skewed(skew: -7_200, server: "time.nist.gov")
      )
      XCTAssertTrue(skewedTLS.contains("date and time"))

      for unrelated: URLError in [
        URLError(.notConnectedToInternet),
        URLError(.timedOut),
        URLError(.secureConnectionFailed),
      ] {
        let message = PayloadPrefetchFailure.reason(for: unrelated, clockStatus: .valid)
        XCTAssertFalse(message.contains("sntp"), "\(unrelated.code) should not mention sntp")
        XCTAssertTrue(message.hasPrefix("The download was interrupted:"))
      }
    }

    // MARK: Helpers

    private func makeServerResponse(
      leapIndicator: UInt8 = 0,
      version: UInt8 = 4,
      mode: UInt8 = 4,
      stratum: UInt8 = 1,
      originateToken: UInt64,
      receiveTime: Date,
      transmitTime: Date
    ) -> Data {
      var bytes = [UInt8](repeating: 0, count: SNTPPacket.packetLength)
      bytes[0] = (leapIndicator << 6) | (version << 3) | mode
      bytes[1] = stratum
      var originateBigEndian = originateToken.bigEndian
      withUnsafeBytes(of: &originateBigEndian) { raw in
        for index in 0..<8 {
          bytes[24 + index] = raw[index]
        }
      }
      let receive = SNTPPacket.encodeTimestamp(receiveTime)
      for index in 0..<8 {
        bytes[32 + index] = receive[index]
      }
      let transmit = SNTPPacket.encodeTimestamp(transmitTime)
      for index in 0..<8 {
        bytes[40 + index] = transmit[index]
      }
      return Data(bytes)
    }

    private func makeConfiguration() throws -> InstallerReleaseConfiguration {
      let publicKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
      let trustRoot = try AppOwnedTrustRoot(
        rawRepresentation: publicKey,
        expectedFingerprint: "sha256:"
          + SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
      )
      let endpoints = ReleaseChannelEndpoints(
        endpoints: Dictionary(
          uniqueKeysWithValues: ReleaseChannel.allCases.map {
            let url = "https://releases.example.com/channels/\($0.rawValue)/catalog.signed.json"
            return ($0, URL(string: url)!)
          }
        )
      )!
      return InstallerReleaseConfiguration(
        channels: endpoints,
        defaultChannel: .testing,
        trustRoot: trustRoot,
        helperMachServiceName: InstallerProductIdentity.helperMachServiceName,
        helperCodeSigningRequirement: "identifier \"\(InstallerProductIdentity.helperIdentifier)\""
      )
    }
  }

  private final class MockSNTPTransport: SNTPDatagramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let results: [String: Result<Data, any Error>]
    private var hosts = [String]()

    init(results: [String: Result<Data, any Error>]) {
      self.results = results
    }

    var queriedHosts: [String] {
      lock.withLock { hosts }
    }

    func exchange(
      request: Data,
      host: String,
      port: UInt16,
      timeout: Duration
    ) async throws -> Data {
      lock.withLock { hosts.append(host) }
      guard let result = results[host] else {
        throw SNTPError.timedOut
      }
      return try result.get()
    }
  }

  private struct FailingReleaseDownloader: ReleaseDocumentDownloading {
    let error: any Error

    func download(
      from url: URL,
      maximumBytes: Int,
      role: String
    ) async throws -> Data {
      throw error
    }
  }
#endif
