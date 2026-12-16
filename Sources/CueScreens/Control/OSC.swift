import Foundation

/// OSC 1.0 encoding and decoding: messages and bundles, 4 byte aligned,
/// big endian numbers.
enum OSCArg: Sendable, Hashable {
    case int(Int32)
    case float(Float)
    case string(String)
    case blob(Data)
    case int64(Int64)
    case double(Double)
    case bool(Bool)
    case null
    case impulse

    /// As text, for turning an OSC message into a text command.
    var text: String {
        switch self {
        case .int(let v): return String(v)
        case .int64(let v): return String(v)
        case .float(let v): return OSCArg.number(Double(v))
        case .double(let v): return OSCArg.number(v)
        case .string(let s): return s
        case .blob(let d): return d.base64EncodedString()
        case .bool(let b): return b ? "1" : "0"
        case .null, .impulse: return ""
        }
    }

    /// The value as a number, when it is one.
    var number: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .int64(let v): return Double(v)
        case .float(let v): return Double(v)
        case .double(let v): return v
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    private static func number(_ v: Double) -> String {
        if v.isFinite, v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        return String(v)
    }
}

struct OSCMessage: Sendable, Hashable {
    var address: String
    var args: [OSCArg]
}

enum OSC {
    // MARK: Encoding

    static func encode(address: String, args: [String]) -> Data {
        encode(OSCMessage(address: address, args: args.map(argument)))
    }

    /// A text argument as OSC sends it: int32 when it reads as an integer,
    /// float32 when it reads as a decimal number, a string otherwise.
    static func argument(_ s: String) -> OSCArg {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let i = Int32(t) { return .int(i) }
        if let first = t.first, first.isNumber || first == "-" || first == "+" || first == ".",
           let d = Double(t), d.isFinite {
            return .float(Float(d))
        }
        return .string(s)
    }

    static func encode(_ m: OSCMessage) -> Data {
        var out = Data()
        var address = m.address
        if !address.hasPrefix("/") { address = "/" + address }
        appendString(address, to: &out)
        var tags = ","
        for a in m.args {
            switch a {
            case .int: tags += "i"
            case .float: tags += "f"
            case .string: tags += "s"
            case .blob: tags += "b"
            case .int64: tags += "h"
            case .double: tags += "d"
            case .bool(let b): tags += b ? "T" : "F"
            case .null: tags += "N"
            case .impulse: tags += "I"
            }
        }
        appendString(tags, to: &out)
        for a in m.args {
            switch a {
            case .int(let v): appendBE(UInt32(bitPattern: v), to: &out)
            case .float(let v): appendBE(v.bitPattern, to: &out)
            case .string(let s): appendString(s, to: &out)
            case .blob(let d):
                appendBE(UInt32(d.count), to: &out)
                out.append(d)
                while out.count % 4 != 0 { out.append(0) }
            case .int64(let v): appendBE(UInt64(bitPattern: v), to: &out)
            case .double(let v): appendBE(v.bitPattern, to: &out)
            case .bool, .null, .impulse: break
            }
        }
        return out
    }

    private static func appendString(_ s: String, to out: inout Data) {
        out.append(contentsOf: Array(s.utf8))
        out.append(0)
        while out.count % 4 != 0 { out.append(0) }
    }

    private static func appendBE<T: FixedWidthInteger>(_ v: T, to out: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    // MARK: Decoding

    /// Every message in a packet, bundles flattened in order. Malformed
    /// input returns what could be read, never traps.
    static func decode(_ data: Data) -> [OSCMessage] {
        decode([UInt8](data), depth: 0)
    }

    private static func decode(_ b: [UInt8], depth: Int) -> [OSCMessage] {
        guard !b.isEmpty, depth < 8 else { return [] }
        if b.count >= 16, b.starts(with: Array("#bundle".utf8) + [0]) {
            var out: [OSCMessage] = []
            var i = 16                                  // "#bundle\0" and the time tag
            while i + 4 <= b.count {
                let size = Int(readU32(b, i))
                i += 4
                guard size > 0, i + size <= b.count else { break }
                out += decode(Array(b[i..<(i + size)]), depth: depth + 1)
                i += size
            }
            return out
        }
        var i = 0
        guard let address = readString(b, &i), address.hasPrefix("/") else { return [] }
        var args: [OSCArg] = []
        guard i < b.count, let tags = readString(b, &i), tags.hasPrefix(",") else {
            return [OSCMessage(address: address, args: [])]   // old senders omit the type tags
        }
        for t in tags.dropFirst() {
            switch t {
            case "i":
                guard i + 4 <= b.count else { break }
                args.append(.int(Int32(bitPattern: readU32(b, i)))); i += 4
            case "f":
                guard i + 4 <= b.count else { break }
                args.append(.float(Float(bitPattern: readU32(b, i)))); i += 4
            case "h", "t":
                guard i + 8 <= b.count else { break }
                args.append(.int64(Int64(bitPattern: readU64(b, i)))); i += 8
            case "d":
                guard i + 8 <= b.count else { break }
                args.append(.double(Double(bitPattern: readU64(b, i)))); i += 8
            case "s", "S":
                if let s = readString(b, &i) { args.append(.string(s)) }
            case "c":
                guard i + 4 <= b.count else { break }
                let u = readU32(b, i); i += 4
                args.append(.string(String(UnicodeScalar(u).map(Character.init) ?? " ")))
            case "r", "m":
                guard i + 4 <= b.count else { break }
                args.append(.int(Int32(bitPattern: readU32(b, i)))); i += 4
            case "b":
                guard i + 4 <= b.count else { break }
                let n = Int(readU32(b, i)); i += 4
                guard n >= 0, i + n <= b.count else { break }
                args.append(.blob(Data(b[i..<(i + n)])))
                i += (n + 3) / 4 * 4
            case "T": args.append(.bool(true))
            case "F": args.append(.bool(false))
            case "N": args.append(.null)
            case "I": args.append(.impulse)
            default: break
            }
        }
        return [OSCMessage(address: address, args: args)]
    }

    private static func readString(_ b: [UInt8], _ i: inout Int) -> String? {
        guard i < b.count, let end = b[i...].firstIndex(of: 0) else { return nil }
        let s = String(decoding: b[i..<end], as: UTF8.self)
        i = (end + 4) / 4 * 4
        return s
    }

    private static func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func readU64(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(readU32(b, i)) << 32 | UInt64(readU32(b, i + 4))
    }
}
