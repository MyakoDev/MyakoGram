import Foundation

// Passive, bounded inspection of the first TLS record. Never logs ClientHello bytes or names.
struct TLSClientHelloObserver {
    private var bytes = [UInt8]()
    private var finished = false
    // 19 = expected name, 20 = different name, 21 = no SNI, 22 = unavailable/malformed.
    mutating func receive(_ data: Data?, complete: Bool, expectedHost: String) -> Int? {
        guard !finished else { return nil }
        if let data { bytes.append(contentsOf: data.prefix(max(0, 18437 - bytes.count))) }
        func done(_ result: Int) -> Int { finished = true; bytes.removeAll(); return result }
        guard bytes.count >= 5 else { return complete ? done(22) : nil }
        guard bytes[0] == 22 else { return done(22) }
        let recordLength = Int(bytes[3]) * 256 + Int(bytes[4])
        guard recordLength >= 4, recordLength <= 18432 else { return done(22) }
        let end = 5 + recordLength
        guard bytes.count >= end else { return complete ? done(22) : nil }
        guard bytes[5] == 1 else { return done(22) }
        let handshakeLength = Int(bytes[6]) << 16 | Int(bytes[7]) << 8 | Int(bytes[8])
        // A ClientHello spanning TLS records cannot be determined from this record alone.
        guard handshakeLength + 9 <= end else { return done(22) }
        let limit = 9 + handshakeLength
        var index = 9
        func take(_ count: Int) -> Bool {
            guard count >= 0, index <= limit, count <= limit - index else { return false }
            index += count
            return true
        }
        func number(_ count: Int) -> Int? {
            guard count == 1 || count == 2, index + count <= limit else { return nil }
            let value = count == 1 ? Int(bytes[index]) : Int(bytes[index]) * 256 + Int(bytes[index + 1])
            index += count
            return value
        }
        guard take(34), let sessionLength = number(1), take(sessionLength),
              let cipherLength = number(2), take(cipherLength),
              let compressionLength = number(1), take(compressionLength) else { return done(22) }
        if index == limit { return done(21) }
        guard let extensionsLength = number(2), index + extensionsLength == limit else { return done(22) }
        while index < limit {
            guard let kind = number(2), let length = number(2), index + length <= limit else { return done(22) }
            let extensionEnd = index + length
            if kind == 0 {
                guard length >= 2, let listLength = number(2), index + listLength == extensionEnd else { return done(22) }
                while index < extensionEnd {
                    guard let nameType = number(1), let nameLength = number(2), nameLength > 0,
                          index + nameLength <= extensionEnd else { return done(22) }
                    if nameType == 0 {
                        let name = String(bytes: bytes[index..<(index + nameLength)], encoding: .ascii)
                        guard let name else { return done(22) }
                        return done(name.caseInsensitiveCompare(expectedHost) == .orderedSame ? 19 : 20)
                    }
                    index += nameLength
                }
                return done(21)
            }
            index = extensionEnd
        }
        return done(21)
    }
}
