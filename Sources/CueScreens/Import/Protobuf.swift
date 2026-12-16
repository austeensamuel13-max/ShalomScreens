import Foundation

/// A raw protobuf wire format reader, for files that come without a schema
/// (ProPresenter 7). Fields are looked up by number. Every accessor is
/// forgiving: a missing or malformed field reads as nil or empty, never a crash.
struct PBMessage {
    enum Value {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes([UInt8])
        case fixed32(UInt32)
    }

    struct Field {
        let number: Int
        let value: Value
    }

    let fields: [Field]
    /// False when the bytes stopped parsing part way through. The fields read
    /// before that point are kept.
    let complete: Bool

    init(_ data: Data) { self.init(bytes: [UInt8](data)) }

    init(bytes b: [UInt8]) {
        var out: [Field] = []
        var i = 0
        var ok = true
        func varint() -> UInt64? {
            var r: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count {
                let c = b[i]; i += 1
                if shift < 64 { r |= UInt64(c & 0x7f) << shift }
                if c < 0x80 { return r }
                shift += 7
                if shift > 70 { return nil }
            }
            return nil
        }
        loop: while i < b.count {
            guard let key = varint() else { ok = false; break }
            let number = Int(truncatingIfNeeded: key >> 3)
            guard number > 0 else { ok = false; break }
            switch key & 7 {
            case 0:
                guard let v = varint() else { ok = false; break loop }
                out.append(Field(number: number, value: .varint(v)))
            case 1:
                guard i + 8 <= b.count else { ok = false; break loop }
                var v: UInt64 = 0
                for k in 0..<8 { v |= UInt64(b[i + k]) << (8 * UInt64(k)) }
                i += 8
                out.append(Field(number: number, value: .fixed64(v)))
            case 2:
                guard let n = varint(), n <= UInt64(b.count - i) else { ok = false; break loop }
                let end = i + Int(n)
                out.append(Field(number: number, value: .bytes(Array(b[i..<end]))))
                i = end
            case 5:
                guard i + 4 <= b.count else { ok = false; break loop }
                var v: UInt32 = 0
                for k in 0..<4 { v |= UInt32(b[i + k]) << (8 * UInt32(k)) }
                i += 4
                out.append(Field(number: number, value: .fixed32(v)))
            default:
                ok = false; break loop   // groups (3, 4) and anything else
            }
        }
        fields = out
        complete = ok
    }

    // MARK: Lookup

    func all(_ n: Int) -> [Value] { fields.lazy.filter { $0.number == n }.map(\.value) }
    func first(_ n: Int) -> Value? { fields.first { $0.number == n }?.value }
    func has(_ n: Int) -> Bool { fields.contains { $0.number == n } }

    func bytes(_ n: Int) -> [UInt8]? {
        if case .bytes(let b)? = first(n) { return b }
        return nil
    }

    func data(_ n: Int) -> Data? { bytes(n).map { Data($0) } }

    func string(_ n: Int) -> String? {
        guard let b = bytes(n) else { return nil }
        return String(bytes: b, encoding: .utf8)
    }

    func message(_ n: Int) -> PBMessage? { bytes(n).map { PBMessage(bytes: $0) } }

    func messages(_ n: Int) -> [PBMessage] {
        all(n).compactMap { if case .bytes(let b) = $0 { return PBMessage(bytes: b) } else { return nil } }
    }

    func varint(_ n: Int) -> UInt64? {
        if case .varint(let v)? = first(n) { return v }
        return nil
    }

    func int(_ n: Int) -> Int? { varint(n).map { Int(truncatingIfNeeded: $0) } }

    func bool(_ n: Int) -> Bool? { varint(n).map { $0 != 0 } }

    func double(_ n: Int) -> Double? {
        switch first(n) {
        case .fixed64(let v)?: return Double(bitPattern: v)
        case .fixed32(let v)?: return Double(Float(bitPattern: v))
        case .varint(let v)?: return Double(v)
        default: return nil
        }
    }

    func float(_ n: Int) -> Float? { double(n).map { Float($0) } }

    /// A path of nested messages: `m.at(23, 2, 1)` is field 23, its field 2, its field 1.
    func at(_ path: Int...) -> PBMessage? {
        var m: PBMessage? = self
        for n in path { m = m?.message(n) }
        return m
    }
}
