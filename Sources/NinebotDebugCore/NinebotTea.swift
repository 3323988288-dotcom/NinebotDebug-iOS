import Foundation

/// Port of `com.reawork.tftpatcher.NinebotTea`.
///
/// The firmware container used by the vendor flashing tool: a TEA-CBC variant
/// with a per-1024-bytes key schedule update, a 4-byte little-endian word
/// checksum and a fixed default key. The Android repository shipped it but never
/// called it — the bundled `.bin` assets are already encrypted with the same
/// scheme upstream — so the iOS build keeps it as a byte-compatible primitive
/// (covered by vectors generated from the Java class) rather than dropping it.
public struct NinebotTea {
    public enum Failure: Error, Equatable {
        case encryptedSizeNotAligned
        case checksumMismatch
        case emptyInput
    }

    private static let defaultKey: [UInt8] = [
        0xFE, 0x80, 0x1C, 0xB2,
        0xD1, 0xEF, 0x41, 0xA6,
        0xA4, 0x17, 0x31, 0xF5,
        0xA0, 0x68, 0x24, 0xF0
    ]
    private static let delta: UInt32 = 0x9E3779B9
    private static let rounds = 32

    public init() {}

    // MARK: - Public API

    /// Java semantics: pad to a 4-byte boundary, force a whole 8-byte block by
    /// appending 4 bytes when already aligned, then append the checksum word.
    public func encrypt(_ input: [UInt8]) -> [UInt8] {
        var padded = Self.putChecksumAndPad(input)
        var key = Self.initialKey()
        var previous = [UInt8](repeating: 0, count: 8)
        var processed = 0

        var offset = 0
        while offset < padded.count {
            if processed == 1024 {
                key = Self.updateKey(key)
                processed = 0
            }
            var y = Self.readIntLE(padded, offset) ^ Self.readIntLE(previous, 0)
            var z = Self.readIntLE(padded, offset + 4) ^ Self.readIntLE(previous, 4)
            var sum: UInt32 = 0
            for _ in 0..<Self.rounds {
                // Java int arithmetic wraps; Swift would trap, so every add/sub
                // is the wrapping variant. This is load-bearing, not cosmetic.
                sum = sum &+ Self.delta
                y = y &+ (((z << 4) &+ key[0]) ^ (z &+ sum) ^ ((z >> 5) &+ key[1]))
                z = z &+ (((y << 4) &+ key[2]) ^ (y &+ sum) ^ ((y >> 5) &+ key[3]))
            }
            Self.writeIntLE(&padded, offset, y)
            Self.writeIntLE(&padded, offset + 4, z)
            previous = Array(padded[offset..<(offset + 8)])
            processed += 8
            offset += 8
        }
        return padded
    }

    /// Returns the plaintext *including* the zero padding the encoder applied,
    /// exactly as the Java implementation does (it only strips the checksum word).
    public func decrypt(_ input: [UInt8]) throws -> [UInt8] {
        guard !input.isEmpty else { throw Failure.emptyInput }
        guard input.count % 8 == 0 else { throw Failure.encryptedSizeNotAligned }

        var plain = input
        var key = Self.initialKey()
        var previous = [UInt8](repeating: 0, count: 8)
        var processed = 0

        var offset = 0
        while offset < plain.count {
            if processed == 1024 {
                key = Self.updateKey(key)
                processed = 0
            }
            var y = Self.readIntLE(plain, offset)
            var z = Self.readIntLE(plain, offset + 4)
            var sum = Self.delta &* UInt32(Self.rounds)
            for _ in 0..<Self.rounds {
                z = z &- (((y << 4) &+ key[2]) ^ (y &+ sum) ^ ((y >> 5) &+ key[3]))
                y = y &- (((z << 4) &+ key[0]) ^ (z &+ sum) ^ ((z >> 5) &+ key[1]))
                sum = sum &- Self.delta
            }
            Self.writeIntLE(&plain, offset, y ^ Self.readIntLE(previous, 0))
            Self.writeIntLE(&plain, offset + 4, z ^ Self.readIntLE(previous, 4))
            previous = Array(input[offset..<(offset + 8)])
            processed += 8
            offset += 8
        }

        let expected = Self.readIntLE(plain, plain.count - 4)
        let actual = Self.checksum(plain, length: plain.count - 4)
        guard expected == actual else { throw Failure.checksumMismatch }
        return Array(plain[0..<(plain.count - 4)])
    }

    // MARK: - Container formatting

    private static func putChecksumAndPad(_ input: [UInt8]) -> [UInt8] {
        var aligned = (input.count + 3) & ~3
        if aligned & 7 == 0 { aligned += 4 }
        var data = [UInt8](repeating: 0, count: aligned)
        for index in 0..<min(input.count, data.count) { data[index] = input[index] }
        let sum = checksum(data, length: data.count)
        data.append(UInt8(sum & 0xFF))
        data.append(UInt8((sum >> 8) & 0xFF))
        data.append(UInt8((sum >> 16) & 0xFF))
        data.append(UInt8((sum >> 24) & 0xFF))
        return data
    }

    private static func checksum(_ data: [UInt8], length: Int) -> UInt32 {
        var sum: UInt32 = 0
        var offset = 0
        while offset < length {
            sum = sum &+ readIntLE(data, offset)
            offset += 4
        }
        let folded = ((sum >> 16) & 0xFFFF) | ((sum & 0xFFFF) << 16)
        return ~folded
    }

    private static func initialKey() -> [UInt32] {
        (0..<4).map { readIntLE(defaultKey, $0 * 4) }
    }

    private static func updateKey(_ key: [UInt32]) -> [UInt32] {
        (0..<4).map { index in
            let value = key[index]
            var updated: UInt32 = 0
            for byteIndex in 0..<4 {
                let source = (value >> UInt32(byteIndex * 8)) & 0xFF
                let transformed = (source + UInt32(index * 4 + byteIndex)) & 0xFF
                updated |= transformed << UInt32(byteIndex * 8)
            }
            return updated
        }
    }

    // MARK: - Little-endian word helpers

    private static func readIntLE(_ data: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func writeIntLE(_ data: inout [UInt8], _ offset: Int, _ value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
