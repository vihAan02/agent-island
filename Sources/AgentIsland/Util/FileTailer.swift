import Foundation

/// Reads append-only JSONL files (Claude transcripts, Codex rollouts) as they grow.
///
/// Remembers how far it got in each file, hands back whole lines only, and keeps any
/// half-written last line until the rest of it lands.
struct FileTailer {
    /// How much of an already-large file to read the first time it is seen.
    static let firstRead: UInt64 = 1 << 20

    private var files: [String: (offset: UInt64, partial: Data)] = [:]

    /// Whole lines added since the last call. A file seen for the first time is read
    /// from the start, or its last stretch if it is large, unless told otherwise.
    mutating func newLines(at path: String, readFromStart: Bool = true) -> [Data] {
        guard let handle = FileHandle(forReadingAtPath: path), let size = try? handle.seekToEnd() else {
            files[path] = nil
            return []
        }
        var (offset, partial) = files[path] ?? (readFromStart ? size - min(size, Self.firstRead) : size, Data())
        // The file was replaced or truncated.
        if offset > size { (offset, partial) = (0, Data()) }

        try? handle.seek(toOffset: offset)
        partial.append((try? handle.read(upToCount: Int(size - offset))) ?? Data())
        // A first read can begin inside a line. That fragment is not valid JSON, and
        // every parser here skips lines it cannot decode.
        var lines = partial.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        files[path] = (size, Data(lines.removeLast()))
        return lines.filter { !$0.isEmpty }
    }

    /// The first line of a file, however far the reading has got.
    static func firstLine(of path: String) -> Data? {
        guard let head = try? FileHandle(forReadingAtPath: path)?.read(upToCount: Int(firstRead)) else { return nil }
        return head.firstIndex(of: UInt8(ascii: "\n")).map { head[..<$0] }
    }
}
