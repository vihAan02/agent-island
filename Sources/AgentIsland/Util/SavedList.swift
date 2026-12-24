import Foundation

/// Reads a saved list one entry at a time. One that this version cannot read, saved by a
/// newer one say, is passed over and does not take the others with it.
enum SavedList {
    private struct Entry<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    static func read<Value: Decodable>(_ type: Value.Type = Value.self, from data: Data?) -> [Value] {
        guard let data, let entries = try? JSONDecoder().decode([Entry<Value>].self, from: data) else { return [] }
        return entries.compactMap(\.value)
    }
}
