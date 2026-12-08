import Foundation

struct DiscUtilsAnalysis {
    var filename: String
    var totalBytes: Int
    var detectedContainer: String
    var geometrySummary: String
    var partitionOrVolumeLines: [String]
    var lba0HexDump: String
    var isVhdFixed: Bool = false
}

/// Low-level disc & filesystem utility toolkit: sector hex viewer, MBR/FAT BPB/ISO PVD/UDF/Fixed-VHD
/// structure decoder, LBA/MSF/CHS calculator, and VHD <-> IMG tools.
enum DiscUtilsEngine {

    private static let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE

    static func formatSectorHexDump(data: [UInt8], baseOffset: Int = 0, maxBytes: Int = 512) -> String {
        let limit = min(data.count, maxBytes)
        var sb = ""
        var pos = 0
        while pos < limit {
            sb += String(format: "%08lX  ", baseOffset + pos)
            for i in 0..<16 {
                if pos + i < limit {
                    sb += String(format: "%02X ", Int(data[pos + i]))
                } else {
                    sb += "   "
                }
                if i == 7 { sb += " " }
            }
            sb += " |"
            for i in 0..<16 {
                if pos + i < limit {
                    let c = Int(data[pos + i])
                    if c >= 32 && c <= 126 {
                        // UInt8 is always a valid Unicode scalar value, so this initializer
                        // is non-optional and must not be used with conditional binding.
                        sb.unicodeScalars.append(Unicode.Scalar(UInt8(c)))
                    } else {
                        sb += "."
                    }
                }
            }
            sb += "|\n"
            pos += 16
        }
        return sb
    }

    static func inspectContainerAndFilesystems(
        source: RandomAccessSectorSource,
        filename: String
    ) throws -> DiscUtilsAnalysis {
        let totalBytes = source.totalRawBytes
        var lines = [String]()

        var sec0 = [UInt8](repeating: 0, count: min(512, totalBytes).coerceAtLeast(1))
        if totalBytes > 0 {
            let want = sec0.count
            _ = try source.readRawBytesAt(fileOffset: 0, dest: &sec0, destOff: 0, length: want)
        }

        var detected = "Raw Disc / Unknown"
        var geomSummary = "\(totalBytes) bytes (\(totalBytes / 512) x 512B sectors)"
        var isVhdFixed = false

        // 1. VHD footer ("conectix")
        if totalBytes >= 1024 {
            var tail = [UInt8](repeating: 0, count: 512)
            _ = try source.readRawBytesAt(fileOffset: totalBytes - 512, dest: &tail, destOff: 0, length: 512)
            let cookie = BinaryPrimitives.decodeAscii(tail, offset: 0, length: 8)
            if cookie == "conectix" {
                isVhdFixed = getU32BE(tail, 60) == 2
                let origSize = getU64BE(tail, 40)
                let curSize = getU64BE(tail, 48)
                let cyls = getU16BE(tail, 56)
                let heads = Int(tail[58])
                let spt = Int(tail[59])
                let creator = BinaryPrimitives.decodeAscii(tail, offset: 28, length: 4)
                let diskType: String
                switch getU32BE(tail, 60) {
                case 2: diskType = "Fixed Hard Disk"
                case 3: diskType = "Dynamic Hard Disk"
                case 4: diskType = "Differencing Hard Disk"
                default: diskType = "Unknown"
                }
                detected = "Microsoft Virtual Hard Disk (.VHD • \(diskType))"
                geomSummary = "Virtual Size: \(CapacityCalculator.formatBytes(bytes: curSize)) • CHS \(cyls)/\(heads)/\(spt)"
                lines.append("VHD Cookie: conectix | Creator: '\(creator)' | Original: \(origSize) B")
            }
        }

        // 2. ISO 9660 PVD at LBA 16
        if totalBytes >= 17 * SECTOR_SIZE {
            if let lba16 = try? source.readSector(lba: 16),
               BinaryPrimitives.decodeAscii(lba16, offset: 1, length: 5) == "CD001" {
                let vol = BinaryPrimitives.decodeAscii(lba16, offset: 40, length: 32).trimmingCharacters(in: .whitespacesAndNewlines)
                let volSecs = BinaryPrimitives.getU32LE(buf: lba16, offset: 80)
                let secModeStr = source.isRaw2352 ? "2352 B Raw BIN/MDF" : "2048 B ISO"
                detected = "Optical Disc Image (\(secModeStr) • ISO 9660)"
                geomSummary = "\(volSecs) logical sectors x \(source.isRaw2352 ? 2352 : 2048) B"
                lines.append("ISO 9660 PVD: Volume '\(vol)' (\(volSecs) sectors)")
            }
        }

        // 3. UDF AVDP at LBA 256
        if totalBytes >= 257 * SECTOR_SIZE {
            if let lba256 = try? source.readSector(lba: 256),
               BinaryPrimitives.getU16LE(buf: lba256, offset: 0) == 2,
               BinaryPrimitives.getU32LE(buf: lba256, offset: 12) == 256 {
                lines.append("UDF AVDP Tag 2 found at LBA 256 (VDS LBA \(BinaryPrimitives.getU32LE(buf: lba256, offset: 20)))")
                if !detected.contains("Optical") { detected = "UDF Optical Disc Image" }
            }
        }

        // 4. Sector 0 boot signature
        if sec0.count >= 512 && Int(sec0[510]) == 0x55 && Int(sec0[511]) == 0xAA {
            lines.append("Sector 0 Boot Signature: 0x55AA present")
            let bps = BinaryPrimitives.getU16LE(buf: sec0, offset: 11)
            let spc = Int(sec0[13])
            let fats = Int(sec0[16])
            let tot16 = BinaryPrimitives.getU16LE(buf: sec0, offset: 19)
            let tot32 = BinaryPrimitives.getU32LE(buf: sec0, offset: 32)
            let fatTotal = tot16 > 0 ? tot16 : tot32
            if bps == 512 && [1, 2, 4, 8, 16, 32, 64].contains(spc) && fats >= 1 && fats <= 2 && fatTotal > 0 {
                let oem = BinaryPrimitives.decodeAscii(sec0, offset: 3, length: 8).trimmingCharacters(in: .whitespacesAndNewlines)
                let fsHint = BinaryPrimitives.decodeAscii(sec0, offset: 54, length: 8).trimmingCharacters(in: .whitespacesAndNewlines)
                let label = BinaryPrimitives.decodeAscii(sec0, offset: 43, length: 11).trimmingCharacters(in: .whitespacesAndNewlines)
                let heads = BinaryPrimitives.getU16LE(buf: sec0, offset: 26)
                let spt = BinaryPrimitives.getU16LE(buf: sec0, offset: 24)
                if detected.hasPrefix("Raw Disc") {
                    detected = "FAT Floppy / Partition Image (\(fsHint.isBlank ? "FAT" : fsHint))"
                    geomSummary = "\(fatTotal) sectors • SPT=\(spt), Heads=\(heads)"
                }
                lines.append("FAT BPB: OEM='\(oem)', Type='\(fsHint)', Label='\(label)', Total=\(fatTotal) sectors (\(fatTotal * 512 / 1024) KB)")
            }

            var foundPart = false
            for p in 0..<4 {
                let off = 446 + p * 16
                let status = Int(sec0[off])
                let partType = Int(sec0[off + 4])
                let lbaStart = BinaryPrimitives.getU32LE(buf: sec0, offset: off + 8)
                let partSecs = BinaryPrimitives.getU32LE(buf: sec0, offset: off + 12)
                if partType != 0 && partSecs > 0 {
                    if !foundPart {
                        if detected.hasPrefix("Raw Disc") { detected = "MBR Partitioned Disk Image" }
                        foundPart = true
                    }
                    let bootFlag = status == 0x80 ? "Active" : "Inactive"
                    lines.append(String(format: "MBR Partition %ld: Type 0x%02lX (", p + 1, partType)
                        + "\(bootFlag)), Start LBA \(lbaStart), Size \(CapacityCalculator.formatBytes(bytes: partSecs * 512))")
                }
            }
        }

        if lines.isEmpty {
            lines.append("No MBR, FAT BPB, ISO 9660, UDF, or VHD headers matched in Sector 0 / LBA 16 / Footer.")
        }

        return DiscUtilsAnalysis(
            filename: filename,
            totalBytes: totalBytes,
            detectedContainer: detected,
            geometrySummary: geomSummary,
            partitionOrVolumeLines: lines,
            lba0HexDump: formatSectorHexDump(data: sec0, baseOffset: 0, maxBytes: min(sec0.count, 512)),
            isVhdFixed: isVhdFixed
        )
    }

    static func convertRawImgToFixedVhd(
        source: RandomAccessSectorSource,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws {
        let rawSize = source.totalRawBytes
        let paddedSize = ((rawSize + 511) / 512) * 512
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        var pos = 0
        while pos < rawSize {
            try Task.checkCancellation()
            let toRead = min(buf.count, rawSize - pos)
            let n = try source.readRawBytesAt(fileOffset: pos, dest: &buf, destOff: 0, length: toRead)
            if n <= 0 { break }
            try output.write(buf, offset: 0, length: n)
            pos += n
            onProgress?(pos, paddedSize)
        }
        let rem = paddedSize - rawSize
        if rem > 0 { try output.write([UInt8](repeating: 0, count: rem)) }
        try output.write(buildFixedVhdFooter(virtualSizeBytes: paddedSize))
        try output.flush()
    }

    static func convertFixedVhdToRawImg(
        source: RandomAccessSectorSource,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws {
        let total = source.totalRawBytes
        if total <= 512 { throw DiscForgeError.invalidArgument("File is too small to be a Fixed VHD image.") }
        var tail = [UInt8](repeating: 0, count: 512)
        _ = try source.readRawBytesAt(fileOffset: total - 512, dest: &tail, destOff: 0, length: 512)
        let hasFooter = BinaryPrimitives.decodeAscii(tail, offset: 0, length: 8) == "conectix"
        let payloadBytes = hasFooter ? total - 512 : total
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        var pos = 0
        while pos < payloadBytes {
            try Task.checkCancellation()
            let toRead = min(buf.count, payloadBytes - pos)
            let n = try source.readRawBytesAt(fileOffset: pos, dest: &buf, destOff: 0, length: toRead)
            if n <= 0 { break }
            try output.write(buf, offset: 0, length: n)
            pos += n
            onProgress?(pos, payloadBytes)
        }
        try output.flush()
    }

    static func buildFixedVhdFooter(virtualSizeBytes: Int) -> [UInt8] {
        var footer = [UInt8](repeating: 0, count: 512)
        footer.copyBytes(from: BinaryPrimitives.encodeAscii("conectix"), sourceOffset: 0, destOffset: 0, length: 8)
        putU32BE(&footer, 8, 0x0000_0002)
        putU32BE(&footer, 12, 0x0001_0000)
        putU64BE(&footer, 16, UInt64.max)
        putU32BE(&footer, 24, (nowMillis() / 1000 - 946_684_800).coerceAtLeast(0))
        BinaryPrimitives.putAsciiPadded(buf: &footer, offset: 28, length: 4, text: "dfrg", padByte: 0x20)
        putU32BE(&footer, 32, 0x0001_0000)
        BinaryPrimitives.putAsciiPadded(buf: &footer, offset: 36, length: 4, text: "Wi2k", padByte: 0x20)
        putU64BE(&footer, 40, UInt64(max(virtualSizeBytes, 0)))
        putU64BE(&footer, 48, UInt64(max(virtualSizeBytes, 0)))

        let totalSectors = (virtualSizeBytes / 512).coerceAtMost(65535 * 16 * 255)
        let spt: Int
        let heads: Int
        let cyls: Int
        if totalSectors <= 2880 {
            spt = 18
            heads = 2
            cyls = (totalSectors / 36).coerceAtLeast(1)
        } else {
            spt = totalSectors > 65535 * 16 * 63 ? 255 : 63
            heads = 16
            cyls = (totalSectors / (spt * heads)).coerceIn(1, 65535)
        }
        footer[56] = UInt8(truncatingIfNeeded: (cyls >> 8) & 0xFF)
        footer[57] = UInt8(truncatingIfNeeded: cyls & 0xFF)
        footer[58] = UInt8(truncatingIfNeeded: heads)
        footer[59] = UInt8(truncatingIfNeeded: spt)
        putU32BE(&footer, 60, 2)

        let uuidBytes = withUnsafeBytes(of: UUID().uuid) { Array($0) }
        for i in 0..<16 { footer[68 + i] = uuidBytes[i] }

        var sum = 0
        for i in 0..<512 { sum += Int(footer[i]) }
        putU32BE(&footer, 64, (~sum) & 0xFFFF_FFFF)
        return footer
    }

    static func calculateDiscAddresses(lba: Int, sectorSize: Int, heads: Int, spt: Int) -> String {
        let safeLba = lba.coerceAtLeast(0)
        let byteOffset = safeLba * sectorSize
        let msfTotal = safeLba + 150
        let m = msfTotal / (75 * 60)
        let s = (msfTotal / 75) % 60
        let f = msfTotal % 75
        let safeSpt = spt.coerceAtLeast(1)
        let safeHeads = heads.coerceAtLeast(1)
        let cyl = safeLba / (safeHeads * safeSpt)
        let rem = safeLba % (safeHeads * safeSpt)
        let head = rem / safeSpt
        let sector = (rem % safeSpt) + 1
        var out = ""
        out += "LBA: \(safeLba) (0x\(String(safeLba, radix: 16).uppercased()))\n"
        out += "Byte Offset (@ \(sectorSize) B): \(byteOffset) bytes (0x\(String(byteOffset, radix: 16).uppercased()))\n"
        out += String(format: "CD MSF (+150 pregap): %02ld:%02ld:%02ld\n", m, s, f)
        out += "CHS (\(safeHeads) H / \(safeSpt) SPT): Cylinder \(cyl), Head \(head), Sector \(sector)"
        return out
    }

    private static func getU16BE(_ buf: [UInt8], _ offset: Int) -> Int {
        return (Int(buf[offset]) << 8) | Int(buf[offset + 1])
    }

    private static func getU32BE(_ buf: [UInt8], _ offset: Int) -> Int {
        return (Int(buf[offset]) << 24) | (Int(buf[offset + 1]) << 16) | (Int(buf[offset + 2]) << 8) | Int(buf[offset + 3])
    }

    /// Returns the 64-bit big-endian value; the result is clamped into Int range (a virtual disk size never needs more).
    private static func getU64BE(_ buf: [UInt8], _ offset: Int) -> Int {
        var r: UInt64 = 0
        for i in 0..<8 { r = (r << 8) | UInt64(buf[offset + i]) }
        return r > UInt64(Int.max) ? Int.max : Int(r)
    }

    private static func putU32BE(_ buf: inout [UInt8], _ offset: Int, _ value: Int) {
        buf[offset] = UInt8(truncatingIfNeeded: (value >> 24) & 0xFF)
        buf[offset + 1] = UInt8(truncatingIfNeeded: (value >> 16) & 0xFF)
        buf[offset + 2] = UInt8(truncatingIfNeeded: (value >> 8) & 0xFF)
        buf[offset + 3] = UInt8(truncatingIfNeeded: value & 0xFF)
    }

    private static func putU64BE(_ buf: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for i in 0..<8 {
            buf[offset + i] = UInt8(truncatingIfNeeded: (value >> UInt64((7 - i) * 8)) & 0xFF)
        }
    }
}
