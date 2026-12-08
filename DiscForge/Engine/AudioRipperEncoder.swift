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
        case .mp3_320:
            try ripAsMp3320(sectorSource: sectorSource, track: track, totalPcmBytes: totalPcmBytes,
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

    // MARK: - MP3 (MPEG-1 Layer III, 320 kbps CBR)

    private static func ripAsMp3320(
        sectorSource: RandomAccessSectorSource,
        track: InspectedAudioTrack,
        totalPcmBytes: Int,
        albumTitle: String,
        output: OutputByteStream,
        onProgress: ((Int, Int) -> Void)?
    ) throws {
        try output.write(buildId3v2Tag(track: track, albumTitle: albumTitle))

        let encoder = Mpeg1Layer3Cbr320Encoder()
        let startBytePos = track.startSector * CD_SECTOR_SIZE
        let samplesPerFrame = 1152
        var pcmChunk = [UInt8](repeating: 0, count: samplesPerFrame * 4)
        var offsetBytes = 0

        while offsetBytes < totalPcmBytes {
            try Task.checkCancellation()
            for i in 0..<pcmChunk.count { pcmChunk[i] = 0 }
            let want = min(pcmChunk.count, totalPcmBytes - offsetBytes)
            var got = 0
            while got < want {
                let n = try sectorSource.readRawBytesAt(fileOffset: startBytePos + offsetBytes + got,
                                                        dest: &pcmChunk, destOff: got, length: want - got)
                if n <= 0 { break }
                got += n
            }
            if got <= 0 { break }
            let mp3Frame = encoder.encodeFrame(pcm1152StereoLe: pcmChunk)
            try output.write(mp3Frame)
            offsetBytes += got
            onProgress?(offsetBytes, totalPcmBytes)
        }
    }

    private static func buildId3v2Tag(track: InspectedAudioTrack, albumTitle: String) -> [UInt8] {
        var framesOut = [UInt8]()
        func addTextFrame(_ frameId: String, _ text: String) {
            if ripIsBlank(text) { return }
            var payload: [UInt8] = [0x03]
            payload.append(contentsOf: Array(text.utf8))
            framesOut.append(contentsOf: Array(frameId.utf8.prefix(4)))
            let n = payload.count
            framesOut.append(UInt8(truncatingIfNeeded: (n >> 24) & 0xFF))
            framesOut.append(UInt8(truncatingIfNeeded: (n >> 16) & 0xFF))
            framesOut.append(UInt8(truncatingIfNeeded: (n >> 8) & 0xFF))
            framesOut.append(UInt8(truncatingIfNeeded: n & 0xFF))
            framesOut.append(0)
            framesOut.append(0)
            framesOut.append(contentsOf: payload)
        }
        addTextFrame("TIT2", ripIsBlank(track.title) ? "Track \(track.trackNumber)" : track.title)
        if !ripIsBlank(track.performer) { addTextFrame("TPE1", track.performer) }
        if !ripIsBlank(albumTitle) { addTextFrame("TALB", albumTitle) }
        addTextFrame("TRCK", String(format: "%02ld", track.trackNumber))

        let size = framesOut.count
        var header: [UInt8] = [0x49, 0x44, 0x33, 3, 0, 0]
        header.append(UInt8(truncatingIfNeeded: (size >> 21) & 0x7F))
        header.append(UInt8(truncatingIfNeeded: (size >> 14) & 0x7F))
        header.append(UInt8(truncatingIfNeeded: (size >> 7) & 0x7F))
        header.append(UInt8(truncatingIfNeeded: size & 0x7F))
        return header + framesOut
    }

    /// ISO 11172-3 style MPEG-1 Layer III (320 kbps CBR, 44.1 kHz stereo) encoder.
    private final class Mpeg1Layer3Cbr320Encoder {
        private var ringBuf = [[Double]](repeating: [Double](repeating: 0, count: 512), count: 2)
        private var ringPos = [Int](repeating: 0, count: 2)
        private var prevSubband = [[[Double]]](
            repeating: [[Double]](repeating: [Double](repeating: 0, count: 18), count: 32),
            count: 2
        )
        private var paddingSlotAcc = 0

        private struct QuantizedGrCh {
            var globalGain: Int
            var sfBands: [Int]
            var qVals: [Int]
        }

        private struct BitWriter {
            private var data: [UInt8]
            private var bitPos = 0

            init(capacityBytes: Int) {
                data = [UInt8](repeating: 0, count: capacityBytes + 8)
            }

            mutating func writeBits(_ value: Int, _ count: Int) {
                if count <= 0 { return }
                var i = count - 1
                while i >= 0 {
                    let bit = (value >> i) & 1
                    let byteIdx = bitPos >> 3
                    let bitInByte = 7 - (bitPos & 7)
                    if byteIdx < data.count && bit != 0 {
                        data[byteIdx] |= UInt8(1 << bitInByte)
                    }
                    bitPos += 1
                    i -= 1
                }
            }

            func toByteArray() -> [UInt8] {
                let len = min((bitPos + 7) / 8, data.count)
                return Array(data[0..<len])
            }
        }

        private static let SFB_L_STARTS: [Int] = [
            0, 4, 8, 12, 16, 20, 24, 30, 36, 44, 52, 62, 74, 90, 110, 134, 162, 196, 238, 288, 342, 576
        ]

        private static let ENWINDOW_APPROX: [Double] = (0..<512).map { i in
            let x = (Double(i) - 255.5) / 32.0
            let sinc = abs(x) < 1e-6 ? 1.0 : sin(Double.pi * x) / (Double.pi * x)
            let hann = 0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / 511.0))
            return sinc * hann
        }

        private static let POLYPHASE_COS: [[Double]] = (0..<32).map { k in
            (0..<64).map { i in
                cos((Double(2 * k + 1) * Double(16 + i) * Double.pi) / 64.0)
            }
        }

        private static let SINE_WIN_36: [Double] = (0..<36).map { n in
            sin(Double.pi / 36.0 * (Double(n) + 0.5))
        }

        private static let MDCT_COS_36: [[Double]] = (0..<18).map { k in
            (0..<36).map { n in
                cos((Double.pi / 36.0) * (2.0 * Double(n) + 1.0 + 18.0) * (2.0 * Double(k) + 1.0))
            }
        }

        func encodeFrame(pcm1152StereoLe: [UInt8]) -> [UInt8] {
            let sampleRate = AudioRipperEncoder.SAMPLE_RATE
            paddingSlotAcc += 39_600
            var padding = 0
            if paddingSlotAcc >= sampleRate {
                paddingSlotAcc -= sampleRate
                padding = 1
            }
            let frameBytes = 1044 + padding
            let mainDataBytes = frameBytes - 4 - 32
            let mainBitsTotal = mainDataBytes * 8
            let bitsPerGrCh = mainBitsTotal / 4

            var mdctOut = [[[Double]]](
                repeating: [[Double]](repeating: [Double](repeating: 0, count: 576), count: 2),
                count: 2
            )
            for gr in 0..<2 {
                for ch in 0..<2 {
                    var sbSamples = [[Double]](repeating: [Double](repeating: 0, count: 32), count: 18)
                    for t in 0..<18 {
                        let sampleIdx = gr * 576 + t * 32
                        for s in 0..<32 {
                            let byteIdx = (sampleIdx + s) * 4 + ch * 2
                            let rawInt = (Int(pcm1152StereoLe[byteIdx + 1]) << 8) | Int(pcm1152StereoLe[byteIdx])
                            let raw = Double(Int16(truncatingIfNeeded: rawInt))
                            pushAndAnalyzeSubband(ch: ch, sample: raw / 32768.0, outSb32: &sbSamples[t])
                        }
                    }
                    for sb in 0..<32 {
                        var inp = [Double](repeating: 0, count: 36)
                        for k in 0..<18 {
                            inp[k] = prevSubband[ch][sb][k]
                            inp[k + 18] = sbSamples[k][sb]
                            prevSubband[ch][sb][k] = sbSamples[k][sb]
                        }
                        for i in 0..<18 {
                            let signInv: Double = ((sb & 1) != 0 && (i & 1) != 0) ? -1.0 : 1.0
                            mdctOut[gr][ch][sb * 18 + i] = mdct36(inp, i) * signInv
                        }
                    }
                }
            }

            var sideBits = BitWriter(capacityBytes: 32)
            var mainBits = BitWriter(capacityBytes: mainDataBytes)

            sideBits.writeBits(0, 9)
            sideBits.writeBits(0, 3)
            sideBits.writeBits(0, 8)

            for gr in 0..<2 {
                for ch in 0..<2 {
                    let allocBits = (gr == 1 && ch == 1) ? (mainBitsTotal - bitsPerGrCh * 3) : bitsPerGrCh
                    let q = quantizeForCount1(mdctOut[gr][ch])
                    let globalGain = q.globalGain
                    let sfBands = q.sfBands
                    let qVals = q.qVals

                    sideBits.writeBits(allocBits, 12)
                    sideBits.writeBits(0, 9)
                    sideBits.writeBits(globalGain.coerceIn(0, 255), 8)
                    sideBits.writeBits(14, 4)
                    sideBits.writeBits(0, 1)
                    sideBits.writeBits(0, 5)
                    sideBits.writeBits(0, 5)
                    sideBits.writeBits(0, 5)
                    sideBits.writeBits(0, 4)
                    sideBits.writeBits(0, 3)
                    sideBits.writeBits(0, 1)
                    sideBits.writeBits(1, 1)
                    sideBits.writeBits(1, 1)

                    var bitsWritten = 0
                    for sfb in 0..<21 {
                        let bLen = sfb < 11 ? 4 : 2
                        mainBits.writeBits(sfBands[sfb], bLen)
                        bitsWritten += bLen
                    }
                    for quad in 0..<144 {
                        if bitsWritten + 8 > allocBits { break }
                        let idx = quad * 4
                        var zeroOneMask = 0
                        var signs = 0
                        var signCount = 0
                        for k in 0..<4 {
                            let v = qVals[idx + k]
                            if v != 0 {
                                zeroOneMask |= (1 << (3 - k))
                                signs = (signs << 1) | (v < 0 ? 1 : 0)
                                signCount += 1
                            }
                        }
                        mainBits.writeBits(zeroOneMask ^ 0x0F, 4)
                        if signCount > 0 { mainBits.writeBits(signs, signCount) }
                        bitsWritten += 4 + signCount
                    }
                    while bitsWritten < allocBits {
                        let chunk = min(32, allocBits - bitsWritten)
                        mainBits.writeBits(0, chunk)
                        bitsWritten += chunk
                    }
                }
            }

            var frame = [UInt8](repeating: 0, count: frameBytes)
            frame[0] = 0xFF
            frame[1] = 0xFB
            frame[2] = UInt8(truncatingIfNeeded: 0xE0 | (padding << 1))
            frame[3] = 0x04
            let sBytes = sideBits.toByteArray()
            let mBytes = mainBits.toByteArray()
            for i in 0..<min(32, sBytes.count) { frame[4 + i] = sBytes[i] }
            for i in 0..<min(mainDataBytes, mBytes.count) { frame[36 + i] = mBytes[i] }
            return frame
        }

        private func pushAndAnalyzeSubband(ch: Int, sample: Double, outSb32: inout [Double]) {
            let pos = (ringPos[ch] - 1 + 512) & 511
            ringPos[ch] = pos
            ringBuf[ch][pos] = sample
            var y = [Double](repeating: 0, count: 64)
            for i in 0..<64 {
                var sum = 0.0
                for j in 0..<8 {
                    let idx = i + j * 64
                    let rIdx = (pos + idx) & 511
                    sum += ringBuf[ch][rIdx] * Mpeg1Layer3Cbr320Encoder.ENWINDOW_APPROX[idx]
                }
                y[i] = sum
            }
            for k in 0..<32 {
                var acc = 0.0
                let row = Mpeg1Layer3Cbr320Encoder.POLYPHASE_COS[k]
                for i in 0..<64 {
                    acc += row[i] * y[i]
                }
                outSb32[k] = acc
            }
        }

        private func mdct36(_ inp: [Double], _ k: Int) -> Double {
            var sum = 0.0
            let cosRow = Mpeg1Layer3Cbr320Encoder.MDCT_COS_36[k]
            for n in 0..<36 {
                sum += inp[n] * Mpeg1Layer3Cbr320Encoder.SINE_WIN_36[n] * cosRow[n]
            }
            return sum
        }

        private func quantizeForCount1(_ xr: [Double]) -> QuantizedGrCh {
            var peak = 0.0
            for v in xr {
                let av = abs(v)
                if av > peak { peak = av }
            }
            let targetStep = max(peak * 1.15, 1e-6)
            let gFloat = 210.0 + 4.0 * (log(targetStep) / log(2.0))
            let globalGainRaw = gFloat.isFinite ? Int((gFloat + 0.5).rounded(.down)) : 210
            let globalGain = globalGainRaw.coerceIn(80, 250)
            let baseStep = pow(2.0, Double(globalGain - 210) / 4.0)

            var sfBands = [Int](repeating: 0, count: 21)
            var qVals = [Int](repeating: 0, count: 576)
            let starts = Mpeg1Layer3Cbr320Encoder.SFB_L_STARTS
            for sfb in 0..<21 {
                let start = starts[sfb]
                let end = starts[sfb + 1]
                var bandMax = 0.0
                for i in start..<end {
                    let av = abs(xr[i])
                    if av > bandMax { bandMax = av }
                }
                let maxSf = sfb < 11 ? 15 : 3
                var bestSf = 0
                if bandMax > 0.0 && bandMax < baseStep * 0.5 {
                    let ratio = baseStep / bandMax
                    let lg = log(ratio) / log(2.0)
                    bestSf = lg.isFinite ? Int(lg.rounded(.towardZero).coerceIn(0.0, Double(maxSf))) : 0
                }
                sfBands[sfb] = bestSf
                let bandStep = baseStep * pow(2.0, -Double(bestSf))
                for i in start..<end {
                    let norm = abs(xr[i]) / bandStep
                    let mag = norm >= 0.45 ? 1 : 0
                    qVals[i] = xr[i] < 0.0 ? -mag : mag
                }
            }
            return QuantizedGrCh(globalGain: globalGain, sfBands: sfBands, qVals: qVals)
        }
    }
}
