import Foundation
import CryptoKit

enum AudioRipperEncoder {

    private static let CD_SECTOR_SIZE = 2352
    private static let SAMPLE_RATE = 44_100
    private static let CHANNELS = 2

    static func ripTrackToStream(
        sectorSource: RandomAccessSectorSource,
        track: InspectedAudioTrack,
        format: AudioRipFormat,
        albumTitle: String,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws {
        let totalSectors = track.sectorCount.coerceAtLeast(0)
        let totalPcmBytes = totalSectors * CD_SECTOR_SIZE
        if totalSectors <= 0 {
            throw DiscForgeError.invalidArgument("Track \(track.trackNumber) has 0 sectors to rip.")
        }
        switch format {
        case .wav:
            try ripAsWav(sectorSource: sectorSource, startSector: track.startSector, totalSectors: totalSectors,
                         totalPcmBytes: totalPcmBytes, output: output, onProgress: onProgress)
        case .flac:
            try ripAsFlac(sectorSource: sectorSource, track: track, totalPcmBytes: totalPcmBytes,
                          albumTitle: albumTitle, output: output, onProgress: onProgress)
        }
        try output.flush()
    }

    private static func ripAsWav(
        sectorSource: RandomAccessSectorSource,
        startSector: Int,
        totalSectors: Int,
        totalPcmBytes: Int,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)?
    ) throws {
        try output.write(AudioCdEngine.buildWavHeader44(pcmDataBytes: totalPcmBytes))
        let chunkSectors = 32
        var buf = [UInt8](repeating: 0, count: chunkSectors * CD_SECTOR_SIZE)
        var doneSectors = 0
        while doneSectors < totalSectors {
            try Task.checkCancellation()
            let count = min(chunkSectors, totalSectors - doneSectors)
            let wantBytes = count * CD_SECTOR_SIZE
            let filePos = (startSector + doneSectors) * CD_SECTOR_SIZE
            let read = try sectorSource.readRawBytesAt(fileOffset: filePos, dest: &buf, destOff: 0, length: wantBytes)
            if read <= 0 { break }
            try output.write(buf, offset: 0, length: read)
            doneSectors += count
            onProgress?(doneSectors * CD_SECTOR_SIZE, totalPcmBytes)
        }
    }

    private static func ripAsFlac(
        sectorSource: RandomAccessSectorSource,
        track: InspectedAudioTrack,
        totalPcmBytes: Int,
        albumTitle: String,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)?
    ) throws {
        let totalSamples = totalPcmBytes / 4
        let startBytePos = track.startSector * CD_SECTOR_SIZE

        // Pass 1: MD5 of the unencoded signed 16-bit LE PCM
        var md5 = Insecure.MD5()
        var scanBuf = [UInt8](repeating: 0, count: 64 * 1024)
        var scanned = 0
        while scanned < totalPcmBytes {
            try Task.checkCancellation()
            let toRead = min(scanBuf.count, totalPcmBytes - scanned)
            let n = try sectorSource.readRawBytesAt(fileOffset: startBytePos + scanned, dest: &scanBuf, destOff: 0, length: toRead)
            if n <= 0 { break }
            md5.update(data: Data(scanBuf[0..<n]))
            scanned += n
        }
        let md5Digest = Array(md5.finalize())

        try output.write([0x66, 0x4C, 0x61, 0x43]) // "fLaC"

        var streamInfo = [UInt8](repeating: 0, count: 38)
        streamInfo[0] = 0x00
        streamInfo[1] = 0x00
        streamInfo[2] = 0x00
        streamInfo[3] = 34
        let blockSize = 4096
        streamInfo[4] = UInt8(truncatingIfNeeded: blockSize >> 8)
        streamInfo[5] = UInt8(truncatingIfNeeded: blockSize & 0xFF)
        streamInfo[6] = UInt8(truncatingIfNeeded: blockSize >> 8)
        streamInfo[7] = UInt8(truncatingIfNeeded: blockSize & 0xFF)
        let rateBits = (UInt64(SAMPLE_RATE) & 0xFFFFF) << 44
        let chBits = (UInt64(CHANNELS - 1) & 0x7) << 41
        let bpsBits = (UInt64(15) & 0x1F) << 36
        let sampleBits = UInt64(totalSamples) & 0xF_FFFF_FFFF
        let meta64: UInt64 = rateBits | chBits | bpsBits | sampleBits
        for i in 0..<8 {
            streamInfo[14 + i] = UInt8(truncatingIfNeeded: (meta64 >> UInt64((7 - i) * 8)) & 0xFF)
        }
        for i in 0..<16 { streamInfo[22 + i] = md5Digest[i] }
        try output.write(streamInfo)

        let vorbisPayload = buildFlacVorbisComment(track: track, albumTitle: albumTitle)
        let vLen = vorbisPayload.count
        try output.write([
            0x84,
            UInt8(truncatingIfNeeded: (vLen >> 16) & 0xFF),
            UInt8(truncatingIfNeeded: (vLen >> 8) & 0xFF),
            UInt8(truncatingIfNeeded: vLen & 0xFF)
        ])
        try output.write(vorbisPayload)

        var frameBufferBytes = [UInt8](repeating: 0, count: blockSize * 4)
        var offsetBytes = 0
        var frameIdx = 0
        while offsetBytes < totalPcmBytes {
            try Task.checkCancellation()
            let wantBytes = min(frameBufferBytes.count, totalPcmBytes - offsetBytes)
            var got = 0
            while got < wantBytes {
                let n = try sectorSource.readRawBytesAt(fileOffset: startBytePos + offsetBytes + got,
                                                        dest: &frameBufferBytes, destOff: got, length: wantBytes - got)
                if n <= 0 { break }
                got += n
            }
            if got < 4 { break }
            let samplesInBlock = got / 4
            let frameData = encodeFlacFrame(pcmLe: frameBufferBytes, sampleCount: samplesInBlock, frameIdx: frameIdx)
            try output.write(frameData)
            offsetBytes += got
            frameIdx += 1
            onProgress?(offsetBytes, totalPcmBytes)
        }
    }

    private static func appendU32LE(_ out: inout [UInt8], _ v: Int) {
        out.append(UInt8(truncatingIfNeeded: v & 0xFF))
        out.append(UInt8(truncatingIfNeeded: (v >> 8) & 0xFF))
        out.append(UInt8(truncatingIfNeeded: (v >> 16) & 0xFF))
        out.append(UInt8(truncatingIfNeeded: (v >> 24) & 0xFF))
    }

    private static func ripIsBlank(_ s: String) -> Bool {
        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func buildFlacVorbisComment(track: InspectedAudioTrack, albumTitle: String) -> [UInt8] {
        var out = [UInt8]()
        let vendor = Array("DiscForge Audio CD Ripper".utf8)
        appendU32LE(&out, vendor.count)
        out.append(contentsOf: vendor)

        var comments = [String]()
        if !ripIsBlank(track.title) { comments.append("TITLE=\(track.title)") }
        if !ripIsBlank(track.performer) { comments.append("ARTIST=\(track.performer)") }
        if !ripIsBlank(albumTitle) { comments.append("ALBUM=\(albumTitle)") }
        comments.append(String(format: "TRACKNUMBER=%02ld", track.trackNumber))
        if !ripIsBlank(track.isrc) { comments.append("ISRC=\(track.isrc)") }

        appendU32LE(&out, comments.count)
        for c in comments {
            let cb = Array(c.utf8)
            appendU32LE(&out, cb.count)
            out.append(contentsOf: cb)
        }
        return out
    }

    private static func encodeFlacFrame(pcmLe: [UInt8], sampleCount: Int, frameIdx: Int) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(sampleCount * 4 + 32)
        out.append(0xFF)
        out.append(0xF8)

        let blockCode: Int
        switch sampleCount {
        case 4096: blockCode = 0xC
        case 2048: blockCode = 0xB
        case 1024: blockCode = 0xA
        case 512: blockCode = 0x9
        case 256: blockCode = 0x8
        default: blockCode = 0x7
        }
        out.append(UInt8(truncatingIfNeeded: (blockCode << 4) | 0x09))
        out.append(UInt8(truncatingIfNeeded: (1 << 4) | (4 << 1)))
        writeFlacUtf8Number(&out, frameIdx)
        if blockCode == 0x7 {
            let v = sampleCount - 1
            out.append(UInt8(truncatingIfNeeded: (v >> 8) & 0xFF))
            out.append(UInt8(truncatingIfNeeded: v & 0xFF))
        }
        out.append(UInt8(truncatingIfNeeded: flacCrc8(out)))

        for ch in 0..<2 {
            let firstLo = pcmLe[ch * 2]
            let firstHi = pcmLe[ch * 2 + 1]
            var allConstant = true
            if sampleCount > 1 {
                for s in 1..<sampleCount {
                    let base = s * 4 + ch * 2
                    if pcmLe[base] != firstLo || pcmLe[base + 1] != firstHi {
                        allConstant = false
                        break
                    }
                }
            }
            if allConstant {
                out.append(0x00)
                out.append(firstHi)
                out.append(firstLo)
            } else {
                out.append(0x02)
                for s in 0..<sampleCount {
                    let base = s * 4 + ch * 2
                    out.append(pcmLe[base + 1])
                    out.append(pcmLe[base])
                }
            }
        }

        let crc16 = flacCrc16(out)
        out.append(UInt8(truncatingIfNeeded: (crc16 >> 8) & 0xFF))
        out.append(UInt8(truncatingIfNeeded: crc16 & 0xFF))
        return out
    }

    private static func writeFlacUtf8Number(_ out: inout [UInt8], _ value: Int) {
        func b(_ v: Int) -> UInt8 { return UInt8(truncatingIfNeeded: v) }
        if value < 0x80 {
            out.append(b(value))
        } else if value < 0x800 {
            out.append(b(0xC0 | (value >> 6)))
            out.append(b(0x80 | (value & 0x3F)))
        } else if value < 0x10000 {
            out.append(b(0xE0 | (value >> 12)))
            out.append(b(0x80 | ((value >> 6) & 0x3F)))
            out.append(b(0x80 | (value & 0x3F)))
        } else if value < 0x200000 {
            out.append(b(0xF0 | (value >> 18)))
            out.append(b(0x80 | ((value >> 12) & 0x3F)))
            out.append(b(0x80 | ((value >> 6) & 0x3F)))
            out.append(b(0x80 | (value & 0x3F)))
        } else {
            out.append(b(0xF8 | ((value >> 24) & 0x07)))
            out.append(b(0x80 | ((value >> 18) & 0x3F)))
            out.append(b(0x80 | ((value >> 12) & 0x3F)))
            out.append(b(0x80 | ((value >> 6) & 0x3F)))
            out.append(b(0x80 | (value & 0x3F)))
        }
    }

    private static func flacCrc8(_ buf: [UInt8]) -> Int {
        var crc = 0
        for byte in buf {
            crc ^= Int(byte)
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF
            }
        }
        return crc & 0xFF
    }

    private static func flacCrc16(_ buf: [UInt8]) -> Int {
        var crc = 0
        for byte in buf {
            crc ^= Int(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) & 0xFFFF : (crc << 1) & 0xFFFF
            }
        }
        return crc & 0xFFFF
    }

    // MARK: - Size estimate, playlist and ZIP export

    static func estimateRippedWavSizeBytes(track: InspectedAudioTrack) -> Int {
        return 44 + track.sectorCount.coerceAtLeast(0) * CD_SECTOR_SIZE
    }

    static func buildM3uPlaylist(tracks: [InspectedAudioTrack], albumTitle: String, exportedFilenames: [String]) -> String {
        var sb = "#EXTM3U\n"
        if !ripIsBlank(albumTitle) {
            sb += "#PLAYLIST:\(albumTitle)\n"
        }
        for (index, track) in tracks.enumerated() {
            guard index < exportedFilenames.count else { continue }
            let durationSec = (track.sectorCount / 75).coerceAtLeast(0)
            let artistPart = track.performer.trimmingCharacters(in: .whitespacesAndNewlines)
            let titlePart = ripIsBlank(track.title) ? String(format: "Track %02d", track.trackNumber) : track.title
            let display = artistPart.isEmpty ? titlePart : "\(artistPart) - \(titlePart)"
            sb += "#EXTINF:\(durationSec),\(display)\n"
            sb += "\(exportedFilenames[index])\n"
        }
        return sb
    }

    private static func sanitizeEntryStem(_ raw: String) -> String {
        let bad: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        return String(raw.map { bad.contains($0) ? "_" : $0 }).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeUniqueZipEntryName(existingLower: Set<String>, desired: String) -> String {
        if !existingLower.contains(desired.lowercased()) { return desired }
        let hasExt = desired.contains(".") && !desired.hasPrefix(".")
        let stem = hasExt ? desired.substringBeforeLast(".") : desired
        let ext = hasExt ? "." + desired.substringAfterLast(".") : ""
        var counter = 1
        while true {
            let candidate = "\(stem) (\(counter))\(ext)"
            if !existingLower.contains(candidate.lowercased()) { return candidate }
            counter += 1
        }
    }

    /// Output stream that forwards to a file while tracking the byte count and CRC-32.
    private final class CrcCountingOutputStream: OutputByteStream {
        private let inner: OutputByteStream
        private(set) var crc = Crc32()
        private(set) var byteCount = 0

        init(inner: OutputByteStream) { self.inner = inner }

        func write(_ bytes: [UInt8]) throws {
            crc.update(bytes)
            byteCount += bytes.count
            try inner.write(bytes)
        }

        func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
            crc.update(bytes, offset: offset, length: length)
            byteCount += length
            try inner.write(bytes, offset: offset, length: length)
        }

        func flush() throws { try inner.flush() }
        func close() throws { try inner.close() }
    }

    /// Rips each track to a temporary file, then packs them (STORED) into a ZIP written to `output`,
    /// optionally with an M3U playlist. Returns the exported entry names.
    static func ripTracksToZipStream(
        tracks: [InspectedAudioTrack],
        format: AudioRipFormat,
        albumTitle: String,
        includeM3uPlaylist: Bool,
        output: OutputByteStream,
        trackSourceProvider: (InspectedAudioTrack) throws -> RandomAccessSectorSource,
        onProgress: ((_ trackIndex: Int, _ totalTracks: Int, _ trackTitle: String, _ doneBytes: Int, _ totalBytes: Int) -> Void)? = nil
    ) async throws -> [String] {
        if tracks.isEmpty {
            throw DiscForgeError.invalidArgument("No audio tracks selected to rip.")
        }
        var totalAllPcmBytes = 0
        for t in tracks { totalAllPcmBytes += t.sectorCount.coerceAtLeast(1) * CD_SECTOR_SIZE }
        totalAllPcmBytes = totalAllPcmBytes.coerceAtLeast(1)

        let zip = ZipStoreWriter(output: output)
        var usedNamesLower = Set<String>()
        var exportedNames = [String]()
        var completedPcmBytes = 0

        for (idx, track) in tracks.enumerated() {
            try Task.checkCancellation()
            var stem = sanitizeEntryStem(track.title)
            if stem.isEmpty { stem = String(format: "Track_%02d", track.trackNumber) }
            let baseName = String(format: "%02d - ", track.trackNumber) + stem + "." + format.fileExtension
            let uniqueName = makeUniqueZipEntryName(existingLower: usedNamesLower, desired: baseName)
            usedNamesLower.insert(uniqueName.lowercased())
            exportedNames.append(uniqueName)

            let source = try trackSourceProvider(track)
            let trackPcmBytes = track.sectorCount.coerceAtLeast(1) * CD_SECTOR_SIZE
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rip-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: tmp) }

            let fileOut = try FileOutputByteStream(url: tmp)
            let counting = CrcCountingOutputStream(inner: fileOut)
            let base = completedPcmBytes
            do {
                try await ripTrackToStream(
                    sectorSource: source, track: track, format: format, albumTitle: albumTitle,
                    output: counting,
                    onProgress: { doneInTrack, trackTotal in
                        let overall = (base + min(doneInTrack, trackTotal)).coerceIn(0, totalAllPcmBytes)
                        onProgress?(idx, tracks.count, track.title, overall, totalAllPcmBytes)
                    }
                )
                try counting.close()
            } catch {
                try? counting.close()
                throw error
            }
            try zip.addEntry(name: uniqueName, fileURL: tmp, size: counting.byteCount, crc: counting.crc.value)
            completedPcmBytes += trackPcmBytes
            onProgress?(idx + 1, tracks.count, track.title, completedPcmBytes.coerceAtMost(totalAllPcmBytes), totalAllPcmBytes)
        }

        if includeM3uPlaylist && !exportedNames.isEmpty {
            var m3uStem = sanitizeEntryStem(albumTitle)
            if m3uStem.isEmpty { m3uStem = "audio_cd_playlist" }
            let m3uName = makeUniqueZipEntryName(existingLower: usedNamesLower, desired: m3uStem + ".m3u")
            let text = buildM3uPlaylist(tracks: tracks, albumTitle: albumTitle, exportedFilenames: exportedNames)
            try zip.addEntry(name: m3uName, data: Array(text.utf8))
        }
        try zip.finish()
        return exportedNames
    }
}
