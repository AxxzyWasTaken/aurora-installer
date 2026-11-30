#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  final class NativeStubOverrideTests: XCTestCase {
    private let neo = NativeInspectionHardware(
      chipID: 0x8140, bootVersion: "mBoot-18000.161.10", macOSVersion: "26.6.2",
      recoveryVersion: "25.7.83.0.0,0")
    private let oldNeo = NativeInspectionHardware(
      chipID: 0x8140, bootVersion: "mBoot-18000.161.9", macOSVersion: "26.6",
      recoveryVersion: "25.7.72.0.0,0")

    private func metadata(supported: [String]?) throws -> NativeInstallationMetadata {
      var template: [String: Any] = [
        "omarchy_target": "apple-silicon-full-os", "default_os_name": "Fixture",
        "partitions": [["size": "1GiB"]],
      ]
      if let supported { template["supported_fw"] = supported }
      return try NativeInstallationMetadata(
        data: JSONSerialization.data(withJSONObject: ["os_list": [template]]))
    }

    private func choose(
      _ hardware: NativeInspectionHardware, supported: [String]? = nil,
      override: StubOverrideChoice?
    ) throws -> NativeFirmwareSelection {
      try NativeFirmwareSelection.choose(
        deviceIdentifier: "apple,j700",
        facts: .init(deviceIdentifier: "apple,j700", hardware: hardware),
        metadata: metadata(supported: supported), policy: NativeInspectionPolicy.sealed(),
        stubOverride: override)
    }

    func testTheCandidatesAreThisMacsPolicyEntriesOnly() throws {
      let policy = try NativeInspectionPolicy.sealed()
      XCTAssertEqual(
        try NativeStubOverride.candidates(
          deviceIdentifier: "apple,j700", hardware: neo, policy: policy),
        [
          StubOverrideChoice(version: "26.6", build: "25G72"),
          StubOverrideChoice(version: "26.6.2", build: "25G83"),
        ])
      // Every candidate of every Mac the policy knows is one of its entries.
      let known = Set(policy.firmware.map(\.stubChoice))
      for (model, _) in policy.devices {
        for (chip, _) in policy.chipMinimum {
          let hardware = NativeInspectionHardware(
            chipID: UInt64(chip)!, bootVersion: nil, macOSVersion: nil, recoveryVersion: nil)
          let choices =
            (try? NativeStubOverride.candidates(
              deviceIdentifier: "apple," + model, hardware: hardware, policy: policy)) ?? []
          XCTAssertTrue(Set(choices).isSubset(of: known), model)
        }
      }
    }

    func testNoOverrideKeepsTheDefault() throws {
      let standard = try choose(neo, override: nil)
      XCTAssertEqual(standard.version, "26.6.2")
      XCTAssertEqual(standard.stubChoice, StubOverrideChoice(version: "26.6.2", build: "25G83"))
      // Naming the default is the default.
      XCTAssertEqual(try choose(neo, override: standard.stubChoice), standard)
    }

    func testTheOverridePicksTheNamedEntryAndKeepsItsChecks() throws {
      let picked = try choose(neo, override: StubOverrideChoice(version: "26.6", build: "25G72"))
      XCTAssertEqual(picked.version, "26.6")
      XCTAssertTrue(picked.sourceURL.lastPathComponent.hasSuffix("_25G72_Restore.ipsw"))
      XCTAssertEqual(picked.stubBytes, 5_999_951_872)
      // The entry's own minimums still apply: an older Neo is told to update.
      XCTAssertThrowsError(
        try choose(oldNeo, override: StubOverrideChoice(version: "26.6.2", build: "25G83"))
      ) {
        XCTAssertEqual(
          $0 as? NativeFirmwareSelectionError, .macOSUpdateRequired(version: "26.6.2"))
      }
    }

    func testTheOverrideBypassesTheBoardListButNotTheFloors() throws {
      // 26B123 doesn't list the J700, but an override may still name it. Its
      // own floors still apply: this Neo is told to update macOS first.
      XCTAssertThrowsError(
        try choose(neo, override: StubOverrideChoice(version: "27.2", build: "26B123"))
      ) {
        XCTAssertEqual($0 as? NativeFirmwareSelectionError, .macOSUpdateRequired(version: "27.2"))
      }
      let current = NativeInspectionHardware(
        chipID: 0x8140, bootVersion: "mBoot-20457.41.3", macOSVersion: "27.2.1",
        recoveryVersion: "26.2.131.0.0,0")
      let picked = try choose(
        current, override: StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(picked.stubChoice, StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(picked.pin?.build, "26B123")
      // Without an override the same Mac keeps its qualified default.
      XCTAssertNotEqual(try choose(current, override: nil).pin?.build, "26B123")
      // The release's firmware list doesn't hold an override back either.
      XCTAssertEqual(
        try choose(
          neo, supported: ["26.6"], override: StubOverrideChoice(version: "26.6.2", build: "25G83")
        ).version, "26.6.2")
    }

    func testAnUnknownOverrideOrOneBelowTheChipIsRefused() throws {
      let policy = try NativeInspectionPolicy.sealed()
      let known = try NativeStubOverride.bypassCandidates(
        deviceIdentifier: "apple,j700", hardware: neo, policy: policy
      ).map(\.title)
      XCTAssertTrue(known.contains("macOS 27.2 (26B123)"))
      // Below the chip's minimum (the T8140 needs 26.0) is never offered.
      XCTAssertFalse(known.contains { $0.hasPrefix("macOS 13.5") })
      XCTAssertThrowsError(
        try choose(neo, override: StubOverrideChoice(version: "13.5", build: "22G74"))
      ) {
        guard
          case .stubOverride(.unknown(let requested, let listed))? =
            $0 as? NativeFirmwareSelectionError
        else { return XCTFail("\($0)") }
        XCTAssertEqual(requested, "macOS 13.5 (22G74)")
        XCTAssertEqual(listed, known)
      }
    }

    func testResolveTakesAVersionOrABuildAndRefusesTheRest() throws {
      let policy = try NativeInspectionPolicy.sealed()
      func resolve(_ text: String) throws -> StubOverrideChoice {
        try NativeStubOverride.resolve(
          text, deviceIdentifier: "apple,j700", hardware: neo, policy: policy)
      }
      XCTAssertEqual(try resolve("26.6"), StubOverrideChoice(version: "26.6", build: "25G72"))
      XCTAssertEqual(try resolve("25g83"), StubOverrideChoice(version: "26.6.2", build: "25G83"))
      // 27.2 has three builds and the J700's entries list none of them: the
      // general image, last in policy order, wins.
      XCTAssertEqual(try resolve("27.2"), StubOverrideChoice(version: "27.2", build: "26B123"))
      XCTAssertEqual(try resolve("26B8125"), StubOverrideChoice(version: "27.2", build: "26B8125"))
      XCTAssertThrowsError(try resolve("26.7")) {
        XCTAssertTrue(
          ($0 as? NativeStubOverrideError)?.message.contains("not one this installer knows")
            ?? false)
      }
    }

    func testTheWarningNamesBothStubs() {
      XCTAssertEqual(
        NativeStubOverride.warning(
          chosen: StubOverrideChoice(version: "26.6", build: "25G72"),
          default: StubOverrideChoice(version: "26.6.2", build: "25G83")),
        "macOS stub override: 26.6 (25G72) instead of the default 26.6.2 (25G83); this combination is untested"
      )
      XCTAssertEqual(
        NativeStubOverride.warning(
          chosen: StubOverrideChoice(version: "27.2", build: "26B123"),
          default: StubOverrideChoice(version: "13.5", build: "22G74"), qualified: false),
        "macOS stub override: 27.2 (26B123) instead of the default 13.5 (22G74); this stub is not qualified for this Mac, use it at your own risk"
      )
    }

    func testTheBuildComesFromThePinOrTheRestoreImageName() {
      XCTAssertEqual(
        NativeStubOverride.build(
          inSourceURL: "https://updates.cdn-apple.com/x/UniversalMac_26.6.2_25G83_Restore.ipsw"),
        "25G83")
      XCTAssertEqual(
        NativeStubOverride.build(inSourceURL: "https://updates.cdn-apple.com/x/f6d1.zip"), "")
    }
  }
#endif
