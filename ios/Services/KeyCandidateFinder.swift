import Foundation

/// Finds every string that could be a 16-byte pairing key. Mi Fitness files also hold login
/// tokens, file hashes and keys of older bands, so the right one is only known once the
/// band's own reply has been checked against each candidate (see `MiBandBLEManager`).
struct KeyCandidateFinder {
    enum Rank: Int { case pairingKey = 0, otherSecret = 1, unlabelled = 2, embedded = 3 }

    static let limit = 60_000
    private(set) var ranked: [[String]] = [[], [], [], []]
    private(set) var sources: [String: String] = [:]
    var count: Int { ranked.reduce(0) { $0 + $1.count } }
    /// Most likely first.
    var keys: [String] {
        var seen = Set<String>()
        return ranked.joined().filter { seen.insert($0).inserted }
    }

    mutating func scan(_ data: Data, source: String) {
        scanRaw([UInt8](data), source: source)
        let bytes: [UInt8]
        if data.starts(with: Data("bplist".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            bytes = Array(String(describing: plist).utf8)
        } else {
            bytes = [UInt8](data)
        }

        var i = 0
        while i < bytes.count {
            guard Self.isBase64(bytes[i]) else { i += 1; continue }
            var end = i
            while end < bytes.count, Self.isBase64(bytes[end]) { end += 1 }
            if end - i == 22, end + 1 < bytes.count, bytes[end] == 0x3D, bytes[end + 1] == 0x3D {
                let found = rank(before: i, in: bytes)
                let label = found == .unlabelled ? Rank.embedded : found
                if let raw = Data(base64Encoded: String(decoding: bytes[i..<(end + 2)], as: UTF8.self)), raw.count == 16 {
                    add(raw.map { String(format: "%02x", $0) }.joined(), label, source)
                }
            } else if end - i >= 32 {
                scanHex(bytes, from: i, to: end, source: source)
            }
            i = end
        }
    }

    /// Keys kept as 16 raw bytes (protobuf fields and plist data) or as UTF-16 text.
    private mutating func scanRaw(_ b: [UInt8], source: String) {
        guard b.count >= 18 else { return }
        for i in 0..<(b.count - 17) where b[i + 1] == 0x10 {
            var start = i + 2
            if b[i] == 0x4F, b[i + 2] == 0x10 { start = i + 3 } else if b[i] & 7 != 2 || b[i] == 0 { continue }
            guard start + 16 <= b.count else { continue }
            let raw = b[start..<(start + 16)]
            // Real keys are random; text and padding are not.
            guard Set(raw).count >= 11, raw.contains(where: { $0 > 0x7F }) else { continue }
            add(raw.map { Self.hexPairs[Int($0)] }.joined(), .embedded, source)
        }
        var i = 0
        while i + 64 <= b.count {
            var n = 0
            while i + n * 2 + 1 < b.count, Self.isHex(b[i + n * 2]), b[i + n * 2 + 1] == 0 { n += 1 }
            if n == 32 {
                add(String(decoding: stride(from: i, to: i + 64, by: 2).map { b[$0] }, as: UTF8.self).lowercased(), .unlabelled, source)
            }
            i += max(1, n * 2)
        }
    }

    private static let hexPairs = (0...255).map { String(format: "%02x", $0) }

    /// SQLite stores columns back to back, so a key can touch the text before or after it.
    private mutating func scanHex(_ bytes: [UInt8], from: Int, to: Int, source: String) {
        var i = from
        while i < to {
            guard Self.isHex(bytes[i]) else { i += 1; continue }
            var end = i
            while end < to, Self.isHex(bytes[end]) { end += 1 }
            // "0x…" is how a plist prints raw data: the leading 0 ends at the x, so it splits off by itself.
            if end - i == 32 {
                add(String(decoding: bytes[i..<end], as: UTF8.self).lowercased(), rank(before: i, in: bytes), source)
            } else if end - i > 32, end - i <= 80 {
                let label = rank(before: i, in: bytes)
                for start in i...(end - 32) {
                    add(String(decoding: bytes[start..<(start + 32)], as: UTF8.self).lowercased(),
                        label == .pairingKey ? .pairingKey : .embedded, source)
                }
            }
            i = end
        }
    }

    private mutating func add(_ key: String, _ rank: Rank, _ source: String) {
        guard count < Self.limit || rank == .pairingKey else { return }
        guard Set(key).count > 4 else { return }
        ranked[rank.rawValue].append(key)
        if sources[key] == nil { sources[key] = source }
    }

    private func rank(before start: Int, in bytes: [UInt8]) -> Rank {
        let context = String(decoding: bytes[max(0, start - 28)..<start], as: UTF8.self)
            .lowercased().filter { $0.isLetter }
        if context.contains("encryptkey") || context.contains("authkey") || context.contains("enckey")
            || context.contains("bindkey") || context.contains("devicekey") { return .pairingKey }
        if context.contains("key") || context.contains("token") || context.contains("secret") { return .otherSecret }
        return .unlabelled
    }

    private static func isHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b | 0x20 >= 0x61 && b | 0x20 <= 0x66)
    }

    private static func isBase64(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b | 0x20 >= 0x61 && b | 0x20 <= 0x7A) || b == 0x2B || b == 0x2F
    }
}
