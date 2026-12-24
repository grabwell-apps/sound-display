import Foundation

/// Any JSON value, kept as it was read, so saved items this version can't understand (from a newer version, or
/// damaged) are written back unchanged instead of being dropped (O-05).
public indirect enum RawJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([RawJSON])
    case object([String: RawJSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([RawJSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: RawJSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// An item of a saved list that couldn't be read: kept byte for byte (as JSON) with its place in the list.
public struct UnreadableItem: Equatable, Sendable {
    public var index: Int
    public var raw: RawJSON
    public init(index: Int, raw: RawJSON) { self.index = index; self.raw = raw }
}

/// Reads a saved list item by item: the items that can be read, and the ones that can't (kept as they were).
public struct TolerantList<Element: Decodable>: Decodable {
    public var items: [Element] = []
    public var unreadable: [UnreadableItem] = []

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var i = 0
        while !c.isAtEnd {
            // Read each item twice over the same bytes: first as the element, else as raw JSON (which always works).
            if let e = try? c.decode(Element.self) { items.append(e) }
            else { unreadable.append(UnreadableItem(index: i, raw: try c.decode(RawJSON.self))) }
            i += 1
        }
    }
}

/// Writes a list back with its unreadable items in their old places (or at the end, if the list got shorter).
public func encodeTolerant<Element: Encodable>(_ items: [Element], unreadable: [UnreadableItem],
                                                into container: inout UnkeyedEncodingContainer) throws {
    let extra = unreadable.sorted { $0.index < $1.index }
    var next = 0
    var position = 0
    for item in items {
        while next < extra.count, extra[next].index <= position { try container.encode(extra[next].raw); next += 1; position += 1 }
        try container.encode(item)
        position += 1
    }
    while next < extra.count { try container.encode(extra[next].raw); next += 1 }
}
