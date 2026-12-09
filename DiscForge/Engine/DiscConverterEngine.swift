import Foundation
import CryptoKit

struct DetectedOpticalImageLayout: Equatable {
    var detectedFormatLabel: String
    var physicalSectorSize: Int
    var userDataOffset: Int
    var isMode2: Bool
    var sectorCount: Int
    var isChd: Bool = false
    var isDescriptorOnly: Bool = false
    var chdInfo: ChdImageHeaderInfo? = nil
    var tracks: [DiscTrackDescriptor] = []
    var subchannelBytes: Int = 0
}

struct DiscConversionOutcome {
    var detectedLayout: DetectedOpticalImageLayout
    var report: DiscConversionReport
}

/// Counts bytes and optionally computes SHA-1 / CRC-32 of everything written through it.
private final class DigestCountingOutputStream: OutputByteStream {
    private let inner: OutputByteStream
    private let computeHashes: Bool
    private var sha1 = Insecure.SHA1()
    private var crc = Crc32()
    private(set) var bytesWritten = 0

    init(inner: OutputByteStream, computeHashes: Bool) {
        self.inner = inner
        self.computeHashes = computeHashes
    }

    func write(_ bytes: [UInt8]) throws {
        try write(bytes, offset: 0, length: bytes.count)
    }

    func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
        if length <= 0 { return }
        try inner.write(bytes, offset: offset, length: length)
        bytesWritten += length
        if computeHashes {
            bytes.withUnsafeBufferPointer { bp in
                if let base = bp.baseAddress {
                    sha1.update(bufferPointer: UnsafeRawBufferPointer(start: base + offset, count: length))
                }
            }
            crc.update(bytes, offset: offset, length: length)
        }
    }

    func flush() throws { try inner.flush() }
    func close() throws { try inner.close() }

    func sha1HexOrNull() -> String? {
        if !computeHashes { return nil }
        let digest = sha1.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func crc32HexOrNull() -> String? {
        if !computeHashes { return nil }
        return String(format: "%08X", crc.value)
    }
}

enum DiscConverterEngine {

    private static let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE

    static func detectInputLayout(
        source: RandomAccessSectorSource,
        filename: String,
        attachedSheet: ParsedCueOrCcdSheet? = nil
    ) throws -> DetectedOpticalImageLayout {
        let totalBytes = source.totalRawBytes
        let ext = filename.substringAfterLast(".", missingDelimiterValue: "").lowercased()

        if ["ccd", "cue", "mds"].contains(ext) && totalBytes >= 1 && totalBytes <= 1024 * 1024 {
            let label: String
            switch ext {
            case "ccd": label = "CloneCD Descriptor (.ccd)"
            case "cue": label = "CUE Sheet Descriptor (.cue)"
            default: label = "Media Descriptor (.mds)"
            }
            return DetectedOpticalImageLayout(
                detectedFormatLabel: label,
                physicalSectorSize: 2352,
                userDataOffset: 16,
                isMode2: false,
                sectorCount: 0,
                isDescriptorOnly: true,
                tracks: attachedSheet?.tracks ?? []
            )
        }

        if totalBytes >= 108 {
            var magicProbe = [UInt8](repeating: 0, count: 16)
            _ = try source.readRawBytesAt(fileOffset: 0, dest: &magicProbe, destOff: 0, length: 16)
            if ChdCodecEngine.isChdHeader(magicProbe), let chdInfo = ChdCodecEngine.inspectChd(source) {
                let isRaw = chdInfo.unitBytes >= 2352
                let firstTrackMode2 = chdInfo.tracks.contains(where: { $0.isMode2 })
                var probedOffset = isRaw ? (firstTrackMode2 ? 24 : 16) : 0
                var probedMode2 = firstTrackMode2
                if chdInfo.isReadableCodec && isRaw && chdInfo.totalFrames > 0 {
                    if let chdSrc = try? ChdCodecEngine.openChdAsSectorSource(source) {
                        defer { chdSrc.close() }
                        var frameProbe = [UInt8](repeating: 0, count: 24)
                        if (try? chdSrc.readRawBytesAt(fileOffset: 0, dest: &frameProbe, destOff: 0, length: 24)) != nil {
                            var hasSync = frameProbe[0] == 0x00 && frameProbe[11] == 0x00
                            if hasSync {
                                for i in 1...10 where frameProbe[i] != 0xFF {
                                    hasSync = false
                                    break
                                }
                            }
                            if hasSync {
                                probedMode2 = frameProbe[15] == 0x02
                                probedOffset = probedMode2 ? 24 : 16
                            } else if chdInfo.tracks.first?.isAudio == true {
                                probedOffset = 0
                            }
                        }
                    }
                }
                return DetectedOpticalImageLayout(
                    detectedFormatLabel: "MAME CHD v\(chdInfo.version) (\(chdInfo.compressionLabel))",
                    physicalSectorSize: isRaw ? 2352 : SECTOR_SIZE,
                    userDataOffset: probedOffset,
                    isMode2: probedMode2,
                    sectorCount: chdInfo.totalFrames,
                    isChd: true,
                    chdInfo: chdInfo,
                    tracks: chdInfo.tracks,
                    subchannelBytes: chdInfo.unitBytes == 2448 ? 96 : 0
                )
            }
        }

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

        let sheetTracks = attachedSheet?.tracks ?? []
        let sheetMode2 = sheetTracks.first?.isMode2 ?? false

        if hasSyncHeader {
            let isMode2 = probe[15] == 0x02 || sheetMode2
            let userOff = probe[15] == 0x02 ? 24 : 16
            if totalBytes % 2448 == 0 && (totalBytes % 2352 != 0 || ext == "ccd" || ext == "img") {
                return DetectedOpticalImageLayout(
                    detectedFormatLabel: isMode2 ? "CloneCD RAW 2448 Mode 2 + Subchannel" : "CloneCD RAW 2448 Mode 1 + Subchannel",
                    physicalSectorSize: 2448,
                    userDataOffset: userOff,
                    isMode2: isMode2,
                    sectorCount: totalBytes / 2448,
                    tracks: sheetTracks,
                    subchannelBytes: 96
                )
            }
            if totalBytes % 2352 == 0 || ["bin", "mdf", "img"].contains(ext) {
                let label: String
                switch ext {
                case "mdf": label = isMode2 ? "MDF Mode 2 (2352 B/sector)" : "MDF Mode 1 (2352 B/sector)"
                case "img": label = isMode2 ? "CloneCD .IMG Mode 2 (2352 B/sector)" : "CloneCD .IMG Mode 1 (2352 B/sector)"
                default: label = isMode2 ? "BIN Mode 2/XA (2352 B/sector)" : "BIN Mode 1 (2352 B/sector)"
                }
                return DetectedOpticalImageLayout(
                    detectedFormatLabel: label,
                    physicalSectorSize: 2352,
                    userDataOffset: userOff,
                    isMode2: isMode2,
                    sectorCount: totalBytes / 2352,
                    tracks: sheetTracks
                )
            }
        }

        if (ext == "bin" || ext == "img") && totalBytes % 2352 == 0 && (attachedSheet != nil || ext == "bin") {
            let tracks: [DiscTrackDescriptor]
            if sheetTracks.isEmpty {
                tracks = [
                    DiscTrackDescriptor(
                        trackNumber: 1,
                        modeLabel: "AUDIO",
                        sectorSize: 2352,
                        startLba: 0,
                        frameCount: totalBytes / 2352,
                        isAudio: true
                    )
                ]
            } else {
                tracks = sheetTracks
            }
            return DetectedOpticalImageLayout(
                detectedFormatLabel: ext == "img" ? "CloneCD Raw 2352 .IMG (Audio/Data)" : "CD-DA Audio / Raw 2352 BIN",
                physicalSectorSize: 2352,
                userDataOffset: 0,
                isMode2: sheetMode2,
                sectorCount: totalBytes / 2352,
                tracks: tracks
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
            isMode2: sheetMode2,
            sectorCount: sectors,
            tracks: sheetTracks
        )
    }

    /// Backwards-compatible wrapper returning only the detected layout.
    static func convertImage(
        source: RandomAccessSectorSource,
        sourceFilename: String,
        targetFormat: DiscConvertFormat,
        primaryOut: OutputByteStream,
        sidecarOut: OutputByteStream?,
        primaryOutputFilename: String,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> DetectedOpticalImageLayout {
        let outcome = try await convertImageWithReport(
            source: source,
            sourceFilename: sourceFilename,
            targetFormat: targetFormat,
            primaryOut: primaryOut,
            sidecarOut: sidecarOut,
            primaryOutputFilename: primaryOutputFilename,
            onProgress: onProgress
        )
        return outcome.detectedLayout
    }

    static func convertImageWithReport(
        source: RandomAccessSectorSource,
        sourceFilename: String,
        targetFormat: DiscConvertFormat,
        primaryOut: OutputByteStream,
        sidecarOut: OutputByteStream?,
        primaryOutputFilename: String,
        sidecarOutputFilename: String? = nil,
        attachedSheet: ParsedCueOrCcdSheet? = nil,
        options: DiscConversionOptions = DiscConversionOptions(),
        cacheDir: URL? = nil,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> DiscConversionOutcome {
        let startTime = Date()
        func elapsedMs() -> Int { return max(1, Int(Date().timeIntervalSince(startTime) * 1000)) }

        let layout = try detectInputLayout(source: source, filename: sourceFilename, attachedSheet: attachedSheet)
        if layout.isDescriptorOnly {
            throw DiscForgeError.invalidState("'\(sourceFilename)' is a descriptor sheet. Select its paired .img / .bin optical data file first.")
        }

        let effectiveSource: RandomAccessSectorSource
        var chdSource: ChdCodecEngine.ChdSectorSource? = nil
        if layout.isChd {
            let opened = try ChdCodecEngine.openChdAsSectorSource(source)
            chdSource = opened
            effectiveSource = opened
        } else {
            effectiveSource = source
        }
        defer { chdSource?.close() }

        let effectiveSectorSize = chdSource?.exportedSectorSize ?? layout.physicalSectorSize
        let effectiveIsMode2: Bool
        switch options.sectorOverride {
        case .auto: effectiveIsMode2 = layout.isMode2
        case .mode1: effectiveIsMode2 = false
        case .mode2Xa: effectiveIsMode2 = true
        }
        let totalSectors = layout.sectorCount.coerceAtLeast(1)
        var resolvedTracks = layout.tracks
        if resolvedTracks.isEmpty {
            resolvedTracks = [
                DiscTrackDescriptor(
                    trackNumber: 1,
                    modeLabel: effectiveIsMode2 ? "MODE2_RAW" : "MODE1_RAW",
                    sectorSize: 2352,
                    startLba: 0,
                    frameCount: totalSectors,
                    isAudio: false,
                    isMode2: effectiveIsMode2
                )
            ]
        }

        if targetFormat == .chd {
            let chdResult = try await ChdCodecEngine.writeChd(
                source: effectiveSource,
                inputLogicalSectorSize: effectiveSectorSize,
                inputUserDataOffset: layout.userDataOffset,
                inputIsMode2: effectiveIsMode2,
                totalSectors: totalSectors,
                tracks: resolvedTracks,
                options: options,
                primaryOut: primaryOut,
                cacheDir: cacheDir,
                onProgress: onProgress
            )
            var savedPct: Double? = nil
            if source.totalRawBytes > 0 {
                savedPct = (1.0 - (Double(chdResult.chdFileBytes) / Double(source.totalRawBytes))) * 100.0
            }
            return DiscConversionOutcome(
                detectedLayout: layout,
                report: DiscConversionReport(
                    sourceFilename: sourceFilename,
                    targetFormat: targetFormat,
                    primaryOutputFilename: primaryOutputFilename,
                    sidecarOutputFilename: nil,
                    inputBytes: source.totalRawBytes,
                    outputBytes: chdResult.chdFileBytes,
                    sidecarBytes: 0,
                    sectorCount: totalSectors,
                    outputSectorSize: chdResult.headerInfo.unitBytes,
                    sha1Hex: options.verifyChecksums ? chdResult.sha1Hex : nil,
                    crc32Hex: options.verifyChecksums ? chdResult.crc32Hex : nil,
                    elapsedMs: elapsedMs(),
                    compressionSavedPercent: savedPct
                )
            )
        }

        let countingOut = DigestCountingOutputStream(inner: primaryOut, computeHashes: options.verifyChecksums)
        var srcBuf = [UInt8](repeating: 0, count: effectiveSectorSize)
        var user2048 = [UInt8](repeating: 0, count: SECTOR_SIZE)
        var frame2352Buf = [UInt8](repeating: 0, count: 2352)
        var subcodeBuf = [UInt8](repeating: 0, count: 96)
        let autoOverrideMatchesLayout: ConverterSectorOverride = layout.isMode2 ? .mode2Xa : .mode1
        let forceRebuild = options.sectorOverride != .auto && options.sectorOverride != autoOverrideMatchesLayout
        var lastProgressEmit = Date.timeIntervalSinceReferenceDate - 1

        var lba = 0
        while lba < totalSectors {
            if (lba & 0x1FF) == 0 {
                try Task.checkCancellation()
            }
            for i in 0..<srcBuf.count { srcBuf[i] = 0 }
            let filePos = lba * effectiveSectorSize
            let n = try effectiveSource.readRawBytesAt(fileOffset: filePos, dest: &srcBuf, destOff: 0, length: effectiveSectorSize)
            if n <= 0 { break }

            switch targetFormat {
            case .iso, .imgRaw:
                let copyLen = min(SECTOR_SIZE, max(0, n - layout.userDataOffset))
                for i in 0..<user2048.count { user2048[i] = 0 }
                if copyLen > 0 {
                    user2048.copyBytes(from: srcBuf, sourceOffset: layout.userDataOffset, destOffset: 0, length: copyLen)
                }
                try countingOut.write(user2048, offset: 0, length: SECTOR_SIZE)
            case .binCue, .mdfMds, .ccdImg:
                let trackForLba = findTrackForLba(resolvedTracks, lba)
                if !forceRebuild && effectiveSectorSize >= 2352 && (layout.userDataOffset > 0 || trackForLba?.isAudio == true) && n >= 2352 {
                    try countingOut.write(srcBuf, offset: 0, length: 2352)
                } else {
                    let copyLen = min(SECTOR_SIZE, max(0, n - layout.userDataOffset))
                    for i in 0..<user2048.count { user2048[i] = 0 }
                    if copyLen > 0 {
                        user2048.copyBytes(from: srcBuf, sourceOffset: layout.userDataOffset, destOffset: 0, length: copyLen)
                    }
                    wrapDataSector2352Into(data2048: user2048, lba: lba, isMode2: effectiveIsMode2, raw: &frame2352Buf)
                    try countingOut.write(frame2352Buf, offset: 0, length: 2352)
                }

                if targetFormat == .ccdImg && options.ccdInclude2448Subchannel {
                    if effectiveSectorSize == 2448 && n >= 2448 {
                        try countingOut.write(srcBuf, offset: 2352, length: 96)
                    } else {
                        for i in 0..<subcodeBuf.count { subcodeBuf[i] = 0 }
                        try countingOut.write(subcodeBuf, offset: 0, length: 96)
                    }
                }
            case .chd:
                break
            }

            if (lba & 0x7F) == 0 || lba == totalSectors - 1 {
                let now = Date.timeIntervalSinceReferenceDate
                if lba == totalSectors - 1 || now - lastProgressEmit >= 0.12 {
                    lastProgressEmit = now
                    onProgress?(lba + 1, totalSectors)
                }
            }
            lba += 1
        }
        try countingOut.flush()

        var sidecarBytesLen = 0
        var sidecarPreviewText: String? = nil
        var sidecarText: String? = nil
        switch targetFormat {
        case .binCue:
            sidecarText = CcdCueSheetParser.buildCueSheet(
                primaryFilename: primaryOutputFilename,
                tracks: resolvedTracks,
                defaultIsMode2: effectiveIsMode2
            )
        case .ccdImg:
            sidecarText = CcdCueSheetParser.buildCcdDescriptor(
                tracks: resolvedTracks,
                totalSectors: totalSectors,
                defaultIsMode2: effectiveIsMode2
            )
        default:
            sidecarText = nil
        }

        if let text = sidecarText {
            sidecarPreviewText = text
            let bytes = Array(text.utf8)
            sidecarBytesLen = bytes.count
            if let sidecar = sidecarOut {
                try sidecar.write(bytes)
                try sidecar.flush()
            }
        } else if targetFormat == .mdfMds {
            let mdsBytes = buildAlcoholMdsDescriptor(totalSectors: totalSectors, isMode2: effectiveIsMode2)
            sidecarBytesLen = mdsBytes.count
            if let sidecar = sidecarOut {
                try sidecar.write(mdsBytes)
                try sidecar.flush()
            }
            sidecarPreviewText = "Alcohol 120% v1.4 MDS binary descriptor (\(mdsBytes.count) bytes, \(effectiveIsMode2 ? "Mode 2" : "Mode 1"), \(totalSectors) sectors)"
        }

        let outSectorBytes: Int
        switch targetFormat {
        case .binCue, .mdfMds: outSectorBytes = 2352
        case .ccdImg: outSectorBytes = options.ccdInclude2448Subchannel ? 2448 : 2352
        case .iso, .imgRaw: outSectorBytes = 2048
        case .chd: outSectorBytes = 2448
        }
        return DiscConversionOutcome(
            detectedLayout: layout,
            report: DiscConversionReport(
                sourceFilename: sourceFilename,
                targetFormat: targetFormat,
                primaryOutputFilename: primaryOutputFilename,
                sidecarOutputFilename: sidecarOutputFilename,
                inputBytes: source.totalRawBytes,
                outputBytes: countingOut.bytesWritten,
                sidecarBytes: sidecarBytesLen,
                sectorCount: totalSectors,
                outputSectorSize: outSectorBytes,
                sha1Hex: countingOut.sha1HexOrNull(),
                crc32Hex: countingOut.crc32HexOrNull(),
                elapsedMs: elapsedMs(),
                generatedSidecarPreview: sidecarPreviewText
            )
        )
    }

    private static func findTrackForLba(_ tracks: [DiscTrackDescriptor], _ lba: Int) -> DiscTrackDescriptor? {
        var matched: DiscTrackDescriptor? = tracks.first
        for t in tracks {
            if lba >= t.startLba { matched = t } else { break }
        }
        return matched
    }

    private static func wrapDataSector2352Into(data2048: [UInt8], lba: Int, isMode2: Bool, raw: inout [UInt8]) {
        for i in 0..<2352 { raw[i] = 0 }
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
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2072, value: BinaryPrimitives.computeEdc(buf: raw, offset: 16, length: 2056))
        } else {
            raw[15] = 0x01
            raw.copyBytes(from: data2048, sourceOffset: 0, destOffset: 16, length: SECTOR_SIZE)
            BinaryPrimitives.putU32LE(buf: &raw, offset: 2064, value: BinaryPrimitives.computeEdc(buf: raw, offset: 0, length: 2064))
        }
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
