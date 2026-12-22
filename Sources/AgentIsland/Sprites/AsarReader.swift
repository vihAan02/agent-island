import Foundation

/// Minimal reader for Electron `.asar` archives.
///
/// Layout: four little-endian UInt32 fields (pickle bookkeeping, header size,
/// payload size, JSON length), the header JSON, then the file bytes starting at
/// `8 + headerSize`. Each entry's `offset` is relative to that base.
struct AsarReader {
    struct Entry: Sendable {
        var offset: UInt64
        var size: Int
    }

    private let handle: FileHandle
    private let base: UInt64
    private let header: [String: Any]

    init?(path: String) {
        guard let handle = FileHandle(forReadingAtPath: path),
              let prefix = try? handle.read(upToCount: 16), prefix.count == 16 else { return nil }
        let words = prefix.withUnsafeBytes { raw in
            (0..<4).map { Int(raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self).littleEndian) }
        }
        guard words[3] > 0, words[3] < 64 << 20,
              let json = try? handle.read(upToCount: words[3]),
              let header = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        self.handle = handle
        self.base = UInt64(8 + words[1])
        self.header = header
    }

    /// The files in one directory of the archive, e.g. `webview/assets`, by name.
    func files(inDirectory directory: String) -> [String: Entry] {
        var node = header
        for component in directory.split(separator: "/") {
            guard let child = (node["files"] as? [String: Any])?[String(component)] as? [String: Any] else { return [:] }
            node = child
        }
        return (node["files"] as? [String: [String: Any]] ?? [:]).compactMapValues { file in
            guard let size = file["size"] as? Int, let offset = (file["offset"] as? String).flatMap(UInt64.init) else { return nil }
            return Entry(offset: offset, size: size)
        }
    }

    func data(for entry: Entry) -> Data? {
        try? handle.seek(toOffset: base + entry.offset)
        return try? handle.read(upToCount: entry.size)
    }
}
