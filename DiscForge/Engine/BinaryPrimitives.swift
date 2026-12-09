import Foundation

/// Port of `BinaryPrimitives.kt`. All offsets are byte offsets into `buf`.
enum BinaryPrimitives {

    static let SECTOR_SIZE = 2048

    // MARK: Integers

    static func putU16LE(buf: inout [UInt8], offset: Int, value: Int) {
        buf[offset] = UInt8(truncatingIfNeeded: value)
        buf[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    static func putU16BE(buf: inout [UInt8], offset: Int, value: Int) {
        buf[offset] = UInt8(truncatingIfNeeded: value >> 8)
        buf[offset + 1] = UInt8(truncatingIfNeeded: value)
    }

    static func putBoth16(buf: inout [UInt8], offset: Int, value: Int) {
        putU16LE(buf: &buf, offset: offset, value: value)
        putU16BE(buf: &buf, offset: offset + 2, value: value)
    }

    static func putU32LE(buf: inout [UInt8], offset: Int, value: Int) {
        buf[offset] = UInt8(truncatingIfNeeded: value)
        buf[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        buf[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        buf[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    static func putU32BE(buf: inout [UInt8], offset: Int, value: Int) {
        buf[offset] = UInt8(truncatingIfNeeded: value >> 24)
        buf[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        buf[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        buf[offset + 3] = UInt8(truncatingIfNeeded: value)
    }

    static func putBoth32(buf: inout [UInt8], offset: Int, value: Int) {
        putU32LE(buf: &buf, offset: offset, value: value)
        putU32BE(buf: &buf, offset: offset + 4, value: value)
    }

    static func putU64LE(buf: inout [UInt8], offset: Int, value: Int) {
        for i in 0..<8 {
            buf[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8))
        }
    }

    static func getU16LE(buf: [UInt8], offset: Int) -> Int {
        return Int(buf[offset]) | (Int(buf[offset + 1]) << 8)
    }

    static func getU32LE(buf: [UInt8], offset: Int) -> Int {
        return Int(buf[offset])
            | (Int(buf[offset + 1]) << 8)
            | (Int(buf[offset + 2]) << 16)
            | (Int(buf[offset + 3]) << 24)
    }

    static func getU64LE(buf: [UInt8], offset: Int) -> Int {
        var result = 0
        for i in 0..<8 {
            result |= Int(buf[offset + i]) << (i * 8)
        }
        return result
    }

    // MARK: Text encoding helpers

    /// Java `String.toByteArray(US_ASCII)`: non-ASCII scalars become '?'.
    static func encodeAscii(_ text: String) -> [UInt8] {
        return text.unicodeScalars.map { $0.value < 128 ? UInt8($0.value) : UInt8(ascii: "?") }
    }

    /// Java `String.toByteArray(UTF_16BE)` (no BOM).
    static func encodeUtf16BE(_ text: String) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(text.utf16.count * 2)
        for unit in text.utf16 {
            out.append(UInt8(truncatingIfNeeded: unit >> 8))
            out.append(UInt8(truncatingIfNeeded: unit))
        }
        return out
    }

    /// Java `String(bytes, offset, length, ISO_8859_1)`.
    static func decodeLatin1(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        if length <= 0 { return "" }
        var scalars = String.UnicodeScalarView()
        for i in offset..<(offset + length) {
            scalars.append(Unicode.Scalar(bytes[i]))
        }
        return String(scalars)
    }

    /// Java `String(bytes, offset, length, US_ASCII)`.
    static func decodeAscii(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        if length <= 0 { return "" }
        let replacement: Unicode.Scalar = "\u{FFFD}"
        var scalars = String.UnicodeScalarView()
        for i in offset..<(offset + length) {
            let b = bytes[i]
            if b < 128 {
                scalars.append(Unicode.Scalar(b))
            } else {
                scalars.append(replacement)
            }
        }
        return String(scalars)
    }

    /// Java `String(bytes, offset, length, UTF_16BE)`; a dangling odd byte is ignored.
    static func decodeUtf16BE(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        if length < 2 { return "" }
        var units = [UInt16]()
        units.reserveCapacity(length / 2)
        var i = offset
        let end = offset + (length - (length % 2))
        while i < end {
            units.append((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1]))
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Java `String(bytes, offset, length, UTF_8)`.
    static func decodeUtf8(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        if length <= 0 { return "" }
        return String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
    }

    static func putAsciiPadded(buf: inout [UInt8], offset: Int, length: Int, text: String, padByte: UInt8 = 0x20) {
        buf.fill(padByte, from: offset, to: offset + length)
        let raw = encodeAscii(text)
        let copyLen = min(raw.count, length)
        if copyLen > 0 {
            buf.copyBytes(from: raw, sourceOffset: 0, destOffset: offset, length: copyLen)
        }
    }

    static func putJolietPadded(buf: inout [UInt8], offset: Int, length: Int, text: String) {
        // Joliet space padding is 0x00 0x20 in UTF-16BE
        var i = 0
        while i + 1 < length {
            buf[offset + i] = 0x00
            buf[offset + i + 1] = 0x20
            i += 2
        }
        let raw = encodeUtf16BE(text)
        let copyLen = min(raw.count, length - (length % 2))
        if copyLen > 0 {
            buf.copyBytes(from: raw, sourceOffset: 0, destOffset: offset, length: copyLen)
        }
    }

    // MARK: Dates

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        return cal
    }()

    private struct UtcFields {
        var year: Int
        var month: Int
        var day: Int
        var hour: Int
        var minute: Int
        var second: Int
        var millisecond: Int
    }

    private static func utcFields(millis: Int) -> UtcFields {
        // floor division so that negative timestamps stay consistent
        var seconds = millis / 1000
        var rem = millis % 1000
        if rem < 0 {
            rem += 1000
            seconds -= 1
        }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let c = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return UtcFields(
            year: c.year ?? 1970,
            month: c.month ?? 1,
            day: c.day ?? 1,
            hour: c.hour ?? 0,
            minute: c.minute ?? 0,
            second: c.second ?? 0,
            millisecond: rem
        )
    }

    static func putIso17DateTime(buf: inout [UInt8], offset: Int, millis: Int) {
        let f = utcFields(millis: millis)
        let str = String(format: "%04ld%02ld%02ld%02ld%02ld%02ld00",
                         f.year, f.month, f.day, f.hour, f.minute, f.second)
        putAsciiPadded(buf: &buf, offset: offset, length: 16, text: str, padByte: 0x30)
        buf[offset + 16] = 0 // UTC offset in 15-min intervals
    }

    static func putIso7DateTime(buf: inout [UInt8], offset: Int, millis: Int) {
        let f = utcFields(millis: millis)
        buf[offset] = UInt8(truncatingIfNeeded: (f.year - 1900).coerceIn(0, 255))
        buf[offset + 1] = UInt8(truncatingIfNeeded: f.month)
        buf[offset + 2] = UInt8(truncatingIfNeeded: f.day)
        buf[offset + 3] = UInt8(truncatingIfNeeded: f.hour)
        buf[offset + 4] = UInt8(truncatingIfNeeded: f.minute)
        buf[offset + 5] = UInt8(truncatingIfNeeded: f.second)
        buf[offset + 6] = 0 // GMT offset
    }

    static func putUdfTimestamp(buf: inout [UInt8], offset: Int, millis: Int) {
        let f = utcFields(millis: millis)
        // Type 1 (UTC) in bits 15..12, timezone 0 (signed 12-bit)
        putU16LE(buf: &buf, offset: offset + 0, value: 0x1000)
        putU16LE(buf: &buf, offset: offset + 2, value: f.year)
        buf[offset + 4] = UInt8(truncatingIfNeeded: f.month)
        buf[offset + 5] = UInt8(truncatingIfNeeded: f.day)
        buf[offset + 6] = UInt8(truncatingIfNeeded: f.hour)
        buf[offset + 7] = UInt8(truncatingIfNeeded: f.minute)
        buf[offset + 8] = UInt8(truncatingIfNeeded: f.second)
        buf[offset + 9] = UInt8(truncatingIfNeeded: f.millisecond / 10)
        buf[offset + 10] = 0
        buf[offset + 11] = 0
    }

    // MARK: UDF

    // ECMA-167 4/7.2 CRC-16-CCITT (polynomial 0x1021, initial value 0)
    private static let crcTable: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = i << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = ((crc << 1) ^ 0x1021) & 0xFFFF
                } else {
                    crc = (crc << 1) & 0xFFFF
                }
            }
            table[i] = crc
        }
        return table
    }()

    static func udfCrc16(buf: [UInt8], offset: Int, length: Int) -> Int {
        var crc = 0
        if length <= 0 { return crc }
        for i in 0..<length {
            let b = Int(buf[offset + i])
            crc = ((crc << 8) ^ crcTable[((crc >> 8) ^ b) & 0xFF]) & 0xFFFF
        }
        return crc
    }

    static func writeUdfDescriptorTag(
        buf: inout [UInt8],
        offset: Int,
        tagId: Int,
        descriptorVersion: Int,
        tagSerialNumber: Int,
        tagLocationLba: Int,
        totalDescriptorLength: Int
    ) {
        let crcLen = (totalDescriptorLength - 16).coerceAtLeast(0)
        let crc = udfCrc16(buf: buf, offset: offset + 16, length: crcLen)

        putU16LE(buf: &buf, offset: offset + 0, value: tagId)
        putU16LE(buf: &buf, offset: offset + 2, value: descriptorVersion)
        buf[offset + 4] = 0 // checksum placeholder
        buf[offset + 5] = 0 // reserved
        putU16LE(buf: &buf, offset: offset + 6, value: tagSerialNumber)
        putU16LE(buf: &buf, offset: offset + 8, value: crc)
        putU16LE(buf: &buf, offset: offset + 10, value: crcLen)
        putU32LE(buf: &buf, offset: offset + 12, value: tagLocationLba)

        var sum = 0
        for i in 0..<16 where i != 4 {
            sum = (sum + Int(buf[offset + i])) & 0xFF
        }
        buf[offset + 4] = UInt8(truncatingIfNeeded: sum)
    }

    static func putUdfDString(buf: inout [UInt8], offset: Int, fieldLen: Int, text: String) {
        buf.fill(0, from: offset, to: offset + fieldLen)
        if text.isEmpty || fieldLen < 2 { return }
        let isLatin1 = text.utf16.allSatisfy { $0 <= 0xFF }
        let maxPayload = fieldLen - 2
        if isLatin1 {
            let encoded = text.utf16.map { UInt8(truncatingIfNeeded: $0) }
            let len = min(encoded.count, maxPayload)
            buf[offset] = 8
            if len > 0 {
                buf.copyBytes(from: encoded, sourceOffset: 0, destOffset: offset + 1, length: len)
            }
            buf[offset + fieldLen - 1] = UInt8(truncatingIfNeeded: 1 + len)
        } else {
            let raw = encodeUtf16BE(text)
            let len = min(raw.count, maxPayload - (maxPayload % 2))
            buf[offset] = 16
            if len > 0 {
                buf.copyBytes(from: raw, sourceOffset: 0, destOffset: offset + 1, length: len)
            }
            buf[offset + fieldLen - 1] = UInt8(truncatingIfNeeded: 1 + len)
        }
    }

    static func encodeUdfCs0Identifier(text: String) -> [UInt8] {
        if text.isEmpty { return [] }
        let isLatin1 = text.utf16.allSatisfy { $0 <= 0xFF }
        if isLatin1 {
            return [8] + text.utf16.map { UInt8(truncatingIfNeeded: $0) }
        } else {
            return [16] + encodeUtf16BE(text)
        }
    }

    static func decodeUdfCs0(bytes: [UInt8], offset: Int, length: Int) -> String {
        if length <= 0 { return "" }
        switch Int(bytes[offset]) {
        case 8:
            return decodeLatin1(bytes, offset: offset + 1, length: length - 1)
        case 16:
            return decodeUtf16BE(bytes, offset: offset + 1, length: length - 1)
        default:
            return decodeUtf8(bytes, offset: offset, length: length)
        }
    }

    static func putUdfEntityId(
        buf: inout [UInt8],
        offset: Int,
        flags: Int,
        identifier: String,
        suffixBytes: [UInt8]
    ) {
        buf.fill(0, from: offset, to: offset + 32)
        buf[offset] = UInt8(truncatingIfNeeded: flags)
        let idBytes = encodeAscii(identifier)
        let idLen = min(idBytes.count, 23)
        if idLen > 0 {
            buf.copyBytes(from: idBytes, sourceOffset: 0, destOffset: offset + 1, length: idLen)
        }
        let suffixLen = min(suffixBytes.count, 8)
        if suffixLen > 0 {
            buf.copyBytes(from: suffixBytes, sourceOffset: 0, destOffset: offset + 24, length: suffixLen)
        }
    }

    static func intToBcd(value: Int) -> UInt8 {
        let tens = (value / 10) % 10
        let ones = value % 10
        return UInt8(truncatingIfNeeded: (tens << 4) | ones)
    }

    // ECMA-130 / Yellow Book Mode 1 & Mode 2 Form 1 EDC CRC-32 (reflected polynomial 0xD8018001)
    private static let edcTable: [UInt32] = {
        let poly: UInt32 = 0xD801_8001
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ poly : (crc >> 1)
            }
            table[i] = crc
        }
        return table
    }()

    static func computeEdc(buf: [UInt8], offset: Int, length: Int) -> Int {
        var edc: UInt32 = 0
        for i in 0..<length {
            let b = UInt32(buf[offset + i])
            edc = (edc >> 8) ^ edcTable[Int((edc ^ b) & 0xFF)]
        }
        return Int(edc)
    }
}
