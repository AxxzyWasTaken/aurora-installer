import Foundation

struct RecoveryFailure: Error { let message: String }

@main struct RecoveryStage2CheckRun {
  static func main() throws {
    let bundled = Data("aura 1.0.0b21".utf8)
    let newer = Data("aura 1.0.0b21.3 from the distribution package".utf8)
    let same = try RecoveryStage2Check.check(installed: bundled, bundled: bundled, limit: 64)
    precondition(same == .asInstalled)
    // The 12-17 Aurora Alarm case: pacman installed b21.3 after setup.
    let updated = try RecoveryStage2Check.check(installed: newer, bundled: bundled, limit: 64)
    precondition(updated == .updated)
    let atLimit = try RecoveryStage2Check.check(
      installed: newer, bundled: bundled, limit: UInt64(newer.count))
    precondition(atLimit == .updated)
    for (installed, limit, words) in [
      (nil as Data?, UInt64(64), "missing"),
      (Data(), 64, "empty"),
      (newer, UInt64(newer.count - 1), "larger"),
    ] {
      do {
        _ = try RecoveryStage2Check.check(installed: installed, bundled: bundled, limit: limit)
        preconditionFailure("Unbootable Stage 2 accepted: \(words)")
      } catch let failure as RecoveryFailure {
        precondition(failure.message.contains(words), failure.message)
      }
    }
    print("PASS Stage 2 updated by the distribution restarts; missing, empty or oversized does not")
  }
}
