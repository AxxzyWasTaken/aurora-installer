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
      guard try matches(data, on: handle) else { throw unreadable }
    } catch {
      throw unreadable
    }
    // An updater can rename another file over the path while the descriptor
    // still reads the old one. Check the path after EOF, before logging or
    // allowing the restart. Include timestamps for in-place rewrites.
    guard stillInstalled(at: target, original: info) else { throw unreadable }
    return data == bundled ? nil : data
  }

  // A same-size rewrite can fit between FAT timestamp ticks. Compare a
  // second pass in chunks without allocating another image-sized buffer.
  static func matches(_ data: Data, on handle: FileHandle) throws -> Bool {
    try handle.seek(toOffset: 0)
    var offset = data.startIndex
    while offset < data.endIndex {
      guard let block = try handle.read(upToCount: min(1 << 20, data.endIndex - offset)),
        !block.isEmpty, block == data[offset..<(offset + block.count)]
      else { return false }
      offset += block.count
    }
    return try handle.read(upToCount: 1)?.isEmpty ?? true
  }

  static func stillInstalled(at target: URL, original: stat) -> Bool {
    var current = stat()
    guard lstat(target.path, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
      current.st_dev == original.st_dev, current.st_ino == original.st_ino,
      current.st_size == original.st_size
    else { return false }

    #if canImport(Darwin)
      let times = [
        (original.st_mtimespec, current.st_mtimespec),
        (original.st_ctimespec, current.st_ctimespec),
      ]
    #else
      let times = [(original.st_mtim, current.st_mtim), (original.st_ctim, current.st_ctim)]
    #endif
    return times.allSatisfy { a, b in
      a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec
    }
  }
}
