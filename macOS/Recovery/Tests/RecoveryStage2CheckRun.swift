import Foundation

struct RecoveryFailure: Error { let message: String }

@main struct RecoveryStage2CheckRun {
  static func main() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let file = root.appendingPathComponent("stage2")
    let limit = (1 << 20) + 1
    let bundled = Data("aura 1.0.0b21".utf8)
    func refuse(_ url: URL, _ words: String) throws {
      do {
        _ = try RecoveryStage2Check.update(at: url, bundled: bundled, limit: UInt64(limit))
        preconditionFailure("Stage 2 accepted: \(words)")
      } catch let failure as RecoveryFailure {
        precondition(failure.message.contains(words), failure.message)
      }
    }

    try refuse(file, "missing")
    try refuse(root, "could not be read")
    try Data().write(to: file)
    try refuse(file, "empty")
    for bytes in [bundled, Data("aura 1.0.0b21.3".utf8), Data(repeating: 1, count: limit)] {
      try bytes.write(to: file)
      let installed = try RecoveryStage2Check.update(
        at: file, bundled: bundled, limit: UInt64(limit))
      precondition(installed == (bytes == bundled ? nil : bytes))
    }
    // The previous descriptor stays open during an atomic replacement.
    let original = try FileHandle(forReadingFrom: file)
    defer { try? original.close() }
    let expected = Data(repeating: 1, count: limit)
    let same = try RecoveryStage2Check.matches(expected, on: original)
    precondition(same)
    let writer = try FileHandle(forWritingTo: file)
    try writer.seek(toOffset: UInt64(limit - 1))
    try writer.write(contentsOf: Data([2]))
    try writer.close()
    let changed = try RecoveryStage2Check.matches(expected, on: original)
    precondition(!changed)
    var info = stat()
    precondition(fstat(original.fileDescriptor, &info) == 0)
    precondition(RecoveryStage2Check.stillInstalled(at: file, original: info))
    try Data(repeating: 2, count: limit).write(to: file, options: .atomic)
    precondition(!RecoveryStage2Check.stillInstalled(at: file, original: info))
    precondition(lstat(file.path, &info) == 0)
    try manager.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: file.path)
    precondition(!RecoveryStage2Check.stillInstalled(at: file, original: info))
    let link = root.appendingPathComponent("link")
    try manager.createSymbolicLink(at: link, withDestinationURL: file)
    try refuse(link, "could not be read")
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(limit + 1))
    try handle.close()
    try refuse(file, "larger")
    print("PASS bounded Stage 2 reads and restart diagnostics")
  }
}
