// Adapted from MushroomSquad/tg-ws-proxy-ios (8569bc6c35a5637dab52c1d152e86d311a4736da).
// Copyright (c) 2026 Flowseal and MushroomSquad. MIT; see ../LICENSE.
import Foundation

/// Splits TCP stream into MTProto transport packets for one-WS-frame-per-packet sends.
public final class MsgSplitter {
    private let dec: AesCtr?
    private var cipherBuf = Data()
    private var plainBuf = Data()
    private var disabled = false
    private let proto: UInt32

    /// The bridge already has transport plaintext after client CTR translation.
    /// Reuse it for framing instead of decrypting the relay ciphertext again.
    public init(proto: UInt32) {
        self.proto = proto
        self.dec = nil
    }

    public init(relayInit: Data, proto: UInt32) throws {
        self.proto = proto
        let key = relayInit.subdata(in: 8..<40)
        let iv = relayInit.subdata(in: 40..<56)
        let dec = try AesCtr.create(key: key, iv: iv)
        _ = try dec.update(ProtocolConstants.zero64)
        self.dec = dec
    }

    public func split(_ chunk: Data) throws -> [Data] {
        if chunk.isEmpty { return [] }
        guard let dec else { throw LocalProxyProtocolError.invalidPacket }
        try validate(chunk, plainCount: chunk.count)
        return try append(chunk, plain: dec.update(chunk))
    }

    public func split(_ chunk: Data, plain: Data) throws -> [Data] {
        // Never mix externally supplied plaintext with an independently advanced
        // CTR decoder. Each splitter uses one mode for its entire lifetime.
        guard self.dec == nil else { throw LocalProxyProtocolError.invalidPacket }
        return try append(chunk, plain: plain)
    }

    private func validate(_ chunk: Data, plainCount: Int) throws {
        guard chunk.count == plainCount else { throw LocalProxyProtocolError.invalidPacket }
        if chunk.isEmpty { return }
        if disabled { throw LocalProxyProtocolError.invalidPacket }
        guard cipherBuf.count + chunk.count <= ProtocolConstants.maximumBufferedBytes else { throw LocalProxyProtocolError.invalidPacket }
    }

    private func append(_ chunk: Data, plain: Data) throws -> [Data] {
        try validate(chunk, plainCount: plain.count)
        if chunk.isEmpty { return [] }
        cipherBuf.append(chunk)
        plainBuf.append(plain)

        var parts: [Data] = []
        var offset = 0
        let size = cipherBuf.count
        while offset < size {
            guard let packetLen = nextPacketLen(offset: offset, avail: size - offset) else { break }
            if packetLen <= 0 {
                disabled = true
                throw LocalProxyProtocolError.invalidPacket
            }
            parts.append(cipherBuf.subdata(in: offset..<(offset + packetLen)))
            offset += packetLen
        }

        if offset > 0 {
            cipherBuf = Data(cipherBuf.suffix(from: offset))
            plainBuf = Data(plainBuf.suffix(from: offset))
        }
        return parts
    }

    public func flush() -> [Data] {
        if cipherBuf.isEmpty { return [] }
        let tail = cipherBuf
        cipherBuf = Data()
        plainBuf = Data()
        return [tail]
    }

    private func nextPacketLen(offset: Int, avail: Int) -> Int? {
        if avail <= 0 { return nil }
        switch proto {
        case ProtocolConstants.protoAbridgedInt:
            return nextAbridged(offset: offset, avail: avail)
        case ProtocolConstants.protoIntermediateInt, ProtocolConstants.protoPaddedIntermediateInt:
            return nextIntermediate(offset: offset, avail: avail)
        default:
            return 0
        }
    }

    private func nextAbridged(offset: Int, avail: Int) -> Int? {
        let first = Int(plainBuf[offset])
        let headerLen: Int
        let payloadLen: Int
        if first == 0x7F || first == 0xFF {
            if avail < 4 { return nil }
            payloadLen = (
                Int(plainBuf[offset + 1]) |
                (Int(plainBuf[offset + 2]) << 8) |
                (Int(plainBuf[offset + 3]) << 16)
            ) * 4
            headerLen = 4
        } else {
            payloadLen = (first & 0x7F) * 4
            headerLen = 1
        }
        if payloadLen <= 0 || payloadLen > ProtocolConstants.maximumPacketLength { return 0 }
        let packetLen = headerLen + payloadLen
        if avail < packetLen { return nil }
        return packetLen
    }

    private func nextIntermediate(offset: Int, avail: Int) -> Int? {
        if avail < 4 { return nil }
        // Keep byte conversion, shifts and masking separate: the Swift type
        // checker otherwise exhausts its expression budget on Data subscripts.
        let byte0: UInt32 = UInt32(plainBuf[offset])
        let byte1: UInt32 = UInt32(plainBuf[offset + 1])
        let byte2: UInt32 = UInt32(plainBuf[offset + 2])
        let byte3: UInt32 = UInt32(plainBuf[offset + 3])
        var length: UInt32 = byte0
        length |= byte1 << 8
        length |= byte2 << 16
        length |= byte3 << 24
        let payloadLen = Int(length & UInt32(0x7FFF_FFFF))
        if payloadLen <= 0 { return 0 }
        if payloadLen > ProtocolConstants.maximumPacketLength { return 0 }
        let packetLen = 4 + payloadLen
        if avail < packetLen { return nil }
        return packetLen
    }
}
