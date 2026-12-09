import Foundation
import AVFoundation
import CoreMedia

struct DiscSupportedFormatSpec {
    var title: String
    var primaryExtensions: [String]
    var autoConvertedExtensions: [String] = []
    var summary: String
}

enum DiscFormatRules {

    static let VCD_SVCD_SACD_EXTENSIONS = ["MPG", "MPEG", "DAT", "AVI", "M2V"]
    static let DVD_VIDEO_AUDIO_EXTENSIONS = ["MPG", "MPEG", "VOB", "M2V"]
    static let DVD_CONTAINER_META_EXTENSIONS = ["IFO", "BUP", "AOB"]
    static let AUDIO_CD_DIRECT_WAV_EXTENSIONS = ["WAV"]
    static let AUDIO_CD_CONVERTIBLE_EXTENSIONS = ["MP3", "AIFF", "AIF", "M4A", "WMA", "AAC", "FLAC", "OGG", "OPUS", "MP4", "3GP"]

    static func formatSpecForTemplate(templateId: DiscTemplateId?) -> DiscSupportedFormatSpec? {
        guard let templateId = templateId else { return nil }
        switch templateId {
        case .vcd20, .svcd:
            return DiscSupportedFormatSpec(
                title: "Video CD / Super Video CD / Super Audio CD Formats",
                primaryExtensions: VCD_SVCD_SACD_EXTENSIONS,
                summary: "Supported video & stream formats: .mpg, .mpeg, .dat, .avi, .m2v"
            )
        case .dvdVideo:
            return DiscSupportedFormatSpec(
                title: "DVD-Video & DVD-Audio Formats",
                primaryExtensions: DVD_VIDEO_AUDIO_EXTENSIONS,
                autoConvertedExtensions: DVD_CONTAINER_META_EXTENSIONS,
                summary: "Supported media formats: .mpg, .mpeg, .vob, .m2v (plus authored .ifo, .bup, .aob)"
            )
        case .audioCd:
            return DiscSupportedFormatSpec(
                title: "Enhanced Audio CD (.BIN/.CUE) 16-bit PCM + CD-TEXT",
                primaryExtensions: AUDIO_CD_DIRECT_WAV_EXTENSIONS,
                autoConvertedExtensions: AUDIO_CD_CONVERTIBLE_EXTENSIONS,
                summary: "Native 16-bit WAV (.wav). Auto-converts .mp3, .aiff/.aif, .m4a, .wma, .aac, .flac, .ogg, .opus into 16-bit 44.1 kHz stereo WAV/CD-DA frames with CD-TEXT & optional CD-Extra data."
            )
        case .audioDataCd:
            return DiscSupportedFormatSpec(
                title: "Mixed-Mode Audio / Data CD (.BIN/.CUE)",
                primaryExtensions: AUDIO_CD_DIRECT_WAV_EXTENSIONS,
                autoConvertedExtensions: AUDIO_CD_CONVERTIBLE_EXTENSIONS,
                summary: "Track 01 builds ISO 9660/Joliet DATA/ files & folders; Tracks 02..N convert AUDIO_TRACKS/ (.wav, .mp3, .flac, .m4a, .ogg, .aiff, .wma) to CD-DA audio."
            )
        default:
            return nil
        }
    }

    static func isAudioTrackExtension(ext: String) -> Bool {
        let up = ext.uppercased()
        return AUDIO_CD_DIRECT_WAV_EXTENSIONS.contains(up) || AUDIO_CD_CONVERTIBLE_EXTENSIONS.contains(up)
    }

    static func isWavExtension(ext: String) -> Bool {
        return ext.equalsIgnoreCase("WAV")
    }

    static func isRecognizedVcdMedia(ext: String) -> Bool {
        return VCD_SVCD_SACD_EXTENSIONS.contains(ext.uppercased())
    }
}

struct AudioPcmStreamMeta {
    var sampleRate: Int
    var channels: Int
    var bitsPerSample: Int
    var isBigEndian: Bool
    var isFloat: Bool
    var dataLengthBytes: Int
}

// MARK: - Regex helpers (file private)

/// Returns the capture groups (index 0 = whole match) of the first match, or nil.
private func audioRegexFirstMatch(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else {
        return nil
    }
    var groups = [String]()
    for i in 0..<match.numberOfRanges {
        let r = match.range(at: i)
        groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
    }
    return groups
}

/// Kotlin `String.matches(Regex)` for MM:SS:FF timestamps.
private func audioIsMsfTimestamp(_ text: String) -> Bool {
    guard let groups = audioRegexFirstMatch("^\\d{1,3}:\\d{2}:\\d{2}$", in: text) else { return false }
    return !groups.isEmpty
}

private func audioIsBlank(_ text: String) -> Bool {
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func audioIfBlank(_ text: String, _ defaultValue: String) -> String {
    return audioIsBlank(text) ? defaultValue : text
}

private func audioIsAsciiDigit(_ c: Character) -> Bool {
    return c.isASCII && c.isNumber
}

/// Mutable per-track state while a CUE sheet is parsed.
private final class AudioRawTrackBuilder {
    let number: Int
    let mode: String
    let isAudio: Bool
    let fileIndex: Int
    let binFilename: String
    var title = ""
    var performer = ""
    var isrc = ""
    var flags = [CueSubcodeFlag]()
    var index01Sector: Int? = nil
    var index00Sector: Int? = nil

    init(number: Int, mode: String, isAudio: Bool, fileIndex: Int, binFilename: String) {
        self.number = number
        self.mode = mode
        self.isAudio = isAudio
        self.fileIndex = fileIndex
        self.binFilename = binFilename
    }
}

enum AudioCdEngine {

    static let CD_SAMPLE_RATE = 44_100
    static let CD_CHANNELS = 2
    static let CD_BITS_PER_SAMPLE = 16
    static let CD_BYTES_PER_FRAME = 4 // 2 ch * 16-bit (2 bytes)
    static let CD_SECTOR_SIZE = 2352 // 588 stereo frames = 1/75 second

    static func collectOrderedAudioTracks(root: DiscFolder) -> [DiscFile] {
        var tracks = [DiscFile]()
        func walk(_ folder: DiscFolder) {
            if folder.name.equalsIgnoreCase("EXTRAS_DATA") || folder.name.equalsIgnoreCase("DATA") {
                return
            }
            for entry in folder.children {
                switch entry {
                case .file(let file):
                    if DiscFormatRules.isAudioTrackExtension(ext: file.fileExtension) || folder.id == "root" {
                        tracks.append(file)
                    }
                case .folder(let sub):
                    walk(sub)
                }
            }
        }
        walk(root)
        return tracks
    }

    /// Splits a mixed-mode project into the DATA tree (everything except AUDIO_TRACKS/) and the ordered audio files.
    static func collectMixedDataAndAudio(root: DiscFolder) -> (dataRoot: DiscFolder, audioTracks: [DiscFile]) {
        var audioTracks = [DiscFile]()
        func walkAudioFolder(_ folder: DiscFolder) {
            for entry in folder.children {
                switch entry {
                case .file(let file): audioTracks.append(file)
                case .folder(let sub): walkAudioFolder(sub)
                }
            }
        }

        var dataChildren = [DiscEntry]()
        for entry in root.children {
            if case .folder(let sub) = entry, sub.name.equalsIgnoreCase("AUDIO_TRACKS") {
                walkAudioFolder(sub)
            } else {
                dataChildren.append(entry)
            }
        }
        var dataRoot = root
        dataRoot.children = dataChildren
        return (dataRoot, audioTracks)
    }

    static func collectEnhancedExtraDataRoot(root: DiscFolder) -> DiscFolder? {
        func isExtrasName(_ name: String) -> Bool {
            return name.equalsIgnoreCase("EXTRAS_DATA") || name.equalsIgnoreCase("DATA")
        }
        var extrasFolder: DiscFolder? = nil
        for entry in root.children {
            if case .folder(let sub) = entry, isExtrasName(sub.name) {
                extrasFolder = sub
                break
            }
        }
        var combined = [DiscEntry]()
        if let extras = extrasFolder {
            combined.append(contentsOf: extras.children)
        }
        for entry in root.children {
            switch entry {
            case .folder(let sub):
                if isExtrasName(sub.name) && sub.id != extrasFolder?.id {
                    combined.append(entry)
                }
            case .file(let file):
                if !DiscFormatRules.isAudioTrackExtension(ext: file.fileExtension) {
                    combined.append(entry)
                }
            }
        }
        if combined.isEmpty { return nil }
        var result = root
        result.children = combined
        return result
    }

    static func estimateAudioCdTrackSectors(file: DiscFile) -> Int {
        let ext = file.fileExtension.uppercased()
        let bytes = file.source.sizeBytes
        let estPcmBytes: Int
        switch ext {
        case "WAV", "AIFF", "AIF":
            estPcmBytes = (bytes - 44).coerceAtLeast(CD_SECTOR_SIZE)
        case "MP3", "M4A", "AAC", "WMA", "OGG", "OPUS", "MP4", "3GP":
            // Compressed tracks expand roughly 8x-11x when decoded to 16-bit 44.1kHz stereo PCM
            estPcmBytes = (bytes * 9).coerceAtLeast(CD_SECTOR_SIZE)
        case "FLAC":
            estPcmBytes = (bytes * 2).coerceAtLeast(CD_SECTOR_SIZE)
        default:
            estPcmBytes = bytes.coerceAtLeast(CD_SECTOR_SIZE)
        }
        return ((estPcmBytes + CD_SECTOR_SIZE - 1) / CD_SECTOR_SIZE).coerceAtLeast(150)
    }

    static func formatCdMsf(sectorOffset: Int) -> String {
        let safe = sectorOffset.coerceAtLeast(0)
        let totalSeconds = safe / 75
        let frames = safe % 75
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02ld:%02ld:%02ld", minutes, seconds, frames)
    }

    static func computeCddbDiscId(trackSectorCounts: [Int]) -> String {
        if trackSectorCounts.isEmpty { return "" }
        func sumDigits(_ n: Int) -> Int {
            var v = max(n, 0)
            var s = 0
            while v > 0 {
                s += v % 10
                v /= 10
            }
            return s
        }
        var offsetSectors = 150 // Standard 2-second lead-in
        var checksum = 0
        for sectors in trackSectorCounts {
            checksum += sumDigits(offsetSectors / 75)
            offsetSectors += max(sectors, 1)
        }
        let totalSeconds = max((offsetSectors - 150) / 75, 1)
        let id = (((checksum % 0xFF) & 0xFF) << 24)
            | ((totalSeconds & 0xFFFF) << 8)
            | (trackSectorCounts.count & 0xFF)
        return String(format: "%08lX", id & 0xFFFF_FFFF)
    }

    /// Returns (title, artist) guessed from names like "01 - Artist - Title.wav".
    static func parseTrackMetadataFromFilename(filename: String) -> (title: String, artist: String) {
        let noExt = filename.substringBeforeLast(".", missingDelimiterValue: filename)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if noExt.isEmpty { return (filename, "") }
        func regexReplace(_ text: String, _ pattern: String, _ template: String) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
            let range = NSRange(location: 0, length: (text as NSString).length)
            return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
        }
        var cleaned = noExt.replacingOccurrences(of: "_", with: " ")
        cleaned = regexReplace(cleaned, "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = regexReplace(cleaned, "^(?:track\\s*)?\\d{1,2}\\s*[-.)_:]\\s*", "")
        cleaned = regexReplace(cleaned, "^track\\s*\\d{1,2}\\s+", "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = noExt }
        if let dashRange = cleaned.range(of: " - "), dashRange.lowerBound > cleaned.startIndex,
           dashRange.upperBound < cleaned.endIndex {
            let artist = String(cleaned[cleaned.startIndex..<dashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = String(cleaned[dashRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return (title, artist) }
            return (cleaned, "")
        }
        return (cleaned, "")
    }

    static func buildAudioCdCueSheet(
        binFilename: String,
        title: String,
        performer: String,
        trackTitles: [String],
        trackSectorCounts: [Int],
        discMeta: AudioCdDiscMetadata = AudioCdDiscMetadata(),
        trackMetaList: [AudioTrackMetadata] = []
    ) -> String {
        var sb = ""
        func appendLine(_ line: String) {
            sb += line
            sb += "\n"
        }
        func quoteSafe(_ text: String) -> String {
            return text.replacingOccurrences(of: "\"", with: "'")
        }

        let cleanTitle = audioIfBlank(quoteSafe(audioIfBlank(discMeta.albumTitle, title)), "Audio CD")
        let cleanPerformer = audioIfBlank(quoteSafe(audioIfBlank(discMeta.albumPerformer, performer)), "Various Artists")
        let genre = audioIfBlank(quoteSafe(discMeta.genre), "Audio CD")
        let comment = audioIfBlank(
            quoteSafe(discMeta.comment),
            "Authored with DiscForge Audio CD Engine (16-bit 44.1 kHz PCM)"
        )

        let catalogDigits = String(discMeta.catalogMcn.filter { audioIsAsciiDigit($0) })
        if catalogDigits.count == 13 {
            appendLine("CATALOG \(catalogDigits)")
        }
        appendLine("REM GENRE \"\(genre)\"")
        if !audioIsBlank(discMeta.date) {
            appendLine("REM DATE \(discMeta.date.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !audioIsBlank(discMeta.discId) {
            appendLine("REM DISCID \(discMeta.discId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())")
        }
        appendLine("REM COMMENT \"\(comment)\"")
        appendLine("TITLE \"\(cleanTitle)\"")
        appendLine("PERFORMER \"\(cleanPerformer)\"")
        if !audioIsBlank(discMeta.songwriter) {
            appendLine("SONGWRITER \"\(quoteSafe(discMeta.songwriter))\"")
        }
        if !audioIsBlank(discMeta.composer) {
            appendLine("REM COMPOSER \"\(quoteSafe(discMeta.composer))\"")
        }
        if !audioIsBlank(discMeta.arranger) {
            appendLine("REM ARRANGER \"\(quoteSafe(discMeta.arranger))\"")
        }
        if !audioIsBlank(discMeta.message) {
            appendLine("REM MESSAGE \"\(quoteSafe(discMeta.message))\"")
        }
        if discMeta.isEnhancedCdExtra {
            appendLine("REM ENHANCED_CD_EXTRA ON")
        }
        appendLine("FILE \"\(binFilename)\" BINARY")

        var cursorSector = 0
        for (idx, rawTrackName) in trackTitles.enumerated() {
            let trackNum = idx + 1
            let meta: AudioTrackMetadata? = idx < trackMetaList.count ? trackMetaList[idx] : nil
            let fallbackTitle = audioIfBlank(
                quoteSafe(rawTrackName.substringBeforeLast(".")),
                String(format: "Track %02ld", trackNum)
            )
            var cleanTrackTitle = fallbackTitle
            if let metaTitle = meta?.title, !audioIsBlank(metaTitle) {
                cleanTrackTitle = metaTitle
            }
            cleanTrackTitle = quoteSafe(cleanTrackTitle)

            var trackPerformer: String? = nil
            if let value = meta?.performer, !audioIsBlank(value) {
                trackPerformer = quoteSafe(value)
            }
            var trackSongwriter: String? = nil
            if let value = meta?.songwriter, !audioIsBlank(value) {
                trackSongwriter = quoteSafe(value)
            }
            var isrc = ""
            if let rawIsrc = meta?.isrc {
                let upper = rawIsrc.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                isrc = String(upper.unicodeScalars.filter { scalar in
                    (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
                }.map { Character($0) })
            }
            let flagSet = meta?.flags ?? []
            let sectors = (idx < trackSectorCounts.count ? trackSectorCounts[idx] : 150).coerceAtLeast(1)

            appendLine(String(format: "  TRACK %02ld AUDIO", trackNum))
            appendLine("    TITLE \"\(cleanTrackTitle)\"")
            if let value = trackPerformer, !audioIsBlank(value) {
                appendLine("    PERFORMER \"\(value)\"")
            }
            if let value = trackSongwriter, !audioIsBlank(value) {
                appendLine("    SONGWRITER \"\(value)\"")
            }
            if isrc.utf16.count == 12 {
                appendLine("    ISRC \(isrc)")
            }
            if !flagSet.isEmpty {
                // Deterministic order (declaration order of the enum)
                let orderedFlags = CueSubcodeFlag.allCases.filter { flagSet.contains($0) }
                appendLine("    FLAGS \(orderedFlags.map { $0.code }.joined(separator: " "))")
            }
            let pregap = (meta?.pregapMsf ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if audioIsMsfTimestamp(pregap) {
                appendLine("    PREGAP \(pregap)")
            }
            let pauseFrames = (meta?.index00PauseFrames ?? 0).coerceAtLeast(0)
            if pauseFrames > 0 && cursorSector + pauseFrames < cursorSector + sectors {
                appendLine("    INDEX 00 \(formatCdMsf(sectorOffset: cursorSector))")
                appendLine("    INDEX 01 \(formatCdMsf(sectorOffset: cursorSector + pauseFrames))")
            } else {
                appendLine("    INDEX 01 \(formatCdMsf(sectorOffset: cursorSector))")
            }
            let postgap = (meta?.postgapMsf ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if audioIsMsfTimestamp(postgap) {
                appendLine("    POSTGAP \(postgap)")
            }
            cursorSector += sectors
        }
        return sb
    }

    static func buildMixedAudioDataCueSheet(
        binFilename: String,
        volumeLabel: String,
        dataTrackMode: String,
        dataTrackSectors: Int,
        dataPregapGapSectors: Int,
        audioTrackTitles: [String],
        audioTrackSectorCounts: [Int],
        discMeta: AudioCdDiscMetadata = AudioCdDiscMetadata(),
        audioTrackMetaList: [AudioTrackMetadata] = [],
        copyProtectionEnabled: Bool = false
    ) -> String {
        var sb = ""
        func appendLine(_ line: String) {
            sb += line
            sb += "\n"
        }
        func quoteSafe(_ text: String) -> String {
            return text.replacingOccurrences(of: "\"", with: "'")
        }
        let cleanTitle = audioIfBlank(quoteSafe(audioIfBlank(discMeta.albumTitle, volumeLabel)), "Mixed Audio/Data CD")
        let cleanPerformer = audioIfBlank(quoteSafe(discMeta.albumPerformer), "Various Artists")
        if copyProtectionEnabled {
            appendLine("REM COPY_PROTECTION ON")
        }
        let catalogDigits = String(discMeta.catalogMcn.filter { audioIsAsciiDigit($0) })
        if catalogDigits.count == 13 {
            appendLine("CATALOG \(catalogDigits)")
        }
        appendLine("REM MIXED_MODE ON")
        if !audioIsBlank(discMeta.genre) {
            appendLine("REM GENRE \"\(quoteSafe(discMeta.genre))\"")
        }
        if !audioIsBlank(discMeta.date) {
            appendLine("REM DATE \(discMeta.date.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        appendLine("REM COMMENT \"\(quoteSafe(discMeta.comment))\"")
        appendLine("TITLE \"\(cleanTitle)\"")
        appendLine("PERFORMER \"\(cleanPerformer)\"")
        if !audioIsBlank(discMeta.songwriter) {
            appendLine("SONGWRITER \"\(quoteSafe(discMeta.songwriter))\"")
        }
        appendLine("FILE \"\(binFilename)\" BINARY")
        appendLine("  TRACK 01 \(dataTrackMode)")
        appendLine("    TITLE \"\(cleanTitle) (Data)\"")
        appendLine("    INDEX 01 00:00:00")

        var cursorSector = max(dataTrackSectors, 1)
        for (idx, rawName) in audioTrackTitles.enumerated() {
            let trackNum = idx + 2
            let meta: AudioTrackMetadata? = idx < audioTrackMetaList.count ? audioTrackMetaList[idx] : nil
            let fallbackTitle = audioIfBlank(
                quoteSafe(rawName.substringBeforeLast(".", missingDelimiterValue: rawName)),
                String(format: "Track %02ld", trackNum)
            )
            var cleanTrackTitle = fallbackTitle
            if let metaTitle = meta?.title, !audioIsBlank(metaTitle) {
                cleanTrackTitle = metaTitle
            }
            cleanTrackTitle = quoteSafe(cleanTrackTitle)
            var trackPerformer: String? = nil
            if let value = meta?.performer, !audioIsBlank(value) { trackPerformer = quoteSafe(value) }
            var trackSongwriter: String? = nil
            if let value = meta?.songwriter, !audioIsBlank(value) { trackSongwriter = quoteSafe(value) }
            var isrc = ""
            if let rawIsrc = meta?.isrc {
                let upper = rawIsrc.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                isrc = String(upper.unicodeScalars.filter { scalar in
                    (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
                }.map { Character($0) })
            }
            let flagSet = meta?.flags ?? []
            let sectors = (idx < audioTrackSectorCounts.count ? audioTrackSectorCounts[idx] : 150).coerceAtLeast(1)

            appendLine(String(format: "  TRACK %02ld AUDIO", trackNum))
            appendLine("    TITLE \"\(cleanTrackTitle)\"")
            if let value = trackPerformer { appendLine("    PERFORMER \"\(value)\"") }
            if let value = trackSongwriter { appendLine("    SONGWRITER \"\(value)\"") }
            if isrc.utf16.count == 12 { appendLine("    ISRC \(isrc)") }
            if !flagSet.isEmpty {
                let orderedFlags = CueSubcodeFlag.allCases.filter { flagSet.contains($0) }
                appendLine("    FLAGS \(orderedFlags.map { $0.code }.joined(separator: " "))")
            }

            if idx == 0 && dataPregapGapSectors > 0 {
                appendLine("    INDEX 00 \(formatCdMsf(sectorOffset: cursorSector))")
                cursorSector += dataPregapGapSectors
                appendLine("    INDEX 01 \(formatCdMsf(sectorOffset: cursorSector))")
            } else {
                let pauseFrames = (meta?.index00PauseFrames ?? 0).coerceAtLeast(0)
                if pauseFrames > 0 && pauseFrames < sectors {
                    appendLine("    INDEX 00 \(formatCdMsf(sectorOffset: cursorSector))")
                    appendLine("    INDEX 01 \(formatCdMsf(sectorOffset: cursorSector + pauseFrames))")
                } else {
                    appendLine("    INDEX 01 \(formatCdMsf(sectorOffset: cursorSector))")
                }
            }
            cursorSector += sectors
        }
        return sb
    }

    struct ParsedCueSheet {
        var discTitle: String
        var discPerformer: String
        var binFilename: String?
        var tracks: [InspectedAudioTrack]
        var dataTrackCount: Int = 0
        var firstDataTrackMode: String? = nil
        var fileCount: Int = 0
        var allFileTracks: [InspectedCueFileTrack] = []
        var fileNames: [String] = []
    }

    static func parseCueSheet(
        cueText: String,
        totalBinBytes: Int,
        binUriString: String
    ) -> ParsedCueSheet {
        return parseCueSheetMultiBin(
            cueText: cueText,
            attachedBinsByKey: [:],
            fallbackSingleBytes: totalBinBytes,
            fallbackSingleUri: binUriString
        )
    }

    /// `attachedBinsByKey` keys: "file_idx:<n>" or the lower-cased BIN file name; values are (byteSize, uriString).
    static func parseCueSheetMultiBin(
        cueText: String,
        attachedBinsByKey: [String: (Int, String)],
        fallbackSingleBytes: Int = 0,
        fallbackSingleUri: String = ""
    ) -> ParsedCueSheet {

        func quotedValue(_ line: String) -> String? {
            guard let groups = audioRegexFirstMatch("\"([^\"]*)\"", in: line), groups.count > 1 else { return nil }
            return groups[1]
        }

        func parseMsfToSectors(_ line: String) -> Int? {
            guard let groups = audioRegexFirstMatch("(\\d{1,3}):(\\d{2}):(\\d{2})", in: line), groups.count > 3 else {
                return nil
            }
            guard let minutes = Int(groups[1]), let seconds = Int(groups[2]), let frames = Int(groups[3]) else {
                return nil
            }
            return minutes * 60 * 75 + seconds * 75 + frames
        }

        func splitWhitespace(_ line: String) -> [String] {
            return line.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        }

        func hasPrefixIgnoreCase(_ line: String, _ prefix: String) -> Bool {
            return line.lowercased().hasPrefix(prefix.lowercased())
        }

        var discTitle = ""
        var discPerformer = ""
        var orderedFilenames = [String]()
        var dataTrackCount = 0
        var firstDataTrackMode: String? = nil

        var allTracks = [AudioRawTrackBuilder]()
        var currentTrack: AudioRawTrackBuilder? = nil

        let normalizedCue = cueText.removePrefix("\u{FEFF}")
        for rawLine in normalizedCue.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || hasPrefixIgnoreCase(line, "REM ") || line.equalsIgnoreCase("REM") { continue }

            if hasPrefixIgnoreCase(line, "FILE ") {
                var rawPath: String
                if let quoted = quotedValue(line) {
                    rawPath = quoted
                } else {
                    var stripped = line
                    if let groups = audioRegexFirstMatch("^FILE\\s+", in: line, options: [.caseInsensitive]), let whole = groups.first {
                        stripped = String(line.dropFirst(whole.count))
                    }
                    rawPath = stripped.trimmingCharacters(in: .whitespacesAndNewlines).substringBefore(" ")
                }
                var cleanName = rawPath
                    .substringAfterLast("/")
                    .substringAfterLast("\\")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if audioIsBlank(cleanName) {
                    cleanName = "track_\(orderedFilenames.count + 1).bin"
                }
                orderedFilenames.append(cleanName)
                currentTrack = nil
            } else if hasPrefixIgnoreCase(line, "TRACK ") {
                if orderedFilenames.isEmpty {
                    orderedFilenames.append("disc.bin")
                }
                let curFileIdx = (orderedFilenames.count - 1).coerceAtLeast(0)
                let parts = splitWhitespace(line)
                let num = parts.count > 1 ? (Int(parts[1]) ?? (allTracks.count + 1)) : (allTracks.count + 1)
                let mode = parts.count > 2 ? parts[2].uppercased() : "AUDIO"
                let isAudio = mode == "AUDIO"
                if !isAudio {
                    dataTrackCount += 1
                    if firstDataTrackMode == nil { firstDataTrackMode = mode }
                }
                let builder = AudioRawTrackBuilder(
                    number: num,
                    mode: mode,
                    isAudio: isAudio,
                    fileIndex: curFileIdx,
                    binFilename: orderedFilenames[curFileIdx]
                )
                allTracks.append(builder)
                currentTrack = builder
            } else if hasPrefixIgnoreCase(line, "TITLE ") {
                let value = quotedValue(line) ?? line.substringAfter(" ").trimmingCharacters(in: .whitespacesAndNewlines)
                if let track = currentTrack { track.title = value } else { discTitle = value }
            } else if hasPrefixIgnoreCase(line, "PERFORMER ") {
                let value = quotedValue(line) ?? line.substringAfter(" ").trimmingCharacters(in: .whitespacesAndNewlines)
                if let track = currentTrack { track.performer = value } else { discPerformer = value }
            } else if hasPrefixIgnoreCase(line, "ISRC ") {
                if let track = currentTrack {
                    track.isrc = line.substringAfter(" ").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if hasPrefixIgnoreCase(line, "FLAGS ") {
                let tokens = splitWhitespace(line.substringAfter(" ").trimmingCharacters(in: .whitespacesAndNewlines))
                for token in tokens {
                    if let flag = CueSubcodeFlag.allCases.first(where: { $0.code.equalsIgnoreCase(token) }),
                       let track = currentTrack,
                       !track.flags.contains(flag) {
                        track.flags.append(flag)
                    }
                }
            } else if hasPrefixIgnoreCase(line, "INDEX ") {
                let parts = splitWhitespace(line)
                let idxNum: Int? = parts.count > 1 ? Int(parts[1]) : nil
                if let secVal = parseMsfToSectors(line), let track = currentTrack {
                    if idxNum == 0 {
                        if track.index00Sector == nil { track.index00Sector = secVal }
                    } else if idxNum == 1 {
                        track.index01Sector = secVal
                    }
                }
            }
        }

        let fileCount = orderedFilenames.count
        func resolveFileBinding(_ fileIdx: Int, _ binName: String) -> (Int, String) {
            if let byIdx = attachedBinsByKey["file_idx:\(fileIdx)"], byIdx.0 > 0 { return byIdx }
            if let byName = attachedBinsByKey[binName.lowercased()], byName.0 > 0 { return byName }
            if fileCount <= 1 && fallbackSingleBytes > 0 {
                return (fallbackSingleBytes, fallbackSingleUri)
            }
            return (0, "")
        }

        var resolvedAudio = [InspectedAudioTrack]()
        var resolvedAllTracks = [InspectedCueFileTrack]()

        for i in 0..<allTracks.count {
            let cur = allTracks[i]
            let (fileBytes, fileUri) = resolveFileBinding(cur.fileIndex, cur.binFilename)
            let hasFileBin = fileBytes > 0 && !fileUri.isEmpty && !audioIsBlank(fileUri)
            let fileSectors = (fileBytes / CD_SECTOR_SIZE).coerceAtLeast(0)
            let rawStart = cur.index01Sector ?? cur.index00Sector ?? 0
            let startSector = hasFileBin ? rawStart.coerceAtMost(fileSectors) : rawStart
            var nextTrackInSameFile: AudioRawTrackBuilder? = nil
            if i + 1 < allTracks.count, allTracks[i + 1].fileIndex == cur.fileIndex {
                nextTrackInSameFile = allTracks[i + 1]
            }
            let sectorCount: Int
            if let next = nextTrackInSameFile {
                let nextStart = next.index00Sector ?? next.index01Sector ?? startSector
                sectorCount = (nextStart - startSector).coerceAtLeast(0)
            } else if hasFileBin {
                sectorCount = (fileSectors - startSector).coerceAtLeast(0)
            } else {
                sectorCount = 0
            }
            let durationStr = sectorCount > 0 ? formatCdMsf(sectorOffset: sectorCount) : "--:--:--"

            resolvedAllTracks.append(
                InspectedCueFileTrack(
                    trackNumber: cur.number,
                    trackMode: cur.mode,
                    isAudio: cur.isAudio,
                    fileIndex: cur.fileIndex,
                    binFilename: cur.binFilename,
                    title: cur.title,
                    binUriString: fileUri,
                    fileByteSize: fileBytes,
                    startSectorInFile: startSector,
                    sectorCount: sectorCount,
                    durationMsf: durationStr,
                    isAttached: hasFileBin
                )
            )

            if cur.isAudio {
                resolvedAudio.append(
                    InspectedAudioTrack(
                        trackNumber: cur.number,
                        title: audioIfBlank(cur.title, String(format: "Track %02ld", cur.number)),
                        performer: audioIfBlank(cur.performer, discPerformer),
                        isrc: cur.isrc,
                        flags: Set(cur.flags),
                        startSector: startSector,
                        sectorCount: sectorCount,
                        durationMsf: durationStr,
                        binUriString: fileUri,
                        binFilename: cur.binFilename,
                        fileIndex: cur.fileIndex
                    )
                )
            }
        }

        return ParsedCueSheet(
            discTitle: discTitle,
            discPerformer: discPerformer,
            binFilename: orderedFilenames.first,
            tracks: resolvedAudio,
            dataTrackCount: dataTrackCount,
            firstDataTrackMode: firstDataTrackMode,
            fileCount: fileCount,
            allFileTracks: resolvedAllTracks,
            fileNames: orderedFilenames
        )
    }

    static func validateCueSheet(cueText: String) -> [String] {
        var issues = [String]()
        let lines = cueText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        func hasPrefixIgnoreCase(_ line: String, _ prefix: String) -> Bool {
            return line.lowercased().hasPrefix(prefix.lowercased())
        }
        if !lines.contains(where: { hasPrefixIgnoreCase($0, "FILE ") }) {
            issues.append("Missing FILE \"<filename.bin>\" BINARY directive.")
        }
        let trackCount = lines.filter { hasPrefixIgnoreCase($0, "TRACK ") }.count
        if trackCount == 0 {
            issues.append("No TRACK entries defined.")
        }
        for line in lines where hasPrefixIgnoreCase(line, "INDEX") {
            if let groups = audioRegexFirstMatch("INDEX\\s+\\d+\\s+(\\d{1,3}):(\\d{2}):(\\d{2})", in: line, options: [.caseInsensitive]),
               groups.count > 3 {
                let sec = Int(groups[2]) ?? 99
                let frm = Int(groups[3]) ?? 99
                if sec > 59 || frm > 74 {
                    issues.append("Timestamp out of range in '\(line)' (SS <= 59, FF <= 74).")
                }
            } else {
                issues.append("Invalid INDEX format in '\(line)' (expected MM:SS:FF).")
            }
        }
        return issues
    }

    static func patchCueBinFilename(cueText: String, actualBinFilename: String) -> String {
        let pattern = "^(\\s*FILE\\s+\")([^\"]+)(\"\\s+\\S+.*)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else {
            return "FILE \"\(actualBinFilename)\" BINARY\n\(cueText)"
        }
        let ns = cueText as NSString
        let matches = regex.matches(in: cueText, options: [], range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty {
            return "FILE \"\(actualBinFilename)\" BINARY\n\(cueText)"
        }
        let result = NSMutableString(string: cueText)
        for match in matches.reversed() {
            let g1 = ns.substring(with: match.range(at: 1))
            let g3 = ns.substring(with: match.range(at: 3))
            result.replaceCharacters(in: match.range, with: g1 + actualBinFilename + g3)
        }
        return result as String
    }

    // MARK: - WAV export / CD-DA sector writer

    /// Converts any supported audio source into a standard 16-bit 44,100 Hz stereo PCM RIFF/WAVE
    /// file written to `outputStream`. Returns the number of bytes written (44-byte header + PCM).
    static func convertSourceToWav16Bit(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        filename: String,
        outputStream: OutputByteStream,
        onPcmBytesWritten: ((Int) -> Void)? = nil
    ) async throws -> Int {
        let tempPcmURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("discforge_wav_\(UUID().uuidString).pcm")
        defer { try? FileManager.default.removeItem(at: tempPcmURL) }

        var pcmTotal = 0
        let pcmOut = try FileOutputByteStream(url: tempPcmURL)
        do {
            pcmTotal = try await decodeSourceToCdDaPcmStream(
                streamResolver: streamResolver,
                source: source,
                filename: filename,
                output: pcmOut,
                padToCdDaSector: false,
                onBytesWritten: onPcmBytesWritten
            )
            try pcmOut.close()
        } catch {
            try? pcmOut.close()
            throw error
        }

        try outputStream.write(buildWavHeader44(pcmDataBytes: pcmTotal))
        let pcmIn = try FileInputByteStream(url: tempPcmURL)
        defer { pcmIn.close() }
        while true {
            try Task.checkCancellation()
            let chunk = try pcmIn.read(maxLength: 64 * 1024)
            if chunk.isEmpty { break }
            try outputStream.write(chunk)
        }
        try outputStream.flush()
        return 44 + pcmTotal
    }

    /// Converts any supported audio source into 16-bit 44,100 Hz stereo PCM CD-DA sectors (2352 bytes each).
    /// Returns the exact number of 2352-byte CD-DA sectors written to `output`.
    static func writeTrackAsCdDaSectors(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        filename: String,
        output: OutputByteStream,
        onBytesWritten: ((Int) -> Void)? = nil
    ) async throws -> Int {
        let totalBytes = try await decodeSourceToCdDaPcmStream(
            streamResolver: streamResolver,
            source: source,
            filename: filename,
            output: output,
            padToCdDaSector: true,
            onBytesWritten: onBytesWritten
        )
        return totalBytes / CD_SECTOR_SIZE
    }

    static func buildWavHeader44(pcmDataBytes: Int) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 44)
        let riffSize = (36 + pcmDataBytes).coerceAtMost(0xFFFFFFFF)
        let dataSize = pcmDataBytes.coerceAtMost(0xFFFFFFFF)
        let byteRate = CD_SAMPLE_RATE * CD_CHANNELS * (CD_BITS_PER_SAMPLE / 8)
        let blockAlign = CD_CHANNELS * (CD_BITS_PER_SAMPLE / 8)

        header.copyBytes(from: BinaryPrimitives.encodeAscii("RIFF"), sourceOffset: 0, destOffset: 0, length: 4)
        BinaryPrimitives.putU32LE(buf: &header, offset: 4, value: riffSize)
        header.copyBytes(from: BinaryPrimitives.encodeAscii("WAVE"), sourceOffset: 0, destOffset: 8, length: 4)
        header.copyBytes(from: BinaryPrimitives.encodeAscii("fmt "), sourceOffset: 0, destOffset: 12, length: 4)
        BinaryPrimitives.putU32LE(buf: &header, offset: 16, value: 16) // PCM fmt chunk size
        BinaryPrimitives.putU16LE(buf: &header, offset: 20, value: 1) // AudioFormat = 1 (PCM)
        BinaryPrimitives.putU16LE(buf: &header, offset: 22, value: CD_CHANNELS)
        BinaryPrimitives.putU32LE(buf: &header, offset: 24, value: CD_SAMPLE_RATE)
        BinaryPrimitives.putU32LE(buf: &header, offset: 28, value: byteRate)
        BinaryPrimitives.putU16LE(buf: &header, offset: 32, value: blockAlign)
        BinaryPrimitives.putU16LE(buf: &header, offset: 34, value: CD_BITS_PER_SAMPLE)
        header.copyBytes(from: BinaryPrimitives.encodeAscii("data"), sourceOffset: 0, destOffset: 36, length: 4)
        BinaryPrimitives.putU32LE(buf: &header, offset: 40, value: dataSize)
        return header
    }

    // MARK: - Decoding pipeline

    private static func decodeSourceToCdDaPcmStream(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        filename: String,
        output: OutputByteStream,
        padToCdDaSector: Bool,
        onBytesWritten: ((Int) -> Void)?
    ) async throws -> Int {
        var probe = [UInt8]()
        do {
            let probeStream = try streamResolver.openStream(source: source)
            defer { probeStream.close() }
            probe = try probeStream.readFully(count: 16)
        }
        let magic4 = probe.count >= 4 ? BinaryPrimitives.decodeAscii(probe, offset: 0, length: 4) : ""
        let sub4 = probe.count >= 12 ? BinaryPrimitives.decodeAscii(probe, offset: 8, length: 4) : ""

        let sectorTailStream = SectorTrackingOutputStream(
            delegate: output,
            sectorSize: CD_SECTOR_SIZE,
            onBytesWritten: onBytesWritten
        )

        var decodedViaDirectParser = false
        if magic4 == "RIFF" && sub4 == "WAVE" {
            decodedViaDirectParser = try await tryDecodePcmWav(
                streamResolver: streamResolver,
                source: source,
                out: sectorTailStream
            )
        } else if magic4 == "FORM" && (sub4 == "AIFF" || sub4 == "AIFC") {
            decodedViaDirectParser = try await tryDecodeAiff(
                streamResolver: streamResolver,
                source: source,
                isAifc: sub4 == "AIFC",
                out: sectorTailStream
            )
        }

        if !decodedViaDirectParser {
            try await decodeViaAVFoundation(
                streamResolver: streamResolver,
                source: source,
                filename: filename,
                out: sectorTailStream
            )
        }

        if padToCdDaSector {
            try sectorTailStream.padToSectorBoundary()
        }
        try sectorTailStream.flush()
        return sectorTailStream.totalWrittenBytes
    }

    private static func tryDecodePcmWav(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        out: OutputByteStream
    ) async throws -> Bool {
        let ins = try streamResolver.openStream(source: source)
        defer { ins.close() }

        guard let riffHeader = try readExactOrNull(ins, 12) else { return false }
        if BinaryPrimitives.decodeAscii(riffHeader, offset: 0, length: 4) != "RIFF" ||
            BinaryPrimitives.decodeAscii(riffHeader, offset: 8, length: 4) != "WAVE" {
            return false
        }

        var audioFormat = 0
        var channels = 0
        var sampleRate = 0
        var bitsPerSample = 0
        var fmtFound = false

        while true {
            try Task.checkCancellation()
            guard let chunkHdr = try readExactOrNull(ins, 8) else { return false }
            let chunkId = BinaryPrimitives.decodeAscii(chunkHdr, offset: 0, length: 4)
            let chunkSize = BinaryPrimitives.getU32LE(buf: chunkHdr, offset: 4)

            switch chunkId {
            case "fmt ":
                guard let fmtBytes = try readExactOrNull(ins, chunkSize.coerceIn(16, 4096)) else { return false }
                audioFormat = BinaryPrimitives.getU16LE(buf: fmtBytes, offset: 0)
                channels = BinaryPrimitives.getU16LE(buf: fmtBytes, offset: 2)
                sampleRate = BinaryPrimitives.getU32LE(buf: fmtBytes, offset: 4)
                bitsPerSample = BinaryPrimitives.getU16LE(buf: fmtBytes, offset: 14)
                if audioFormat == 0xFFFE && fmtBytes.count >= 26 {
                    audioFormat = BinaryPrimitives.getU16LE(buf: fmtBytes, offset: 24)
                }
                if (chunkSize & 1) != 0 { try skipExact(ins, 1) }
                fmtFound = true

            case "data":
                if !fmtFound { return false }
                let validBits = bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32
                let isPcm = audioFormat == 1 && validBits
                let isFloat = audioFormat == 3 && bitsPerSample == 32
                if (!isPcm && !isFloat) || channels <= 0 || sampleRate <= 0 {
                    return false // Hand off ADPCM / compressed WAV to AVFoundation
                }
                try await resamplePcmStream(
                    input: ins,
                    meta: AudioPcmStreamMeta(
                        sampleRate: sampleRate,
                        channels: channels,
                        bitsPerSample: bitsPerSample,
                        isBigEndian: false,
                        isFloat: isFloat,
                        dataLengthBytes: chunkSize
                    ),
                    out: out
                )
                return true

            default:
                let toSkip = chunkSize + (chunkSize & 1)
                try skipExact(ins, toSkip)
            }
        }
    }

    private static func tryDecodeAiff(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        isAifc: Bool,
        out: OutputByteStream
    ) async throws -> Bool {
        let ins = try streamResolver.openStream(source: source)
        defer { ins.close() }

        guard let formHdr = try readExactOrNull(ins, 12) else { return false }
        if BinaryPrimitives.decodeAscii(formHdr, offset: 0, length: 4) != "FORM" { return false }
        let formType = BinaryPrimitives.decodeAscii(formHdr, offset: 8, length: 4)
        if formType != "AIFF" && formType != "AIFC" { return false }

        var channels = 0
        var sampleRate = 0
        var bitsPerSample = 0
        var bigEndian = true
        var isFloat = false
        var commFound = false

        while true {
            try Task.checkCancellation()
            guard let chunkHdr = try readExactOrNull(ins, 8) else { return false }
            let chunkId = BinaryPrimitives.decodeAscii(chunkHdr, offset: 0, length: 4)
            let chunkSize = getU32BE(chunkHdr, 4)

            switch chunkId {
            case "COMM":
                let sizeInt = chunkSize.coerceIn(18, 4096)
                guard let comm = try readExactOrNull(ins, sizeInt) else { return false }
                channels = getU16BE(comm, 0)
                bitsPerSample = getU16BE(comm, 6)
                sampleRate = roundToIntSafely(decodeIeee80Extended(comm, 8))
                if isAifc && comm.count >= 22 {
                    let compression = BinaryPrimitives.decodeAscii(comm, offset: 18, length: 4)
                    switch compression {
                    case "NONE":
                        bigEndian = true
                        isFloat = false
                    case "sowt":
                        bigEndian = false
                        isFloat = false
                    case "fl32", "FL32":
                        bigEndian = true
                        isFloat = true
                    default:
                        return false // Compressed AIFC -> hand off to AVFoundation
                    }
                }
                if (chunkSize & 1) != 0 { try skipExact(ins, 1) }
                commFound = true

            case "SSND":
                if !commFound || channels <= 0 || sampleRate <= 0 { return false }
                guard let ssndHdr = try readExactOrNull(ins, 8) else { return false }
                let dataOffset = getU32BE(ssndHdr, 0)
                if dataOffset > 0 { try skipExact(ins, dataOffset) }
                let payloadBytes = (chunkSize - 8 - dataOffset).coerceAtLeast(0)
                let validBits = bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32
                if !validBits { return false }
                try await resamplePcmStream(
                    input: ins,
                    meta: AudioPcmStreamMeta(
                        sampleRate: sampleRate,
                        channels: channels,
                        bitsPerSample: bitsPerSample,
                        isBigEndian: bigEndian,
                        isFloat: isFloat,
                        dataLengthBytes: payloadBytes
                    ),
                    out: out
                )
                return true

            default:
                let toSkip = chunkSize + (chunkSize & 1)
                try skipExact(ins, toSkip)
            }
        }
    }

    private static func resamplePcmStream(
        input: InputByteStream,
        meta: AudioPcmStreamMeta,
        out: OutputByteStream
    ) async throws {
        let bytesPerSample = meta.bitsPerSample / 8
        let frameSize = bytesPerSample * meta.channels
        if frameSize <= 0 { return }

        // Fast pass-through if already 44,100 Hz 16-bit LE Stereo PCM
        if meta.sampleRate == CD_SAMPLE_RATE && meta.channels == 2 && meta.bitsPerSample == 16 && !meta.isBigEndian && !meta.isFloat {
            var remaining = meta.dataLengthBytes
            while remaining > 0 {
                try Task.checkCancellation()
                let toRead = min(64 * 1024, remaining)
                let chunk = try input.read(maxLength: toRead)
                let n = chunk.count
                if n <= 0 { break }
                let aligned = n - (n % 4)
                if aligned > 0 {
                    try out.write(chunk, offset: 0, length: aligned)
                }
                remaining -= n
            }
            return
        }

        let resampler = AudioCdStreamingStereoResampler(srcRate: meta.sampleRate, dstRate: CD_SAMPLE_RATE, out: out)
        let rawBufSize = frameSize * 2048
        var remaining = meta.dataLengthBytes
        while remaining > 0 {
            try Task.checkCancellation()
            let maxBytes = min(rawBufSize, remaining)
            let rawBuf = try readUpToFrameMultiple(input, maxBytes, frameSize)
            let n = rawBuf.count
            if n < frameSize { break }
            remaining -= n
            let frameCount = n / frameSize
            for f in 0..<frameCount {
                let base = f * frameSize
                var leftSum: Float = 0
                var rightSum: Float = 0
                if meta.channels == 1 {
                    let s = readNormalizedSample(rawBuf, base, meta)
                    leftSum = s
                    rightSum = s
                } else {
                    leftSum = readNormalizedSample(rawBuf, base, meta)
                    rightSum = readNormalizedSample(rawBuf, base + bytesPerSample, meta)
                    if meta.channels > 2 {
                        for c in 2..<meta.channels {
                            let extra = readNormalizedSample(rawBuf, base + c * bytesPerSample, meta) * 0.5
                            leftSum += extra
                            rightSum += extra
                        }
                    }
                }
                try resampler.pushInputFrame(curL: leftSum.coerceIn(-1, 1), curR: rightSum.coerceIn(-1, 1))
            }
        }
        try resampler.finish()
    }

    private static func readNormalizedSample(_ buf: [UInt8], _ offset: Int, _ meta: AudioPcmStreamMeta) -> Float {
        if meta.isFloat && meta.bitsPerSample == 32 {
            let bits = meta.isBigEndian ? getU32BE(buf, offset) : BinaryPrimitives.getU32LE(buf: buf, offset: offset)
            return Float(bitPattern: UInt32(truncatingIfNeeded: bits)).coerceIn(-1, 1)
        }
        switch meta.bitsPerSample {
        case 8:
            if meta.isBigEndian {
                // AIFF 8-bit PCM is signed
                return Float(Int(Int8(bitPattern: buf[offset]))) / 128.0
            } else {
                // WAV 8-bit PCM is unsigned 0..255
                return Float(Int(buf[offset]) - 128) / 128.0
            }
        case 16:
            let raw: Int
            if meta.isBigEndian {
                raw = (Int(buf[offset]) << 8) | Int(buf[offset + 1])
            } else {
                raw = (Int(buf[offset + 1]) << 8) | Int(buf[offset])
            }
            let v = Int(Int16(truncatingIfNeeded: raw))
            return Float(v) / 32768.0
        case 24:
            let raw: Int
            if meta.isBigEndian {
                raw = (Int(Int8(bitPattern: buf[offset])) << 16) | (Int(buf[offset + 1]) << 8) | Int(buf[offset + 2])
            } else {
                raw = (Int(Int8(bitPattern: buf[offset + 2])) << 16) | (Int(buf[offset + 1]) << 8) | Int(buf[offset])
            }
            return Float(raw) / 8388608.0
        case 32:
            let unsigned = meta.isBigEndian ? getU32BE(buf, offset) : BinaryPrimitives.getU32LE(buf: buf, offset: offset)
            let raw = Int(Int32(truncatingIfNeeded: unsigned))
            return Float(raw) / 2147483648.0
        default:
            return 0
        }
    }

    // MARK: - AVFoundation fallback (replaces Android MediaExtractor / MediaCodec)

    private static func decodeViaAVFoundation(
        streamResolver: ContentStreamResolver,
        source: FileContentSource,
        filename: String,
        out: OutputByteStream
    ) async throws {
        var tempInputURL: URL? = nil
        var scopedURL: URL? = nil
        defer {
            if let temp = tempInputURL { try? FileManager.default.removeItem(at: temp) }
            if let scoped = scopedURL { scoped.stopAccessingSecurityScopedResource() }
        }

        let mediaURL: URL
        switch source {
        case .externalFile(let url, _, _):
            if url.startAccessingSecurityScopedResource() { scopedURL = url }
            mediaURL = url
        case .localFile(let path, _):
            mediaURL = URL(fileURLWithPath: path)
        default:
            let ext = filename.substringAfterLast(".", missingDelimiterValue: "tmp")
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("discforge_src_\(UUID().uuidString).\(ext)")
            tempInputURL = temp
            let ins = try streamResolver.openStream(source: source)
            defer { ins.close() }
            let fos = try FileOutputByteStream(url: temp)
            do {
                while true {
                    try Task.checkCancellation()
                    let chunk = try ins.read(maxLength: 64 * 1024)
                    if chunk.isEmpty { break }
                    try fos.write(chunk)
                }
                try fos.close()
            } catch {
                try? fos.close()
                throw error
            }
            mediaURL = temp
        }

        let asset = AVURLAsset(url: mediaURL)
        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw DiscForgeError.io("Audio decode failed for '\(filename)': \(error.friendlyMessage)")
        }
        guard let audioTrack = audioTracks.first else {
            throw DiscForgeError.io("No audio track found in '\(filename)'")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw DiscForgeError.io("Audio decode failed for '\(filename)': \(error.friendlyMessage)")
        }

        // Linear PCM, 16-bit little-endian, interleaved stereo at 44.1 kHz: AVFoundation resamples/downmixes for us.
        let outputSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: CD_SAMPLE_RATE,
            AVNumberOfChannelsKey: CD_CHANNELS,
            AVLinearPCMBitDepthKey: CD_BITS_PER_SAMPLE,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        if !reader.canAdd(trackOutput) {
            throw DiscForgeError.io("Audio decode failed for '\(filename)': unsupported audio track")
        }
        reader.add(trackOutput)
        if !reader.startReading() {
            let reason = reader.error?.localizedDescription ?? "unable to start decoding"
            throw DiscForgeError.io("Audio decode failed for '\(filename)': \(reason)")
        }

        var pending = [UInt8]()
        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            if length <= 0 { continue }
            var bytes = [UInt8](repeating: 0, count: length)
            let status = bytes.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return kCMBlockBufferStructureAllocationFailedErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            if status != kCMBlockBufferNoErr { continue }
            pending.append(contentsOf: bytes)
            let aligned = pending.count - (pending.count % CD_BYTES_PER_FRAME)
            if aligned > 0 {
                if aligned == pending.count {
                    try out.write(pending)
                    pending.removeAll(keepingCapacity: true)
                } else {
                    try out.write(Array(pending[0..<aligned]))
                    pending.removeFirst(aligned)
                }
            }
        }

        if reader.status == .failed {
            let reason = reader.error?.localizedDescription ?? "unknown error"
            throw DiscForgeError.io("Audio decode failed for '\(filename)': \(reason)")
        }
    }

    // MARK: - Small byte helpers

    private static func readExactOrNull(_ ins: InputByteStream, _ count: Int) throws -> [UInt8]? {
        if count <= 0 { return [] }
        var buf = [UInt8]()
        buf.reserveCapacity(count)
        while buf.count < count {
            let chunk = try ins.read(maxLength: count - buf.count)
            if chunk.isEmpty { return nil }
            buf.append(contentsOf: chunk)
        }
        return buf
    }

    private static func readUpToFrameMultiple(_ ins: InputByteStream, _ maxBytes: Int, _ frameSize: Int) throws -> [UInt8] {
        let target = maxBytes - (maxBytes % frameSize)
        if target <= 0 { return [] }
        var buf = [UInt8]()
        buf.reserveCapacity(target)
        while buf.count < target {
            let chunk = try ins.read(maxLength: target - buf.count)
            if chunk.isEmpty { break }
            buf.append(contentsOf: chunk)
        }
        let usable = buf.count - (buf.count % frameSize)
        if usable < buf.count { buf.removeLast(buf.count - usable) }
        return buf
    }

    private static func skipExact(_ ins: InputByteStream, _ bytes: Int) throws {
        var rem = bytes
        while rem > 0 {
            let chunk = try ins.read(maxLength: min(4096, rem))
            if chunk.isEmpty { break }
            rem -= chunk.count
        }
    }

    private static func getU16BE(_ buf: [UInt8], _ offset: Int) -> Int {
        return (Int(buf[offset]) << 8) | Int(buf[offset + 1])
    }

    private static func getU32BE(_ buf: [UInt8], _ offset: Int) -> Int {
        return (Int(buf[offset]) << 24)
            | (Int(buf[offset + 1]) << 16)
            | (Int(buf[offset + 2]) << 8)
            | Int(buf[offset + 3])
    }

    private static func roundToIntSafely(_ value: Double) -> Int {
        if !value.isFinite { return 0 }
        let clamped = min(max(value, -2_147_483_648.0), 2_147_483_647.0)
        return Int((clamped + 0.5).rounded(.down))
    }

    private static func decodeIeee80Extended(_ buf: [UInt8], _ offset: Int) -> Double {
        let expon = ((Int(buf[offset]) & 0x7F) << 8) | Int(buf[offset + 1])
        var hiMant = 0
        for i in 0..<4 {
            hiMant = (hiMant << 8) | Int(buf[offset + 2 + i])
        }
        var loMant = 0
        for i in 0..<4 {
            loMant = (loMant << 8) | Int(buf[offset + 6 + i])
        }
        if expon == 0 && hiMant == 0 && loMant == 0 { return 0.0 }
        let e = expon - 16383
        let value = Double(hiMant) * pow(2.0, Double(e - 31)) + Double(loMant) * pow(2.0, Double(e - 63))
        return (Int(buf[offset]) & 0x80) != 0 ? -value : value
    }
}

// MARK: - Resampler and sector tracking (file private)

private final class AudioCdStreamingStereoResampler {
    private let srcRate: Int
    private let dstRate: Int
    private let out: OutputByteStream
    private let step: Double
    private var srcPos = 0.0
    private var havePrev = false
    private var prevL: Float = 0
    private var prevR: Float = 0
    private var totalInputFrames = 0
    private var chunkBuf = [UInt8]()
    private let chunkCapacity = 8192

    init(srcRate: Int, dstRate: Int, out: OutputByteStream) {
        self.srcRate = srcRate
        self.dstRate = dstRate
        self.out = out
        self.step = Double(max(srcRate, 1)) / Double(max(dstRate, 1))
        chunkBuf.reserveCapacity(chunkCapacity)
    }

    func pushInputFrame(curL: Float, curR: Float) throws {
        if !havePrev {
            prevL = curL
            prevR = curR
            havePrev = true
            try emitFrame(l: curL, r: curR)
            srcPos += step
            totalInputFrames = 1
            return
        }

        if srcRate == dstRate {
            try emitFrame(l: curL, r: curR)
            prevL = curL
            prevR = curR
            totalInputFrames += 1
            return
        }

        let curIdx = Double(totalInputFrames)
        while srcPos <= curIdx {
            let frac = Float((srcPos - (curIdx - 1.0)).coerceIn(0.0, 1.0))
            let l = prevL + (curL - prevL) * frac
            let r = prevR + (curR - prevR) * frac
            try emitFrame(l: l, r: r)
            srcPos += step
        }
        prevL = curL
        prevR = curR
        totalInputFrames += 1
    }

    func finish() throws {
        try flushChunk()
    }

    private func toSample(_ value: Float) -> Int {
        if !value.isFinite { return 0 }
        let scaled = Double(value) * 32767.0
        let rounded = Int((scaled + 0.5).rounded(.down))
        return rounded.coerceIn(-32768, 32767)
    }

    private func emitFrame(l: Float, r: Float) throws {
        let sL = toSample(l)
        let sR = toSample(r)
        if chunkBuf.count + 4 > chunkCapacity { try flushChunk() }
        chunkBuf.append(UInt8(truncatingIfNeeded: sL & 0xFF))
        chunkBuf.append(UInt8(truncatingIfNeeded: (sL >> 8) & 0xFF))
        chunkBuf.append(UInt8(truncatingIfNeeded: sR & 0xFF))
        chunkBuf.append(UInt8(truncatingIfNeeded: (sR >> 8) & 0xFF))
    }

    private func flushChunk() throws {
        if !chunkBuf.isEmpty {
            try out.write(chunkBuf)
            chunkBuf.removeAll(keepingCapacity: true)
        }
    }
}

private final class SectorTrackingOutputStream: OutputByteStream {
    private let delegate: OutputByteStream
    private let sectorSize: Int
    private let onBytesWritten: ((Int) -> Void)?
    private(set) var totalWrittenBytes = 0

    init(delegate: OutputByteStream, sectorSize: Int, onBytesWritten: ((Int) -> Void)?) {
        self.delegate = delegate
        self.sectorSize = sectorSize
        self.onBytesWritten = onBytesWritten
    }

    func write(_ bytes: [UInt8]) throws {
        try write(bytes, offset: 0, length: bytes.count)
    }

    func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
        if length <= 0 { return }
        try delegate.write(bytes, offset: offset, length: length)
        totalWrittenBytes += length
        onBytesWritten?(totalWrittenBytes)
    }

    func padToSectorBoundary() throws {
        let rem = totalWrittenBytes % sectorSize
        if rem != 0 {
            let pad = [UInt8](repeating: 0, count: sectorSize - rem)
            try write(pad, offset: 0, length: pad.count)
        }
    }

    func flush() throws {
        try delegate.flush()
    }

    func close() throws {
        try delegate.flush()
    }
}
