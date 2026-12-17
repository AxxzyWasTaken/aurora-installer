import Foundation

/// The Stage 2 on the EFI partition, checked before a restart from Recovery.
///
/// Setup writes the Stage 2 this payload carries. After that, the installed
/// distribution owns it: its package manager replaces it with newer aura
/// releases, and Stage 1 checks whatever Stage 2 it finds when it boots. So a
/// Stage 2 that differs from the bundled one is an update, not damage. What
/// still stops a restart is a Stage 2 that cannot boot at all: missing,
/// empty, or larger than the boot mode can load.
enum RecoveryStage2Check {
  enum Result: Equatable {
    /// The bytes setup installed.
    case asInstalled
    /// Another Stage 2, normally a newer release from the distribution.
    case updated
  }

  /// `installed` is the file on the EFI partition, nil if it is missing.
  /// `limit` is the largest Stage 2 the boot mode can load.
  static func check(installed: Data?, bundled: Data, limit: UInt64) throws -> Result {
    guard let installed else {
      throw RecoveryFailure(
        message:
          "The startup software on the EFI partition is missing. Restore it before restarting.")
    }
    guard !installed.isEmpty else {
      throw RecoveryFailure(
        message: "The startup software on the EFI partition is empty. Restore it before restarting."
      )
    }
    guard UInt64(installed.count) <= limit else {
      throw RecoveryFailure(
        message:
          "The startup software on the EFI partition is larger than this Mac can load. Restore it before restarting."
      )
    }
    return installed == bundled ? .asInstalled : .updated
  }
}
