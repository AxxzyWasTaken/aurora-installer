import Foundation

/// The distribution can replace Stage 2 after setup. Read the installed
/// file within the restart limit and leave verification to Stage 1.
enum RecoveryStage2Check {
  /// Return the installed bytes for logging only when they differ from setup.
  static func update(at target: URL, bundled: Data, limit: UInt64) throws -> Data? {
    let unreadable = RecoveryFailure(
      message:
        "The startup software on the EFI partition could not be read. Check the partition before restarting."
    )
    let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT {
        throw RecoveryFailure(
          message:
            "The startup software on the EFI partition is missing. Restore it before restarting.")
      }
      throw unreadable
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
      throw unreadable
    }
    guard info.st_size > 0 else {
      throw RecoveryFailure(
        message: "The startup software on the EFI partition is empty. Restore it before restarting."
      )
    }
    guard UInt64(info.st_size) <= limit else {
      throw RecoveryFailure(
        message:
          "The startup software on the EFI partition is larger than this Mac can load. Restore it before restarting."
      )
    }

    // Require the size seen on this descriptor, even if the file grows or
    // shrinks between the size check and EOF.
    let size = Int(info.st_size)
    var data = Data()
    do {
      while data.count < size {
        guard let block = try handle.read(upToCount: min(1 << 20, size - data.count)),
          !block.isEmpty
        else { throw unreadable }
        data.append(block)
      }
      if let extra = try handle.read(upToCount: 1), !extra.isEmpty { throw unreadable }
    } catch {
      throw unreadable
    }
    return data == bundled ? nil : data
  }
}
