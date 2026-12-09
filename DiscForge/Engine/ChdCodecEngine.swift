import Foundation
import CryptoKit
import Compression

/// Port of `ChdCodecEngine.kt`: MAME CHD v3/v4 (zlib) + v5 (uncompressed) reader and v4 zlib / v5 uncompressed writer.
struct ChdWriteResult: Equatable {
    var headerInfo: ChdImageHeaderInfo
    var totalFrames: Int
    var chdFileBytes: Int
    var uncompressedBytes: Int
    var sha1Hex: String
    var crc32Hex: String
}

/// Kotlin `ChdCodecEngine.ChdSectorSource` (nested there); also reachable as a top-level name.
typealias ChdSectorSource = ChdCodecEngine.ChdSectorSource

enum ChdCodecEngine {

    private static let CHD_MAGIC: [UInt8] = Array("MComprHD".utf8)
    private static let SECTOR_SIZE = BinaryPrimitives.SECTOR_SIZE
    private static let V3_HEADER_SIZE = 120
    private static let V4_HEADER_SIZE = 108
    private static let V5_HEADER_SIZE = 124

    private static let COMPRESSION_NONE = 0
    private static let COMPRESSION_ZLIB_ID = 1
    private static let COMPRESSION_ZLIB_PLUS = 2

    private static let V34_MAP_ENTRY_INVALID = 0
    private static let V34_MAP_ENTRY_COMPRESSED = 1
    private static let V34_MAP_ENTRY_UNCOMPRESSED = 2
    private static let V34_MAP_ENTRY_MINI = 3
    private static let V34_MAP_ENTRY_SELF_HUNK = 4

    private static let META_FLAG_CHECKSUM = 0x01
    private static let FRAMES_PER_CD_HUNK = 8
    private static let MAX_HUNK_BYTES = 64 * 1024 * 1024

    // MARK: - Public API

    static func isChdHeader(_ bytes: [UInt8]) -> Bool {
        if bytes.count < 8 { return false }
        for i in 0..<8 {
            if bytes[i] != CHD_MAGIC[i] { return false }
        }
        return true
    }

    /// Returns nil when the source is not a CHD or cannot be read.
    static func inspectChd(_ source: RandomAccessSectorSource) -> ChdImageHeaderInfo? {
        return try? inspectChdThrowing(source)
    }

    static func openChdAsSectorSource(_ source: RandomAccessSectorSource) throws -> ChdSectorSource {
        guard let info = inspectChd(source) else {
            throw DiscForgeError.io("Not a valid MAME CHD v3/v4/v5 image")
        }
        if !info.isReadableCodec {
            throw DiscForgeError.io(info.unsupportedCodecReason ?? "Unsupported CHD codec: \(info.compressionLabel)")
        }
        return ChdSectorSource(rawSource: source, info: info)
    }

    // MARK: - Inspect

    private static func inspectChdThrowing(_ source: RandomAccessSectorSource) throws -> ChdImageHeaderInfo? {
        if source.totalRawBytes < 108 { return nil }
        var hdr = [UInt8](repeating: 0, count: 128)
        let read = try source.readRawBytesAt(fileOffset: 0, dest: &hdr, destOff: 0, length: hdr.count)
        if read < 108 || !isChdHeader(hdr) { return nil }

        let headerLen = getI32BE(hdr, 8)
        let version = getI32BE(hdr, 12)

        if version == 5 && headerLen >= V5_HEADER_SIZE && read >= V5_HEADER_SIZE {
            let rawCodecs = [getU32BE(hdr, 16), getU32BE(hdr, 20), getU32BE(hdr, 24), getU32BE(hdr, 28)]
            let codecs = rawCodecs.filter { $0 != 0 }.map { fourCcToString($0) }
            let codecLabel = codecs.isEmpty ? "Uncompressed (NONE)" : codecs.joined(separator: ", ")
            let logicalBytes = getU64BE(hdr, 32)
            let metaOffset = getU64BE(hdr, 48)
            let hunkBytes = getI32BE(hdr, 56).coerceAtLeast(1)
            let unitBytes = getI32BE(hdr, 60).coerceAtLeast(1)
            let rawSha1 = toHex(hdr, 64, 20)
            let sha1 = toHex(hdr, 84, 20)
            let totalHunks = Int(truncatingIfNeeded: (logicalBytes &+ hunkBytes &- 1) / hunkBytes)
            let (tracks, tags) = try readMetadataChain(source, metaOffset)
            let trackFrames = tracks.reduce(0) { $0 &+ $1.frameCount }
            let frames = trackFrames > 0 ? trackFrames : (logicalBytes / unitBytes)
            let isReadable = codecs.isEmpty
            return ChdImageHeaderInfo(
                version: 5,
                compressionLabel: codecLabel,
                isReadableCodec: isReadable,
                logicalBytes: logicalBytes,
                hunkBytes: hunkBytes,
                unitBytes: unitBytes,
                totalHunks: totalHunks,
                totalFrames: frames,
                rawSha1Hex: rawSha1,
                sha1Hex: sha1,
                tracks: tracks,
                metadataTags: tags,
                unsupportedCodecReason: isReadable ? nil : "CHD v5 compressed codec (\(codecLabel)) uses variable bitstream Huffman map; uncompressed CHD v5 and CHD v3/v4 Zlib are supported for decoding."
            )
        } else if (version == 3 || version == 4) && headerLen >= V4_HEADER_SIZE {
            let compression = getI32BE(hdr, 20)
            let totalHunks = getI32BE(hdr, 24)
            let logicalBytes = getU64BE(hdr, 28)
            let metaOffset = getU64BE(hdr, 36)
            let hunkBytes = version == 3 ? getI32BE(hdr, 76) : getI32BE(hdr, 44)
            let safeHunkBytes = hunkBytes.coerceAtLeast(1)
            let rawSha1 = version >= 4 ? toHex(hdr, 88, 20) : toHex(hdr, 80, 20)
            let sha1 = version >= 4 ? toHex(hdr, 48, 20) : toHex(hdr, 80, 20)
            let (tracks, tags) = try readMetadataChain(source, metaOffset)
            let inferredUnit = inferUnitBytes(safeHunkBytes, tracks, tags)
            let trackFrames = tracks.reduce(0) { $0 &+ $1.frameCount }
            let frames = trackFrames > 0 ? trackFrames : (logicalBytes / inferredUnit)
            let compLabel: String
            switch compression {
            case COMPRESSION_NONE: compLabel = "Uncompressed (NONE)"
            case COMPRESSION_ZLIB_ID: compLabel = "Zlib (Deflate)"
            case COMPRESSION_ZLIB_PLUS: compLabel = "Zlib+ (Deflate)"
            default: compLabel = "Codec #\(compression)"
            }
            let isReadable = compression == COMPRESSION_NONE
                || compression == COMPRESSION_ZLIB_ID
                || compression == COMPRESSION_ZLIB_PLUS
            return ChdImageHeaderInfo(
                version: version,
                compressionLabel: compLabel,
                isReadableCodec: isReadable,
                logicalBytes: logicalBytes,
                hunkBytes: safeHunkBytes,
                unitBytes: inferredUnit,
                totalHunks: totalHunks,
                totalFrames: frames,
                rawSha1Hex: rawSha1,
                sha1Hex: sha1,
                tracks: tracks,
                metadataTags: tags,
                unsupportedCodecReason: isReadable ? nil : "CHD v\(version) codec \(compLabel) is not supported by built-in zlib decoder."
            )
        }
        return nil
    }

    // MARK: - Write

    /// Writes a CHD (v4 zlib or v5 uncompressed). Note: Apple's Compression framework does not expose
    /// a zlib level, so `options.chdZlibLevel` only affects the label of the result.
    static func writeChd(
        source: RandomAccessSectorSource,
        inputLogicalSectorSize: Int,
        inputUserDataOffset: Int,
        inputIsMode2: Bool,
        totalSectors: Int,
        tracks: [DiscTrackDescriptor],
        options: DiscConversionOptions,
        primaryOut: OutputByteStream,
        cacheDir: URL?,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> ChdWriteResult {
        let safeSectors = totalSectors.coerceAtLeast(1)
        let effectiveMode2: Bool
        switch options.sectorOverride {
        case .auto: effectiveMode2 = inputIsMode2
        case .mode1: effectiveMode2 = false
        case .mode2Xa: effectiveMode2 = true
        }
        let effectiveTracks: [DiscTrackDescriptor]
        if tracks.isEmpty {
            effectiveTracks = [
                DiscTrackDescriptor(
                    trackNumber: 1,
                    modeLabel: effectiveMode2 ? "MODE2_RAW" : "MODE1_RAW",
                    sectorSize: 2352,
                    startLba: 0,
                    frameCount: safeSectors,
                    isAudio: false,
                    isMode2: effectiveMode2
                )
            ]
        } else {
            effectiveTracks = tracks
        }

        // Standard MAME CD CHDs use 2448-byte units (2352 raw sector + 96 subcode bytes), 8 frames/hunk
        let unitBytes = 2448
        let hunkBytes = FRAMES_PER_CD_HUNK * unitBytes // 19584 B
        let logicalBytes = safeSectors * unitBytes
        let totalHunks = (logicalBytes + hunkBytes - 1) / hunkBytes
        let useV5Uncompressed = options.chdOutputMode == .v5Uncompressed

        let metaRecords = buildChdCdMetadataEntries(effectiveTracks, safeSectors)

        let fm = FileManager.default
        var tempDir = fm.temporaryDirectory
        if let dir = cacheDir, fm.fileExists(atPath: dir.path) {
            tempDir = dir
        }
        let tempURL = tempDir.appendingPathComponent("discforge_chd_\(UUID().uuidString).tmp")
        if !fm.createFile(atPath: tempURL.path, contents: nil) {
            throw DiscForgeError.io("Unable to create temporary CHD file")
        }
        defer { try? fm.removeItem(at: tempURL) }

        var rawShaDigest = Insecure.SHA1()
        var combinedShaDigest = Insecure.SHA1()
        var hunkBuf = [UInt8](repeating: 0, count: hunkBytes)
        var srcSectorBuf = [UInt8](repeating: 0, count: max(inputLogicalSectorSize, 2448))
        var frame2352Buf = [UInt8](repeating: 0, count: 2352)
        var user2048Buf = [UInt8](repeating: 0, count: SECTOR_SIZE)
        var deflateOutBuf = [UInt8](repeating: 0, count: hunkBytes + 4096)

        let mapSize = useV5Uncompressed ? totalHunks * 4 : totalHunks * 16
        let headerSize = useV5Uncompressed ? V5_HEADER_SIZE : V4_HEADER_SIZE
        let metaOffsetStart = headerSize + mapSize

        let rawSha1Bytes: [UInt8]
        let combinedSha1Bytes: [UInt8]

        let fh = try FileHandle(forUpdating: tempURL)
        var fhClosed = false
        defer { if !fhClosed { try? fh.close() } }

        // Write placeholder header & map
        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: Data(count: headerSize + mapSize))

        // Write metadata records right after map
        var nextMetaPos = metaOffsetStart
        for (idx, record) in metaRecords.enumerated() {
            let payloadBytes = record.payload
            var entryHeader = [UInt8](repeating: 0, count: 16)
            let tagBytes = BinaryPrimitives.encodeAscii(record.tag)
            entryHeader.copyBytes(from: tagBytes, sourceOffset: 0, destOffset: 0, length: min(4, tagBytes.count))
            entryHeader[4] = UInt8(truncatingIfNeeded: META_FLAG_CHECKSUM)
            entryHeader[5] = UInt8(truncatingIfNeeded: payloadBytes.count >> 16)
            entryHeader[6] = UInt8(truncatingIfNeeded: payloadBytes.count >> 8)
            entryHeader[7] = UInt8(truncatingIfNeeded: payloadBytes.count)
            let nextPtr = idx + 1 < metaRecords.count ? nextMetaPos + 16 + payloadBytes.count : 0
            putU64BE(&entryHeader, 8, nextPtr)
            try fh.seek(toOffset: UInt64(nextMetaPos))
            try fh.write(contentsOf: Data(entryHeader))
            try fh.write(contentsOf: Data(payloadBytes))
            nextMetaPos += 16 + payloadBytes.count
        }

        let dataStartPos = nextMetaPos
        try fh.seek(toOffset: UInt64(dataStartPos))
        var filePos = dataStartPos

        var v4MapBytes = [UInt8](repeating: 0, count: useV5Uncompressed ? 0 : totalHunks * 16)
        var v5MapBytes = [UInt8](repeating: 0, count: useV5Uncompressed ? totalHunks * 4 : 0)
        var lastProgressEmitMs = 0

        var lbaCursor = 0
        for hunkIdx in 0..<totalHunks {
            if (hunkIdx & 0x3F) == 0 {
                try Task.checkCancellation()
                await Task.yield()
            }
            zeroFill(&hunkBuf)
            var validBytesInHunk = 0
            for f in 0..<FRAMES_PER_CD_HUNK {
                if lbaCursor >= safeSectors { break }
                let track = findTrackForLba(effectiveTracks, lbaCursor)
                zeroFill(&srcSectorBuf)
                let srcPos = lbaCursor * inputLogicalSectorSize
                let readBytes = try source.readRawBytesAt(
                    fileOffset: srcPos, dest: &srcSectorBuf, destOff: 0, length: inputLogicalSectorSize
                )

                if readBytes > 0 {
                    if inputLogicalSectorSize >= 2352 && (inputUserDataOffset > 0 || track?.isAudio == true) {
                        frame2352Buf.copyBytes(from: srcSectorBuf, sourceOffset: 0, destOffset: 0, length: 2352)
                        if track?.isAudio == true {
                            // MAME CHD stores CD-DA audio samples in big-endian 16-bit order
                            swap16InPlace(&frame2352Buf, 0, 2352)
                        }
                    } else {
                        zeroFill(&user2048Buf)
                        let copyLen = min(SECTOR_SIZE, max(0, readBytes - inputUserDataOffset))
                        if copyLen > 0 && inputUserDataOffset >= 0 {
                            user2048Buf.copyBytes(
                                from: srcSectorBuf, sourceOffset: inputUserDataOffset, destOffset: 0, length: copyLen
                            )
                        }
                        buildRaw2352Frame(
                            data2048: user2048Buf,
                            lba: lbaCursor,
                            isMode2: effectiveMode2 || (track?.isMode2 == true),
                            dest: &frame2352Buf
                        )
                    }
                    let frameDestOff = f * unitBytes
                    hunkBuf.copyBytes(from: frame2352Buf, sourceOffset: 0, destOffset: frameDestOff, length: 2352)
                    if inputLogicalSectorSize == 2448 && readBytes >= 2448 {
                        hunkBuf.copyBytes(from: srcSectorBuf, sourceOffset: 2352, destOffset: frameDestOff + 2352, length: 96)
                    }
                }
                validBytesInHunk += unitBytes
                lbaCursor += 1
            }

            hunkBuf.withUnsafeBytes { raw in
                let part = UnsafeRawBufferPointer(rebasing: raw[0..<validBytesInHunk])
                rawShaDigest.update(bufferPointer: part)
                combinedShaDigest.update(bufferPointer: part)
            }

            var hunkCrcCalc = Crc32()
            hunkCrcCalc.update(hunkBuf, offset: 0, length: hunkBytes)
            let hunkCrc = Int(hunkCrcCalc.value)
            let currentFilePos = filePos

            if useV5Uncompressed {
                let rem = currentFilePos % hunkBytes
                let alignedPos = rem == 0 ? currentFilePos : currentFilePos + (hunkBytes - rem)
                if alignedPos > currentFilePos {
                    try fh.seek(toOffset: UInt64(alignedPos))
                }
                try fh.write(contentsOf: Data(hunkBuf))
                filePos = alignedPos + hunkBytes
                let exactBlockIdx = alignedPos / hunkBytes
                BinaryPrimitives.putU32BE(buf: &v5MapBytes, offset: hunkIdx * 4, value: exactBlockIdx)
            } else {
                // CHD v4: raw deflate per hunk (fallback to UNCOMPRESSED if compressed >= hunkBytes)
                let compLen = deflateRaw(hunkBuf, hunkBytes, &deflateOutBuf)
                let mapOff = hunkIdx * 16
                if compLen > 0 && compLen < hunkBytes {
                    try fh.write(contentsOf: Data(deflateOutBuf[0..<compLen]))
                    filePos += compLen
                    putU64BE(&v4MapBytes, mapOff, currentFilePos)
                    BinaryPrimitives.putU32BE(buf: &v4MapBytes, offset: mapOff + 8, value: hunkCrc)
                    BinaryPrimitives.putU16BE(buf: &v4MapBytes, offset: mapOff + 12, value: compLen & 0xFFFF)
                    v4MapBytes[mapOff + 14] = UInt8(truncatingIfNeeded: compLen >> 16)
                    v4MapBytes[mapOff + 15] = UInt8(truncatingIfNeeded: V34_MAP_ENTRY_COMPRESSED)
                } else {
                    try fh.write(contentsOf: Data(hunkBuf))
                    filePos += hunkBytes
                    putU64BE(&v4MapBytes, mapOff, currentFilePos)
                    BinaryPrimitives.putU32BE(buf: &v4MapBytes, offset: mapOff + 8, value: hunkCrc)
                    BinaryPrimitives.putU16BE(buf: &v4MapBytes, offset: mapOff + 12, value: hunkBytes & 0xFFFF)
                    v4MapBytes[mapOff + 14] = UInt8(truncatingIfNeeded: hunkBytes >> 16)
                    v4MapBytes[mapOff + 15] = UInt8(truncatingIfNeeded: V34_MAP_ENTRY_UNCOMPRESSED)
                }
            }

            if (hunkIdx & 0xF) == 0 || hunkIdx == totalHunks - 1 {
                let nowMs = nowMillis()
                if hunkIdx == totalHunks - 1 || nowMs - lastProgressEmitMs >= 120 {
                    lastProgressEmitMs = nowMs
                    onProgress?(lbaCursor.coerceAtMost(safeSectors), safeSectors)
                }
            }
        }

        // Append checksummed metadata to combined SHA-1 (tagged in tag+payload order)
        for record in metaRecords {
            combinedShaDigest.update(data: Array(BinaryPrimitives.encodeAscii(record.tag).prefix(4)))
            combinedShaDigest.update(data: record.payload)
        }

        rawSha1Bytes = Array(rawShaDigest.finalize())
        combinedSha1Bytes = Array(combinedShaDigest.finalize())

        var finalHeader = [UInt8](repeating: 0, count: headerSize)
        finalHeader.copyBytes(from: CHD_MAGIC, sourceOffset: 0, destOffset: 0, length: 8)
        BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 8, value: headerSize)
        if useV5Uncompressed {
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 12, value: 5)
            // compressors[0..3] = 0 (uncompressed)
            putU64BE(&finalHeader, 32, logicalBytes)
            putU64BE(&finalHeader, 40, headerSize) // mapOffset
            putU64BE(&finalHeader, 48, metaRecords.isEmpty ? 0 : metaOffsetStart)
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 56, value: hunkBytes)
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 60, value: unitBytes)
            finalHeader.copyBytes(from: rawSha1Bytes, sourceOffset: 0, destOffset: 64, length: 20)
            finalHeader.copyBytes(from: combinedSha1Bytes, sourceOffset: 0, destOffset: 84, length: 20)
        } else {
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 12, value: 4)
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 16, value: 0x0000_0002) // writeable / standalone
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 20, value: COMPRESSION_ZLIB_ID)
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 24, value: totalHunks)
            putU64BE(&finalHeader, 28, logicalBytes)
            putU64BE(&finalHeader, 36, metaRecords.isEmpty ? 0 : metaOffsetStart)
            BinaryPrimitives.putU32BE(buf: &finalHeader, offset: 44, value: hunkBytes)
            finalHeader.copyBytes(from: combinedSha1Bytes, sourceOffset: 0, destOffset: 48, length: 20)
            // parentSha1 (68..87) stays 0
            finalHeader.copyBytes(from: rawSha1Bytes, sourceOffset: 0, destOffset: 88, length: 20)
        }

        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: Data(finalHeader))
        try fh.write(contentsOf: Data(useV5Uncompressed ? v5MapBytes : v4MapBytes))
        try fh.close()
        fhClosed = true

        // Stream temp file to primaryOut while computing whole-file CRC-32
        var outCrc32 = Crc32()
        var totalChdBytes = 0
        let readHandle: FileHandle
        do {
            readHandle = try FileHandle(forReadingFrom: tempURL)
        } catch {
            throw DiscForgeError.io("Unable to reopen temporary CHD file")
        }
        defer { try? readHandle.close() }
        while true {
            try Task.checkCancellation()
            guard let chunk = try readHandle.read(upToCount: 131_072), !chunk.isEmpty else { break }
            let bytes = [UInt8](chunk)
            try primaryOut.write(bytes, offset: 0, length: bytes.count)
            outCrc32.update(bytes, offset: 0, length: bytes.count)
            totalChdBytes += bytes.count
        }
        try primaryOut.flush()

        let shaHex = toHex(rawSha1Bytes, 0, 20)
        let combinedHex = toHex(combinedSha1Bytes, 0, 20)
        let crcHex = String(format: "%08X", outCrc32.value)
        let info = ChdImageHeaderInfo(
            version: useV5Uncompressed ? 5 : 4,
            compressionLabel: useV5Uncompressed ? "Uncompressed (NONE)" : "Zlib (Deflate L\(options.chdZlibLevel))",
            isReadableCodec: true,
            logicalBytes: logicalBytes,
            hunkBytes: hunkBytes,
            unitBytes: unitBytes,
            totalHunks: totalHunks,
            totalFrames: safeSectors,
            rawSha1Hex: shaHex,
            sha1Hex: combinedHex,
            tracks: effectiveTracks,
            metadataTags: metaRecords.map { $0.tag }
        )
        return ChdWriteResult(
            headerInfo: info,
            totalFrames: safeSectors,
            chdFileBytes: totalChdBytes,
            uncompressedBytes: safeSectors * 2352,
            sha1Hex: shaHex,
            crc32Hex: crcHex
        )
    }

    // MARK: - Metadata

    private static func buildChdCdMetadataEntries(
        _ tracks: [DiscTrackDescriptor],
        _ totalSectors: Int
    ) -> [(tag: String, payload: [UInt8])] {
        var result = [(tag: String, payload: [UInt8])]()
        for (idx, track) in tracks.enumerated() {
            let nextStart = idx + 1 < tracks.count ? tracks[idx + 1].startLba : totalSectors
            let frames = track.frameCount > 0 ? track.frameCount : (nextStart - track.startLba).coerceAtLeast(1)
            let typeStr: String
            if track.isAudio {
                typeStr = "AUDIO"
            } else if track.isMode2 {
                typeStr = "MODE2_RAW"
            } else {
                typeStr = "MODE1_RAW"
            }
            let metaText = "TRACK:\(track.trackNumber) TYPE:\(typeStr) SUBTYPE:NONE FRAMES:\(frames) PREGAP:\(track.pregapFrames) PGTYPE:MODE1 PGSUB:NONE POSTGAP:0\u{0}"
            result.append((tag: "CHT2", payload: BinaryPrimitives.encodeAscii(metaText)))
        }
        return result
    }

    private static func findTrackForLba(_ tracks: [DiscTrackDescriptor], _ lba: Int) -> DiscTrackDescriptor? {
        var matched: DiscTrackDescriptor? = tracks.first
        for t in tracks {
            if lba >= t.startLba { matched = t } else { break }
        }
        return matched
    }

    private static func readMetadataChain(
        _ source: RandomAccessSectorSource,
        _ firstOffset: Int
    ) throws -> ([DiscTrackDescriptor], [String]) {
        var tracks = [DiscTrackDescriptor]()
        var tags = [String]()
        var offset = firstOffset
        var guardCount = 0
        var cumulativeLba = 0

        while offset > 0 && offset <= source.totalRawBytes - 16 && guardCount < 256 {
            guardCount += 1
            var hdr = [UInt8](repeating: 0, count: 16)
            let r = try source.readRawBytesAt(fileOffset: offset, dest: &hdr, destOff: 0, length: 16)
            if r < 16 { break }
            let tag = BinaryPrimitives.decodeAscii(hdr, offset: 0, length: 4)
            let len = (Int(hdr[5]) << 16) | (Int(hdr[6]) << 8) | Int(hdr[7])
            let next = getU64BE(hdr, 8)
            tags.append(tag)

            if len >= 1 && len <= 65_536 && offset + 16 + len <= source.totalRawBytes {
                var payload = [UInt8](repeating: 0, count: len)
                _ = try source.readRawBytesAt(fileOffset: offset + 16, dest: &payload, destOff: 0, length: len)
                if tag == "CHT2" || tag == "CHTR" {
                    var str = BinaryPrimitives.decodeUtf8(payload, offset: 0, length: len)
                    while let last = str.unicodeScalars.last, last.value == 0 || last.value == 0x20 {
                        str.unicodeScalars.removeLast()
                    }
                    if let parsed = parseCht2Track(str, cumulativeLba) {
                        tracks.append(parsed)
                        cumulativeLba = cumulativeLba &+ parsed.frameCount
                    }
                } else if tag == "CHCD" {
                    // Legacy binary CD track table (CHCD): numTracks(4B) + per-track structs
                    if payload.count >= 4 {
                        let count = getI32BE(payload, 0).coerceIn(0, 99)
                        var pos = 4
                        for t in 0..<count {
                            if pos + 24 > payload.count { break }
                            let type = getI32BE(payload, pos)
                            let frames = getU32BE(payload, pos + 12)
                            let pregap = getU32BE(payload, pos + 16)
                            let isAudio = type == 5 || type == 6
                            let isMode2 = type == 2 || type == 3 || type == 4
                            tracks.append(
                                DiscTrackDescriptor(
                                    trackNumber: t + 1,
                                    modeLabel: isAudio ? "AUDIO" : (isMode2 ? "MODE2_RAW" : "MODE1_RAW"),
                                    sectorSize: 2352,
                                    startLba: cumulativeLba,
                                    frameCount: frames,
                                    pregapFrames: pregap,
                                    isAudio: isAudio,
                                    isMode2: isMode2
                                )
                            )
                            cumulativeLba = cumulativeLba &+ frames
                            pos += 24
                        }
                    }
                }
            }
            if next <= offset { break }
            offset = next
        }

        var distinct = [String]()
        for t in tags where !distinct.contains(t) {
            distinct.append(t)
        }
        return (tracks, distinct)
    }

    private static func parseCht2Track(_ text: String, _ defaultStartLba: Int) -> DiscTrackDescriptor? {
        var tokens = [String: String]()
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0B}" || $0 == "\u{0C}" })
        for part in parts {
            guard let colon = part.firstIndex(of: ":"), colon != part.startIndex else { continue }
            let key = part[part.startIndex..<colon].uppercased()
            let value = String(part[part.index(after: colon)...])
            tokens[key] = value
        }
        guard let trackNumStr = tokens["TRACK"], let trackNum = Int(trackNumStr) else { return nil }
        let type = tokens["TYPE"]?.uppercased() ?? "MODE1_RAW"
        let frames = tokens["FRAMES"].flatMap { Int($0) } ?? 0
        let pregap = tokens["PREGAP"].flatMap { Int($0) } ?? 0
        let isAudio = type.contains("AUDIO")
        let isMode2 = type.contains("MODE2")
        let secSize: Int
        if type.contains("2048") || type == "MODE1" || type == "MODE2_FORM1" {
            secSize = 2048
        } else {
            secSize = 2352
        }
        return DiscTrackDescriptor(
            trackNumber: trackNum,
            modeLabel: type,
            sectorSize: secSize,
            startLba: defaultStartLba,
            frameCount: frames,
            pregapFrames: pregap,
            controlFlags: isAudio ? 0x10 : 0x14,
            isAudio: isAudio,
            isMode2: isMode2
        )
    }

    private static func inferUnitBytes(
        _ hunkBytes: Int,
        _ tracks: [DiscTrackDescriptor],
        _ tags: [String]
    ) -> Int {
        if !tracks.isEmpty || tags.contains(where: { $0 == "CHT2" || $0 == "CHTR" || $0 == "CHCD" }) {
            if hunkBytes % 2448 == 0 { return 2448 }
        }
        if hunkBytes % 2448 == 0 { return 2448 }
        if hunkBytes % 2352 == 0 { return 2352 }
        return SECTOR_SIZE
    }

    // MARK: - Frame helpers

    static func buildRaw2352Frame(data2048: [UInt8], lba: Int, isMode2: Bool, dest: inout [UInt8]) {
        zeroFill(&dest)
        dest[0] = 0x00
        for i in 1...10 { dest[i] = 0xFF }
        dest[11] = 0x00
        let totalFrames = lba + 150
        dest[12] = BinaryPrimitives.intToBcd(value: totalFrames / (75 * 60))
        dest[13] = BinaryPrimitives.intToBcd(value: (totalFrames / 75) % 60)
        dest[14] = BinaryPrimitives.intToBcd(value: totalFrames % 75)
        if isMode2 {
            dest[15] = 0x02
            dest[16] = 0x00; dest[17] = 0x00; dest[18] = 0x08; dest[19] = 0x00
            dest[20] = 0x00; dest[21] = 0x00; dest[22] = 0x08; dest[23] = 0x00
            dest.copyBytes(from: data2048, sourceOffset: 0, destOffset: 24, length: SECTOR_SIZE)
            let edc = BinaryPrimitives.computeEdc(buf: dest, offset: 16, length: 2056)
            BinaryPrimitives.putU32LE(buf: &dest, offset: 2072, value: edc)
        } else {
            dest[15] = 0x01
            dest.copyBytes(from: data2048, sourceOffset: 0, destOffset: 16, length: SECTOR_SIZE)
            let edc = BinaryPrimitives.computeEdc(buf: dest, offset: 0, length: 2064)
            BinaryPrimitives.putU32LE(buf: &dest, offset: 2064, value: edc)
        }
    }

    static func swap16InPlace(_ buf: inout [UInt8], _ offset: Int, _ length: Int) {
        var i = offset
        let end = offset + length - 1
        while i < end {
            let b = buf[i]
            buf[i] = buf[i + 1]
            buf[i + 1] = b
            i += 2
        }
    }

    private static func zeroFill(_ buf: inout [UInt8]) {
        for i in 0..<buf.count { buf[i] = 0 }
    }

    // MARK: - Raw deflate (Compression framework: COMPRESSION_ZLIB == raw deflate, same as Java nowrap=true)

    /// Returns the compressed length, or 0 when the output did not fit into `dst`.
    private static func deflateRaw(_ src: [UInt8], _ srcLen: Int, _ dst: inout [UInt8]) -> Int {
        let dstCap = dst.count
        return src.withUnsafeBufferPointer { sp -> Int in
            guard let sBase = sp.baseAddress else { return 0 }
            return dst.withUnsafeMutableBufferPointer { dp -> Int in
                guard let dBase = dp.baseAddress else { return 0 }
                return compression_encode_buffer(dBase, dstCap, sBase, srcLen, nil, COMPRESSION_ZLIB)
            }
        }
    }

    private static func inflateRaw(_ src: [UInt8], _ srcLen: Int, _ dst: inout [UInt8]) -> Int {
        let dstCap = dst.count
        return src.withUnsafeBufferPointer { sp -> Int in
            guard let sBase = sp.baseAddress else { return 0 }
            return dst.withUnsafeMutableBufferPointer { dp -> Int in
                guard let dBase = dp.baseAddress else { return 0 }
                return compression_decode_buffer(dBase, dstCap, sBase, srcLen, nil, COMPRESSION_ZLIB)
            }
        }
    }

    // MARK: - Big-endian helpers

    static func getU16BE(_ buf: [UInt8], _ off: Int) -> Int {
        return (Int(buf[off]) << 8) | Int(buf[off + 1])
    }

    static func getU32BE(_ buf: [UInt8], _ off: Int) -> Int {
        return (Int(buf[off]) << 24)
            | (Int(buf[off + 1]) << 16)
            | (Int(buf[off + 2]) << 8)
            | Int(buf[off + 3])
    }

    /// Kotlin `getU32BE(...).toInt()`: the low 32 bits interpreted as signed.
    static func getI32BE(_ buf: [UInt8], _ off: Int) -> Int {
        return Int(Int32(truncatingIfNeeded: getU32BE(buf, off)))
    }

    static func getU64BE(_ buf: [UInt8], _ off: Int) -> Int {
        var v: UInt64 = 0
        for i in 0..<8 {
            v = (v << 8) | UInt64(buf[off + i])
        }
        return Int(truncatingIfNeeded: v)
    }

    private static func putU64BE(_ buf: inout [UInt8], _ off: Int, _ value: Int) {
        for i in 0..<8 {
            buf[off + i] = UInt8(truncatingIfNeeded: value >> ((7 - i) * 8))
        }
    }

    private static func fourCcToString(_ v: Int) -> String {
        let b: [UInt8] = [
            UInt8(truncatingIfNeeded: v >> 24),
            UInt8(truncatingIfNeeded: v >> 16),
            UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v)
        ]
        return BinaryPrimitives.decodeAscii(b, offset: 0, length: 4)
    }

    private static func toHex(_ buf: [UInt8], _ off: Int, _ len: Int) -> String {
        return Array(buf[off..<(off + len)]).toHex()
    }

    // MARK: - ChdSectorSource

    final class ChdSectorSource: RandomAccessSectorSource {

        private let rawSource: RandomAccessSectorSource
        let info: ChdImageHeaderInfo

        // Exported stream exposes 2352-byte frames for 2448/2352 CD CHDs, or 2048-byte sectors for 2048 CHDs
        let exportedSectorSize: Int
        let totalExportedFrames: Int
        let totalRawBytes: Int
        let logicalSectorSize: Int = BinaryPrimitives.SECTOR_SIZE
        let isRaw2352: Bool

        private let lock = NSRecursiveLock()
        private let maxCachedHunks = 12
        private var hunkCache: [Int: [UInt8]] = [:]
        private var hunkOrder: [Int] = []
        private var v34Map: [UInt8]?
        private var v5Map: [UInt8]?

        init(rawSource: RandomAccessSectorSource, info: ChdImageHeaderInfo) {
            self.rawSource = rawSource
            self.info = info
            let exported = info.unitBytes >= 2352 ? 2352 : BinaryPrimitives.SECTOR_SIZE
            self.exportedSectorSize = exported
            let frames = max(info.totalFrames, info.logicalBytes / max(info.unitBytes, 1))
            self.totalExportedFrames = frames
            let (product, overflow) = max(frames, 0).multipliedReportingOverflow(by: exported)
            self.totalRawBytes = overflow ? Int.max : product
            self.isRaw2352 = exported == 2352
        }

        private func touch(_ idx: Int) {
            if let pos = hunkOrder.firstIndex(of: idx) {
                hunkOrder.remove(at: pos)
            }
            hunkOrder.append(idx)
        }

        /// Reads `count` entries * `entrySize` bytes of map data at `mapOffset`, bounded by the file size.
        private func readMap(mapOffset: Int, entrySize: Int) throws -> [UInt8] {
            let wanted = max(0, info.totalHunks)
            if mapOffset < 0 || mapOffset >= rawSource.totalRawBytes { return [] }
            let available = rawSource.totalRawBytes - mapOffset
            let (product, overflow) = wanted.multipliedReportingOverflow(by: entrySize)
            let mapLen = min(overflow ? Int.max : product, available)
            if mapLen <= 0 { return [] }
            var buf = [UInt8](repeating: 0, count: mapLen)
            _ = try rawSource.readRawBytesAt(fileOffset: mapOffset, dest: &buf, destOff: 0, length: mapLen)
            return buf
        }

        private func v34MapBytes() throws -> [UInt8] {
            if let m = v34Map { return m }
            var m = [UInt8]()
            if info.version == 3 || info.version == 4 {
                let mapOffset = info.version == 3 ? V3_HEADER_SIZE : V4_HEADER_SIZE
                m = try readMap(mapOffset: mapOffset, entrySize: 16)
            }
            v34Map = m
            return m
        }

        private func v5MapBytes() throws -> [UInt8] {
            if let m = v5Map { return m }
            var m = [UInt8]()
            if info.version == 5 {
                var hdr = [UInt8](repeating: 0, count: V5_HEADER_SIZE)
                let n = try rawSource.readRawBytesAt(fileOffset: 0, dest: &hdr, destOff: 0, length: V5_HEADER_SIZE)
                if n >= V5_HEADER_SIZE {
                    m = try readMap(mapOffset: getU64BE(hdr, 40), entrySize: 4)
                }
            }
            v5Map = m
            return m
        }

        private func readHunk(_ hunkIdx: Int, depth: Int = 0) throws -> [UInt8] {
            lock.lock()
            defer { lock.unlock() }
            if depth > 8 { throw DiscForgeError.io("Cyclic CHD self-hunk reference at #\(hunkIdx)") }
            if let cached = hunkCache[hunkIdx] {
                touch(hunkIdx)
                return cached
            }
            if info.hunkBytes > MAX_HUNK_BYTES {
                throw DiscForgeError.io("CHD hunk size too large: \(info.hunkBytes)")
            }
            var out = [UInt8](repeating: 0, count: info.hunkBytes)

            if info.version == 5 {
                let map = try v5MapBytes()
                if hunkIdx >= 0 && hunkIdx * 4 + 4 <= map.count {
                    let blockIdx = getU32BE(map, hunkIdx * 4)
                    if blockIdx > 0 {
                        let fileOffset = blockIdx * info.hunkBytes
                        _ = try rawSource.readRawBytesAt(fileOffset: fileOffset, dest: &out, destOff: 0, length: info.hunkBytes)
                    }
                }
            } else {
                let map = try v34MapBytes()
                let mapOff = hunkIdx * 16
                if hunkIdx >= 0 && mapOff + 16 <= map.count {
                    let offsetVal = getU64BE(map, mapOff)
                    let lenLo = getU16BE(map, mapOff + 12)
                    let lenHi = Int(map[mapOff + 14])
                    let compLen = lenLo | (lenHi << 16)
                    let type = Int(map[mapOff + 15]) & 0x0F

                    switch type {
                    case V34_MAP_ENTRY_INVALID:
                        break // Zero-filled hunk
                    case V34_MAP_ENTRY_UNCOMPRESSED:
                        let len = min(compLen > 0 ? compLen : info.hunkBytes, info.hunkBytes)
                        _ = try rawSource.readRawBytesAt(fileOffset: offsetVal, dest: &out, destOff: 0, length: len)
                    case V34_MAP_ENTRY_COMPRESSED:
                        var compBuf = [UInt8](repeating: 0, count: compLen)
                        let read = try rawSource.readRawBytesAt(fileOffset: offsetVal, dest: &compBuf, destOff: 0, length: compLen)
                        if read > 0 {
                            _ = inflateRaw(compBuf, read, &out)
                        }
                    case V34_MAP_ENTRY_MINI:
                        var i = 0
                        while i < info.hunkBytes {
                            let rem = min(8, info.hunkBytes - i)
                            out.copyBytes(from: map, sourceOffset: mapOff, destOffset: i, length: rem)
                            i += 8
                        }
                    case V34_MAP_ENTRY_SELF_HUNK:
                        let targetIdx = offsetVal.coerceIn(0, max(info.totalHunks - 1, 0))
                        let target = try readHunk(targetIdx, depth: depth + 1)
                        out.copyBytes(from: target, sourceOffset: 0, destOffset: 0, length: min(out.count, target.count))
                    default:
                        throw DiscForgeError.io("Unsupported CHD v\(info.version) map entry type: \(type)")
                    }
                }
            }

            // Convert CHD CD-DA audio frames back from big-endian PCM to standard little-endian
            if info.unitBytes >= 2352 && info.tracks.contains(where: { $0.isAudio }) {
                let framesPerHunk = info.hunkBytes / info.unitBytes
                let baseFrame = hunkIdx * framesPerHunk
                for f in 0..<framesPerHunk {
                    let lba = baseFrame + f
                    let track = ChdCodecEngine.findTrackForLba(info.tracks, lba)
                    if track?.isAudio == true && f * info.unitBytes + 2352 <= out.count {
                        ChdCodecEngine.swap16InPlace(&out, f * info.unitBytes, 2352)
                    }
                }
            }

            hunkCache[hunkIdx] = out
            touch(hunkIdx)
            while hunkOrder.count > maxCachedHunks {
                let eldest = hunkOrder.removeFirst()
                hunkCache.removeValue(forKey: eldest)
            }
            return out
        }

        func readRawBytesAt(fileOffset: Int, dest: inout [UInt8], destOff: Int, length: Int) throws -> Int {
            lock.lock()
            defer { lock.unlock() }
            if fileOffset < 0 || fileOffset >= totalRawBytes { return -1 }
            var remaining = min(length, totalRawBytes - fileOffset)
            var curPos = fileOffset
            var outOff = destOff
            var totalRead = 0
            let framesPerHunk = (info.hunkBytes / info.unitBytes).coerceAtLeast(1)

            while remaining > 0 {
                let frameIdx = curPos / exportedSectorSize
                let inFrameOff = curPos % exportedSectorSize
                let hunkIdx = frameIdx / framesPerHunk
                let frameInHunk = frameIdx % framesPerHunk
                let hunk = try readHunk(hunkIdx)
                let hunkByteOffset = frameInHunk * info.unitBytes + inFrameOff
                let copyLen = min(remaining, exportedSectorSize - inFrameOff, hunk.count - hunkByteOffset)
                if copyLen <= 0 || outOff + copyLen > dest.count { break }
                dest.copyBytes(from: hunk, sourceOffset: hunkByteOffset, destOffset: outOff, length: copyLen)
                curPos += copyLen
                outOff += copyLen
                remaining -= copyLen
                totalRead += copyLen
            }
            return totalRead == 0 ? -1 : totalRead
        }

        func readSector(lba: Int) throws -> [UInt8] {
            var out = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
            if exportedSectorSize == 2048 {
                _ = try readRawBytesAt(fileOffset: lba * BinaryPrimitives.SECTOR_SIZE, dest: &out, destOff: 0, length: BinaryPrimitives.SECTOR_SIZE)
            } else {
                var raw = [UInt8](repeating: 0, count: 2352)
                _ = try readRawBytesAt(fileOffset: lba * 2352, dest: &raw, destOff: 0, length: 2352)
                let hasSync = raw[0] == 0x00 && raw[11] == 0x00
                let isMode2 = hasSync && raw[15] == 0x02
                let off = hasSync ? (isMode2 ? 24 : 16) : 0
                out.copyBytes(from: raw, sourceOffset: off, destOffset: 0, length: BinaryPrimitives.SECTOR_SIZE)
            }
            return out
        }

        func readBytesAtLba(lba: Int, offsetInExtent: Int, buffer: inout [UInt8], length: Int) throws -> Int {
            let secOff = offsetInExtent / BinaryPrimitives.SECTOR_SIZE
            let byteInSec = offsetInExtent % BinaryPrimitives.SECTOR_SIZE
            let sec = try readSector(lba: lba + secOff)
            let copyLen = min(length, BinaryPrimitives.SECTOR_SIZE - byteInSec, buffer.count)
            if copyLen > 0 {
                buffer.copyBytes(from: sec, sourceOffset: byteInSec, destOffset: 0, length: copyLen)
            }
            return copyLen
        }

        func close() {
            lock.lock()
            defer { lock.unlock() }
            hunkCache.removeAll()
            hunkOrder.removeAll()
        }
    }
}
