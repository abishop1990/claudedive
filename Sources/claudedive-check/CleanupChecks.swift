import ClaudediveCore
import Foundation

@MainActor
func cleanupChecks() {
    let files = FileManager.default
    let home = files.temporaryDirectory.appendingPathComponent("cd-clean-\(getpid())")
    defer { try? files.removeItem(at: home) }
    let app = URL(fileURLWithPath: "/nowhere/Application Support/Claudedive/session")
    let folder = SessionCleanup.folder(for: app, home: home)
    check(folder.lastPathComponent == "-nowhere-Application-Support-Claudedive-session", "the CLI's folder name")

    let kept = UUID().uuidString.lowercased(), old = UUID().uuidString.lowercased()
    let before = UUID().uuidString.lowercased()
    func make(_ path: String) {
        let file = folder.appendingPathComponent(path)
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        files.createFile(atPath: file.path, contents: Data("x".utf8))
    }
    func there(_ path: String) -> Bool { files.fileExists(atPath: folder.appendingPathComponent(path).path) }
    let gone = ["\(old).jsonl", "\(old)/tool-results/a.jpg", "\(kept)/tool-results/b.jpg", "\(kept)/tool-results/c.PNG",
                "\(before)/tool-results/e.jpg"]
    let stays = ["\(kept).jsonl", "\(kept)/tool-results/d.txt", "\(before).jsonl", "memory/MEMORY.md", "notes.jsonl",
                 "../another-project/\(old).jsonl"]
    (gone + stays).forEach(make)
    func written(_ id: String, at seconds: TimeInterval) {
        try? files.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)],
                                 ofItemAtPath: folder.appendingPathComponent("\(id).jsonl").path)
    }
    written(old, at: 100)
    written(before, at: 200)
    written(kept, at: 300)

    SessionCleanup.run(folder, keeping: [kept.uppercased()])
    for path in gone { check(!there(path), "removed: \(path.suffix(24))") }
    for path in stays { check(there(path), "kept: \(path.suffix(24))") }

    SessionCleanup.run(folder, keeping: [])
    check(there("\(kept).jsonl") && !there("\(before).jsonl") && there("memory/MEMORY.md"),
          "with nothing to resume, only the last one stays")
    SessionCleanup.run(home.appendingPathComponent("missing"), keeping: [])
}
