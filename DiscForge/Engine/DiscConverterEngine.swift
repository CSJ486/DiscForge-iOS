import Foundation

struct DetectedOpticalImageLayout: Equatable {
    var detectedFormatLabel: String
    var physicalSectorSize: Int
    var userDataOffset: Int
    var isMode2: Bool
    var sectorCount: Int
}

enum DiscConverterEngine {

    private static let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE

    static func detectInputLayout(
        source: RandomAccessSectorSource,
        filename: String
    ) throws -> DetectedOpticalImageLayout {
        let totalBytes = source.totalRawBytes
        let ext = filename.substringAfterLast(".", missingDelimiterValue: "").lowercased()
        if totalBytes < 2048 {
            return DetectedOpticalImageLayout(
                detectedFormatLabel: "Raw Small File (<2KB)",
                physicalSectorSize: 2048,
                userDataOffset: 0,
                isMode2: false,
                sectorCount: 0
            )
        }

        var probe = [UInt8](repeating: 0, count: 24)
        _ = try source.readRawBytesAt(fileOffset: 0, dest: &probe, destOff: 0, length: 24)
        var hasSyncHeader = probe[0] == 0x00 && probe[11] == 0x00
        if hasSyncHeader {
            for i in 1...10 where probe[i] != 0xFF {
                hasSyncHeader = false
                break
            }
        }

        if hasSyncHeader {
            let isMode2 = probe[15] == 0x02
            let userOff = isMode2 ? 24 : 16
            if totalBytes % 2448 == 0 && (totalBytes % 2352 != 0 || ext == "ccd" || ext == "img") {
                return DetectedOpticalImageLayout(
                    detectedFormatLabel: isMode2 ? "RAW 2448 Mode 2 + Subchannel" : "RAW 2448 Mode 1 + Subchannel",
                    physicalSectorSize: 2448,
                    userDataOffset: userOff,
                    isMode2: isMode2,
                    sectorCount: totalBytes / 2448
                )
            }
            if totalBytes % 2352 == 0 || ext == "bin" || ext == "mdf" {
                let label: String
                if ext == "mdf" {
                    label = isMode2 ? "MDF Mode 2 (2352 B/sector)" : "MDF Mode 1 (2352 B/sector)"
                } else {
                    label = isMode2 ? "BIN Mode 2/XA (2352 B/sector)" : "BIN Mode 1 (2352 B/sector)"
                }
                return DetectedOpticalImageLayout(
                    detectedFormatLabel: label,
                    physicalSectorSize: 2352,
                    userDataOffset: userOff,
                    isMode2: isMode2,
                    sectorCount: totalBytes / 2352
                )
            }
        }

        if ext == "bin" && totalBytes % 2352 == 0 {
            return DetectedOpticalImageLayout(
                detectedFormatLabel: "CD-DA Audio / Raw 2352 BIN",
                physicalSectorSize: 2352,
                userDataOffset: 0,
                isMode2: false,
                sectorCount: totalBytes / 2352
            )
        }

        let sectors = (totalBytes + SECTOR_SIZE - 1) / SECTOR_SIZE
        let label: String
        switch ext {
        case "img": label = "Raw 2048 Optical IMG"
        case "iso": label = "Standard ISO 9660 / UDF (.iso)"
        default: label = "Standard 2048 B/sector Image"
        }
        return DetectedOpticalImageLayout(
            detectedFormatLabel: label,
            physicalSectorSize: SECTOR_SIZE,
            userDataOffset: 0,
            isMode2: false,
            sectorCount: sectors
        )
    }

    static func convertImage(
        source: RandomAccessSectorSource,
        sourceFilename: String,
        targetFormat: DiscConvertFormat,
        primaryOut: OutputByteStream,
        sidecarOut: OutputByteStream?,
        primaryOutputFilename: String,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> DetectedOpticalImageLayout {
        let layout = try detectInputLayout(source: source, filename: sourceFilename)
        let totalSectors = layout.sectorCount.coerceAtLeast(1)
        var srcBuf = [UInt8](repeating: 0, count: layout.physicalSectorSize)
        var user2048 = [UInt8](repeating: 0, count: SECTOR_SIZE)

        var lba = 0
        while lba < totalSectors {
            try Task.checkCancellation()
            for i in 0..<srcBuf.count { srcBuf[i] = 0 }
            let filePos = lba * layout.physicalSectorSize
            let n = try source.readRawBytesAt(fileOffset: filePos, dest: &srcBuf, destOff: 0, length: layout.physicalSectorSize)
            if n <= 0 { break }

            switch targetFormat {
            case .iso, .imgRaw:
                let copyLen = min(SECTOR_SIZE, max(0, n - layout.userDataOffset))
                for i in 0..<user2048.count { user2048[i] = 0 }
                if copyLen > 0 {
                    user2048.copyBytes(from: srcBuf, sourceOffset: layout.userDataOffset, destOffset: 0, length: copyLen)
                }
                try primaryOut.write(user2048)
            case .binCue, .mdfMds:
                if layout.physicalSectorSize == 2352 && layout.userDataOffset > 0 && n == 2352 {
                    try primaryOut.write(srcBuf, offset: 0, length: 2352)
                } else {
                    let copyLen = min(SECTOR_SIZE, max(0, n - layout.userDataOffset))
                    for i in 0..<user2048.count { user2048[i] = 0 }
                    if copyLen > 0 {
                        user2048.copyBytes(from: srcBuf, sourceOffset: layout.userDataOffset, destOffset: 0, length: copyLen)
                    }
                    let raw2352 = wrapDataSector2352(data2048: user2048, lba: lba, isMode2: layout.isMode2)
                    try primaryOut.write(raw2352)
                }
            }

            if lba % 128 == 0 || lba == totalSectors - 1 {
                onProgress?(lba + 1, totalSectors)
            }
            lba += 1
        }
        try primaryOut.flush()

        if let sidecar = sidecarOut {
            switch targetFormat {
            case .binCue:
                let modeStr = layout.isMode2 ? "MODE2/2352" : "MODE1/2352"
                var cue = ""
                cue += "FILE \"\(primaryOutputFilename)\" BINARY\n"
                cue += "  TRACK 01 \(modeStr)\n"
                cue += "    INDEX 01 00:00:00\n"
                try sidecar.write(Array(cue.utf8))
                try sidecar.flush()
            case .mdfMds:
                let mdsBytes = buildAlcoholMdsDescriptor(totalSectors: totalSectors, isMode2: layout.isMode2)
                try sidecar.write(mdsBytes)
                try sidecar.flush()
            default:
                break
            }
        }

        return layout
    }

    private static func wrapDataSector2352(data2048: [UInt8], lba: Int, isMode2: Bool) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: 2352)
        raw[0] = 0x00
        for i in 1...10 { raw[i] = 0xFF }
        raw[11] = 0x00
        let totalFrames = lba + 150
        raw[12] = BinaryPrimitives.intToBcd(value: (totalFrames / (75 * 60)) % 100)
        raw[13] = BinaryPrimitives.intToBcd(value: (totalFrames / 75) % 60)
        raw[14] = BinaryPrimitives.intToBcd(value: totalFrames % 75)

        if isMode2 {
            raw[15] = 0x02
            raw[16] = 0x00; raw[17] = 0x00; raw[18] = 0x08; raw[19] = 0x00
            raw[20] = 0x00; raw[21] = 0x00; raw[22] = 0x08; raw[23] = 0x00
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 24, length: SECTOR_SIZE)
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2072, value: computeEdc(raw, 16, 2056))
        } else {
            raw[15] = 0x01
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 16, length: SECTOR_SIZE)
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2064, value: computeEdc(raw, 0, 2064))
        }
        return raw
    }

    private static func computeEdc(_ buf: [UInt8], _ offset: Int, _ length: Int) -> Int {
        var edc = 0
        for i in 0..<length {
            edc ^= Int(buf[offset + i])
            for _ in 0..<8 {
                edc = (edc & 1) != 0 ? (edc >> 1) ^ 0xD801_8001 : (edc >> 1)
            }
        }
        return edc & 0xFFFF_FFFF
    }

    /// Alcohol 120% v1.4 style Media Descriptor (.MDS) matching a 2352-byte track .MDF image.
    static func buildAlcoholMdsDescriptor(totalSectors: Int, isMode2: Bool) -> [UInt8] {
        let headerSize = 88
        let sessionSize = 24
        let trackSize = 80
        let extraSize = 8
        let footerSize = 16

        let sessionOffset = headerSize
        let trackOffset = sessionOffset + sessionSize
        let extraOffset = trackOffset + trackSize
        let footerOffset = extraOffset + extraSize
        let totalLen = footerOffset + footerSize

        var mds = [UInt8](repeating: 0, count: totalLen)
        mds.copyBytes(from: BinaryPrimitives.encodeAscii("MEDIA DESCRIPTOR"), sourceOffset: 0, destOffset: 0, length: 16)
        mds[16] = 0x01
        mds[17] = 0x04
        BinaryPrimitives.putU16LE(buf: &mds, offset: 18, value: 0x0000)
        BinaryPrimitives.putU16LE(buf: &mds, offset: 20, value: 1)
        BinaryPrimitives.putU32LE(buf: &mds, offset: 80, value: sessionOffset)

        let leadOutStart = totalSectors
        BinaryPrimitives.putU32LE(buf: &mds, offset: sessionOffset + 0, value: (-150) & 0xFFFF_FFFF)
        BinaryPrimitives.putU32LE(buf: &mds, offset: sessionOffset + 4, value: leadOutStart & 0xFFFF_FFFF)
        BinaryPrimitives.putU16LE(buf: &mds, offset: sessionOffset + 8, value: 1)
        mds[sessionOffset + 10] = 1
        mds[sessionOffset + 11] = 0
        BinaryPrimitives.putU16LE(buf: &mds, offset: sessionOffset + 12, value: 1)
        BinaryPrimitives.putU16LE(buf: &mds, offset: sessionOffset + 14, value: 1)
        BinaryPrimitives.putU32LE(buf: &mds, offset: sessionOffset + 16, value: trackOffset)

        mds[trackOffset + 0] = isMode2 ? 0xEC : 0xA9
        mds[trackOffset + 1] = 0x00
        mds[trackOffset + 2] = 0x14
        mds[trackOffset + 4] = 0x01
        mds[trackOffset + 9] = 0x00
        mds[trackOffset + 10] = 0x02
        mds[trackOffset + 11] = 0x00
        BinaryPrimitives.putU32LE(buf: &mds, offset: trackOffset + 12, value: extraOffset)
        BinaryPrimitives.putU16LE(buf: &mds, offset: trackOffset + 16, value: 2352)
        BinaryPrimitives.putU32LE(buf: &mds, offset: trackOffset + 28, value: 0)
        BinaryPrimitives.putU32LE(buf: &mds, offset: trackOffset + 32, value: 0)
        BinaryPrimitives.putU32LE(buf: &mds, offset: trackOffset + 36, value: 1)
        BinaryPrimitives.putU32LE(buf: &mds, offset: trackOffset + 40, value: footerOffset)

        BinaryPrimitives.putU32LE(buf: &mds, offset: extraOffset + 0, value: 150)
        BinaryPrimitives.putU32LE(buf: &mds, offset: extraOffset + 4, value: totalSectors & 0xFFFF_FFFF)

        BinaryPrimitives.putU32LE(buf: &mds, offset: footerOffset + 0, value: 0)
        BinaryPrimitives.putU32LE(buf: &mds, offset: footerOffset + 4, value: 0)
        return mds
    }
}
