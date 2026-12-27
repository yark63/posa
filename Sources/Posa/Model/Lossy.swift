import Foundation

/// Reads one saved value, or nothing when it is unreadable (damaged, or written by another version of Posa),
/// so that one bad value never takes the rest of the list with it.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}
