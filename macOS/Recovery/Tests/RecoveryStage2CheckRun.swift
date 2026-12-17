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
