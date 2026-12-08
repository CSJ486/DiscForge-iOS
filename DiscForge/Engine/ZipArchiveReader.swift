import Foundation
import Compression

/// One entry of a ZIP archive.
struct ZipEntryRecord {
    let name: String
    let isDirectory: Bool
    let data: [UInt8]
}

/// Minimal ZIP reader (stored + deflate) used for the bundled VCD template.
/// Replaces `java.util.zip.ZipInputStream`.
enum ZipArchiveReader {

    /// Reads every entry of the archive, in central-directory order.
    static func readEntries(from archive: [UInt8]) throws -> [ZipEntryRecord] {
        guard let eocd = findEndOfCentralDirectory(archive) else {
            throw DiscForgeError.io("Not a valid ZIP archive")
        }
        let entryCount = readU16(archive, eocd + 10)
        var cdOffset = readU32(archive, eocd + 16)
        var results = [ZipEntryRecord]()

        for _ in 0..<entryCount {
            if cdOffset + 46 > archive.count || readU32(archive, cdOffset) != 0x02014B50 {
                throw DiscForgeError.io("Corrupt ZIP central directory")
            }
            let method = readU16(archive, cdOffset + 10)
            let compressedSize = readU32(archive, cdOffset + 20)
            let uncompressedSize = readU32(archive, cdOffset + 24)
            let nameLen = readU16(archive, cdOffset + 28)
            let extraLen = readU16(archive, cdOffset + 30)
            let commentLen = readU16(archive, cdOffset + 32)
            let localHeaderOffset = readU32(archive, cdOffset + 42)
            if cdOffset + 46 + nameLen > archive.count {
                throw DiscForgeError.io("Corrupt ZIP entry name")
            }
            let name = BinaryPrimitives.decodeUtf8(archive, offset: cdOffset + 46, length: nameLen)
            cdOffset += 46 + nameLen + extraLen + commentLen

            let isDirectory = name.hasSuffix("/") || name.hasSuffix("\\")
            if isDirectory {
                results.append(ZipEntryRecord(name: name, isDirectory: true, data: []))
                continue
            }

            if localHeaderOffset + 30 > archive.count || readU32(archive, localHeaderOffset) != 0x04034B50 {
                throw DiscForgeError.io("Corrupt ZIP local header for \(name)")
            }
            let localNameLen = readU16(archive, localHeaderOffset + 26)
            let localExtraLen = readU16(archive, localHeaderOffset + 28)
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            if dataStart + compressedSize > archive.count {
                throw DiscForgeError.io("Truncated ZIP entry \(name)")
            }
            let raw = Array(archive[dataStart..<(dataStart + compressedSize)])

            switch method {
            case 0:
                results.append(ZipEntryRecord(name: name, isDirectory: false, data: raw))
            case 8:
                let inflated = try inflate(raw, expectedSize: uncompressedSize, entryName: name)
                results.append(ZipEntryRecord(name: name, isDirectory: false, data: inflated))
            default:
                throw DiscForgeError.unsupported("Unsupported ZIP compression method \(method) in \(name)")
            }
        }
        return results
    }

    /// Reads a single entry by exact name.
    static func readEntry(named entryPath: String, from archive: [UInt8]) throws -> [UInt8] {
        let entries = try readEntries(from: archive)
        guard let entry = entries.first(where: { $0.name == entryPath && !$0.isDirectory }) else {
            throw DiscForgeError.io("Entry \(entryPath) not found in archive")
        }
        return entry.data
    }

    // MARK: Helpers

    private static func readU16(_ buf: [UInt8], _ offset: Int) -> Int {
        return Int(buf[offset]) | (Int(buf[offset + 1]) << 8)
    }

    private static func readU32(_ buf: [UInt8], _ offset: Int) -> Int {
        return Int(buf[offset])
            | (Int(buf[offset + 1]) << 8)
            | (Int(buf[offset + 2]) << 16)
            | (Int(buf[offset + 3]) << 24)
    }

    private static func findEndOfCentralDirectory(_ buf: [UInt8]) -> Int? {
        if buf.count < 22 { return nil }
        var pos = buf.count - 22
        let lowest = max(0, buf.count - 22 - 65_535)
        while pos >= lowest {
            if buf[pos] == 0x50 && buf[pos + 1] == 0x4B && buf[pos + 2] == 0x05 && buf[pos + 3] == 0x06 {
                return pos
            }
            pos -= 1
        }
        return nil
    }

    /// Raw DEFLATE decode through Apple's Compression framework (COMPRESSION_ZLIB is raw deflate).
    private static func inflate(_ input: [UInt8], expectedSize: Int, entryName: String) throws -> [UInt8] {
        if expectedSize == 0 { return [] }
        if input.isEmpty { throw DiscForgeError.io("Empty compressed data for \(entryName)") }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let written = input.withUnsafeBufferPointer { src -> Int in
            output.withUnsafeMutableBufferPointer { dst -> Int in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, expectedSize, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        if written != expectedSize {
            throw DiscForgeError.io("Failed to inflate \(entryName)")
        }
        return output
    }
}
