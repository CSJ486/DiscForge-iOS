import Foundation

/// Standard IEEE 802.3 CRC-32 (zlib / ZIP / PNG polynomial 0xEDB88320).
struct Crc32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    private var state: UInt32 = 0xFFFF_FFFF

    init() {}

    mutating func update(_ bytes: [UInt8], offset: Int = 0, length: Int? = nil) {
        let end = offset + (length ?? (bytes.count - offset))
        var s = state
        var i = offset
        while i < end {
            s = Crc32.table[Int((s ^ UInt32(bytes[i])) & 0xFF)] ^ (s >> 8)
            i += 1
        }
        state = s
    }

    /// The CRC of everything fed so far (does not reset the state).
    var value: UInt32 { state ^ 0xFFFF_FFFF }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c = Crc32()
        c.update(bytes)
        return c.value
    }
}
