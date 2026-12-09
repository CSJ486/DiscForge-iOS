import Foundation

enum CcdCueSheetParser {

    // MARK: - CCD

    static func parseCcd(_ text: String) -> ParsedCueOrCcdSheet {
        var version = "3"
        var sessions = 1
        var tocEntries = 0
        var scrambled = false

        var currentSection = ""
        var trackModes = [Int: Int]()
        var trackIndices = [Int: Int]()

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") { return }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                currentSection = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else { return }
            let key = String(line[line.startIndex..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)

            if currentSection.equalsIgnoreCase("CloneCD") {
                if key.equalsIgnoreCase("Version") { version = value }
            } else if currentSection.equalsIgnoreCase("Disc") {
                if key.equalsIgnoreCase("Sessions") {
                    sessions = Int(value) ?? 1
                } else if key.equalsIgnoreCase("TocEntries") {
                    tocEntries = Int(value) ?? 0
                } else if key.equalsIgnoreCase("DataTracksScrambled") {
                    scrambled = value == "1"
                }
            } else if currentSection.lowercased().hasPrefix("track ") {
                let numText = String(currentSection.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let trackNum = Int(numText) else { return }
                if key.equalsIgnoreCase("MODE") {
                    trackModes[trackNum] = Int(value) ?? 1
                } else if key.equalsIgnoreCase("INDEX 1") {
                    trackIndices[trackNum] = Int(value) ?? 0
                } else if key.equalsIgnoreCase("INDEX 0") && trackIndices[trackNum] == nil {
                    trackIndices[trackNum] = Int(value) ?? 0
                }
            }
        }

        var tracks = [DiscTrackDescriptor]()
        if !trackModes.isEmpty || !trackIndices.isEmpty {
            let ordered = Set(trackModes.keys).union(trackIndices.keys).sorted()
            for (idx, trackNum) in ordered.enumerated() {
                let modeInt = trackModes[trackNum] ?? 1
                let start = trackIndices[trackNum] ?? 0
                var frames = 0
                if idx + 1 < ordered.count, let nextStart = trackIndices[ordered[idx + 1]], nextStart > start {
                    frames = nextStart - start
                }
                let isAudio = modeInt == 0
                let isMode2 = modeInt == 2
                let label: String
                switch modeInt {
                case 0: label = "AUDIO"
                case 2: label = "MODE2_RAW"
                default: label = "MODE1_RAW"
                }
                tracks.append(
                    DiscTrackDescriptor(
                        trackNumber: trackNum,
                        modeLabel: label,
                        sectorSize: 2352,
                        startLba: start,
                        frameCount: frames,
                        controlFlags: isAudio ? 0x10 : 0x14,
                        isAudio: isAudio,
                        isMode2: isMode2
                    )
                )
            }
        } else {
            tracks = [
                DiscTrackDescriptor(trackNumber: 1, modeLabel: "MODE1_RAW", sectorSize: 2352, startLba: 0, isAudio: false, isMode2: false)
            ]
        }

        return ParsedCueOrCcdSheet(
            formatLabel: "CloneCD (.ccd)",
            version: version,
            sessions: sessions,
            tocEntries: tocEntries,
            dataTracksScrambled: scrambled,
            tracks: tracks,
            rawText: text
        )
    }

    // MARK: - CUE

    static func parseCue(_ text: String) -> ParsedCueOrCcdSheet {
        var fileRef: String? = nil
        var tracks = [DiscTrackDescriptor]()
        var currentTrackNum: Int? = nil
        var currentMode = "MODE1/2352"
        var currentSectorSize = 2352
        var currentIndex0: Int? = nil

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.uppercased().hasPrefix("REM") { return }
            let upper = line.uppercased()
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if upper.hasPrefix("FILE ") {
                if let firstQuote = line.firstIndex(of: "\""), let lastQuote = line.lastIndex(of: "\""), lastQuote > firstQuote {
                    fileRef = String(line[line.index(after: firstQuote)..<lastQuote])
                } else {
                    let after = line.substringAfter("FILE ", missingDelimiterValue: "")
                    fileRef = after.substringBeforeLast(" ", missingDelimiterValue: after).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if upper.hasPrefix("TRACK ") {
                currentTrackNum = parts.count > 1 ? Int(parts[1]) : nil
                currentMode = parts.count > 2 ? parts[2].uppercased() : "MODE1/2352"
                let sizeText = currentMode.substringAfter("/", missingDelimiterValue: "")
                currentSectorSize = Int(sizeText) ?? 2352
                currentIndex0 = nil
            } else if upper.hasPrefix("INDEX ") {
                let idxNo = parts.count > 1 ? Int(parts[1]) : nil
                let msf = parts.count > 2 ? parseMsfToLba(parts[2]) : 0
                guard let tNum = currentTrackNum else { return }
                if idxNo == 0 {
                    currentIndex0 = msf
                } else if idxNo == 1 {
                    let isAudio = currentMode.contains("AUDIO")
                    let isMode2 = currentMode.contains("MODE2")
                    var pregap = 0
                    if let i0 = currentIndex0, msf >= i0 { pregap = msf - i0 }
                    let label: String
                    if isAudio { label = "AUDIO" } else if isMode2 { label = "MODE2_RAW" } else { label = "MODE1_RAW" }
                    tracks.append(
                        DiscTrackDescriptor(
                            trackNumber: tNum,
                            modeLabel: label,
                            sectorSize: currentSectorSize,
                            startLba: msf,
                            pregapFrames: pregap,
                            controlFlags: isAudio ? 0x10 : 0x14,
                            isAudio: isAudio,
                            isMode2: isMode2
                        )
                    )
                }
            }
        }

        var resolved = [DiscTrackDescriptor]()
        for (idx, t) in tracks.enumerated() {
            var copy = t
            if idx + 1 < tracks.count, tracks[idx + 1].startLba > t.startLba {
                copy.frameCount = tracks[idx + 1].startLba - t.startLba
            }
            resolved.append(copy)
        }
        if resolved.isEmpty {
            resolved = [DiscTrackDescriptor(trackNumber: 1, modeLabel: "MODE1_RAW", sectorSize: 2352, startLba: 0)]
        }

        return ParsedCueOrCcdSheet(
            formatLabel: "CUE Sheet (.cue)",
            version: "1",
            sessions: 1,
            tocEntries: resolved.count,
            referencedImageFilename: fileRef,
            tracks: resolved,
            rawText: text
        )
    }

    // MARK: - Builders

    private static func lbaToMsfTriple(_ lbaWithPregap: Int) -> (Int, Int, Int) {
        let frames = (lbaWithPregap + 150).coerceAtLeast(0)
        return (frames / (75 * 60), (frames / 75) % 60, frames % 75)
    }

    static func buildCcdDescriptor(tracks: [DiscTrackDescriptor], totalSectors: Int, defaultIsMode2: Bool = false) -> String {
        var effectiveTracks = tracks
        if effectiveTracks.isEmpty {
            effectiveTracks = [
                DiscTrackDescriptor(
                    trackNumber: 1,
                    modeLabel: defaultIsMode2 ? "MODE2_RAW" : "MODE1_RAW",
                    sectorSize: 2352,
                    startLba: 0,
                    frameCount: totalSectors,
                    isAudio: false,
                    isMode2: defaultIsMode2
                )
            ]
        }
        let firstTrack = effectiveTracks[0]
        let lastTrack = effectiveTracks[effectiveTracks.count - 1]
        let tocEntries = 3 + effectiveTracks.count
        let (leadOutM, leadOutS, leadOutF) = lbaToMsfTriple(totalSectors)

        var sb = ""
        func line(_ s: String = "") { sb += s + "\n" }

        line("[CloneCD]")
        line("Version=3")
        line()
        line("[Disc]")
        line("TocEntries=\(tocEntries)")
        line("Sessions=1")
        line("DataTracksScrambled=0")
        line("CDTextLength=0")
        line()
        line("[Session 1]")
        line("PreGapMode=\(firstTrack.isMode2 ? 2 : (firstTrack.isAudio ? 0 : 1))")
        line("PreGapSubC=0")
        line()

        func appendTocEntry(index: Int, point: String, control: String, pMin: Int, pSec: Int, pFrame: Int, plba: Int) {
            line("[Entry \(index)]")
            line("Session=1")
            line("Point=\(point)")
            line("ADR=0x01")
            line("Control=0x\(control)")
            line("TrackNo=0")
            line("AMin=0")
            line("ASec=0")
            line("AFrame=0")
            line("ALBA=-150")
            line("Zero=0")
            line("PMin=\(pMin)")
            line("PSec=\(pSec)")
            line("PFrame=\(pFrame)")
            line("PLBA=\(plba)")
            line()
        }

        appendTocEntry(index: 0, point: "0xa0", control: firstTrack.isAudio ? "00" : "04",
                       pMin: firstTrack.trackNumber, pSec: firstTrack.isMode2 ? 32 : 0, pFrame: 0, plba: 0)
        appendTocEntry(index: 1, point: "0xa1", control: lastTrack.isAudio ? "00" : "04",
                       pMin: lastTrack.trackNumber, pSec: 0, pFrame: 0, plba: 0)
        appendTocEntry(index: 2, point: "0xa2", control: lastTrack.isAudio ? "00" : "04",
                       pMin: leadOutM, pSec: leadOutS, pFrame: leadOutF, plba: totalSectors)

        for (idx, track) in effectiveTracks.enumerated() {
            let (m, s, f) = lbaToMsfTriple(track.startLba)
            appendTocEntry(index: 3 + idx, point: String(format: "0x%02x", track.trackNumber),
                           control: track.isAudio ? "00" : "04", pMin: m, pSec: s, pFrame: f, plba: track.startLba)
        }

        for track in effectiveTracks {
            let modeNum = track.isAudio ? 0 : (track.isMode2 ? 2 : 1)
            line("[TRACK \(track.trackNumber)]")
            line("MODE=\(modeNum)")
            if track.pregapFrames > 0 {
                line("INDEX 0=\((track.startLba - track.pregapFrames).coerceAtLeast(0))")
            }
            line("INDEX 1=\(track.startLba)")
            line()
        }
        return sb
    }

    static func buildCueSheet(primaryFilename: String, tracks: [DiscTrackDescriptor], defaultIsMode2: Bool = false) -> String {
        var effectiveTracks = tracks
        if effectiveTracks.isEmpty {
            effectiveTracks = [
                DiscTrackDescriptor(
                    trackNumber: 1,
                    modeLabel: defaultIsMode2 ? "MODE2_RAW" : "MODE1_RAW",
                    sectorSize: 2352,
                    startLba: 0,
                    isAudio: false,
                    isMode2: defaultIsMode2
                )
            ]
        }
        var sb = "FILE \"\(primaryFilename)\" BINARY\n"
        for track in effectiveTracks {
            let cueMode: String
            if track.isAudio { cueMode = "AUDIO" } else if track.isMode2 { cueMode = "MODE2/2352" } else { cueMode = "MODE1/2352" }
            sb += String(format: "  TRACK %02ld ", track.trackNumber) + cueMode + "\n"
            if track.pregapFrames > 0 {
                let pregapStart = (track.startLba - track.pregapFrames).coerceAtLeast(0)
                sb += "    INDEX 00 \(formatLbaAsMsf(pregapStart))\n"
            }
            sb += "    INDEX 01 \(formatLbaAsMsf(track.startLba))\n"
        }
        return sb
    }

    private static func formatLbaAsMsf(_ lba: Int) -> String {
        let safe = lba.coerceAtLeast(0)
        return String(format: "%02ld:%02ld:%02ld", safe / (75 * 60), (safe / 75) % 60, safe % 75)
    }

    private static func parseMsfToLba(_ msf: String) -> Int {
        let parts = msf.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        if parts.count != 3 { return 0 }
        let m = Int(parts[0]) ?? 0
        let s = Int(parts[1]) ?? 0
        let f = Int(parts[2]) ?? 0
        return (m * 60 + s) * 75 + f
    }
}
