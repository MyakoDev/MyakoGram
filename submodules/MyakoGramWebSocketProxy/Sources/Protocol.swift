// Adapted from MushroomSquad/tg-ws-proxy-ios (8569bc6c35a5637dab52c1d152e86d311a4736da).
// Copyright (c) 2026 Flowseal and MushroomSquad. MIT; see ../LICENSE.
import Foundation

public enum ProtocolConstants {
    public static let maximumPacketLength = 16 * 1024 * 1024
    public static let maximumBufferedBytes = maximumPacketLength + 64 * 1024
    public static let zero64 = Data(count: 64)
    public static let handshakeLen = 64
    public static let skipLen = 8
    public static let prekeyLen = 32
    public static let keyLen = 32
    public static let ivLen = 16
    public static let protoTagPos = 56
    public static let dcIdxPos = 60

    public static let protoTagAbridged = Data([0xEF, 0xEF, 0xEF, 0xEF])
    public static let protoTagIntermediate = Data([0xEE, 0xEE, 0xEE, 0xEE])
    public static let protoTagSecure = Data([0xDD, 0xDD, 0xDD, 0xDD])

    public static let protoAbridgedInt: UInt32 = 0xEFEFEFEF
    public static let protoIntermediateInt: UInt32 = 0xEEEEEEEE
    public static let protoPaddedIntermediateInt: UInt32 = 0xDDDDDDDD

    public static let reservedFirstBytes: Set<UInt8> = [0xEF]
    public static let reservedStarts: Set<[UInt8]> = [
        [0x48, 0x45, 0x41, 0x44],
        [0x50, 0x4F, 0x53, 0x54],
        [0x47, 0x45, 0x54, 0x20],
        [0xEE, 0xEE, 0xEE, 0xEE],
        [0xDD, 0xDD, 0xDD, 0xDD],
        [0x16, 0x03, 0x01, 0x02],
    ]
    public static let reservedContinue = Data([0, 0, 0, 0])

}

enum LocalProxyProtocolError: Error { case invalidPacket }
