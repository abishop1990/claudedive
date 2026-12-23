import Foundation

/// The CLI saves every conversation with its screenshots, and nothing reliably removes them. Only the
/// conversation that can be resumed and the one before it are worth keeping, and of those only the
/// log: the picture files beside it are copies of pictures already inside it.
public enum SessionCleanup {
    /// Where the CLI keeps the conversations started in `directory`.
    public static func folder(for directory: URL,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let path = realpath(directory.path, nil).map { resolved in
            defer { free(resolved) }
            return String(cString: resolved)
        } ?? directory.path
        let name = String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return home.appendingPathComponent(".claude/projects/\(name)")
    }

    /// Removes every session in `folder` but those in `keeping` and the last one written besides
    /// them, and the picture copies of what stays. A long conversation is replaced without asking, so
    /// the one before is still there to go back to. Anything not named after a session is left alone.
    public static func run(_ folder: URL, keeping: Set<String>) {
        let files = FileManager.default
        var kept = Set(keeping.map { $0.lowercased() })
        let names = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        func session(_ name: String) -> String? {
            let id = name.hasSuffix(".jsonl") ? String(name.dropLast(".jsonl".count)) : name
            return UUID(uuidString: id) == nil ? nil : id
        }
        func written(_ name: String) -> Date {
            let path = folder.appendingPathComponent(name).path
            return (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast
        }
        let previous = names
            .filter { name in
                name.hasSuffix(".jsonl") && session(name).map { !kept.contains($0.lowercased()) } == true
            }
            .max { written($0) < written($1) }
        if let id = previous.flatMap(session) { kept.insert(id.lowercased()) }
        for name in names {
            guard let id = session(name) else { continue }
            let entry = folder.appendingPathComponent(name)
            if !kept.contains(id.lowercased()) {
                try? files.removeItem(at: entry)
            } else if name == id {
                let results = entry.appendingPathComponent("tool-results")
                for file in (try? files.contentsOfDirectory(atPath: results.path)) ?? []
                where ["jpg", "jpeg", "png"].contains((file as NSString).pathExtension.lowercased()) {
                    try? files.removeItem(at: results.appendingPathComponent(file))
                }
            }
        }
    }
}
