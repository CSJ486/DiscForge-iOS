import Foundation

/// Multi-BIN CUE sheet handling, folder auto-matching and CD-DA preview for the ISO explorer.
extension DiscForgeViewModel {

    // MARK: - CUE open / BIN attach

    func openCueSheetInternal(url: URL, cueName: String) async throws {
        let cueText: String = try await Task.detached {
            let stream = try FileInputByteStream(url: url)
            defer { stream.close() }
            let data = try stream.readAll()
            return String(decoding: data, as: UTF8.self)
        }.value

        let parsedHint = AudioCdEngine.parseCueSheetMultiBin(cueText: cueText, attachedBinsByKey: [:])
        pendingCueText = cueText
        pendingCueFilename = cueName
        attachedCueBinUrls.removeAll()

        // Reuse an already-opened standalone .BIN if it matches one of the CUE's BIN entries.
        var existingBin: ImageInspectionResult? = nil
        if let cur = inspectedImage, !cur.uriString.isBlank {
            let isBin = cur.imageFormat.lowercased().contains("bin") || cur.sectorSize == 2352
            if isBin && cur.cueSheetSource == nil {
                let nameMatches = parsedHint.fileNames.contains { expected in
                    cur.filename.equalsIgnoreCase(expected)
                        || cur.filename.substringBeforeLast(".").equalsIgnoreCase(expected.substringBeforeLast("."))
                }
                let stemMatches = parsedHint.fileNames.isEmpty
                    && cur.filename.substringBeforeLast(".").equalsIgnoreCase(cueName.substringBeforeLast("."))
                if nameMatches || stemMatches { existingBin = cur }
            }
        }
        if let bin = existingBin, let existingURL = URL(string: bin.uriString) {
            let matchedIdx = parsedHint.fileNames.firstIndex(where: { expected in
                bin.filename.equalsIgnoreCase(expected)
                    || bin.filename.substringBeforeLast(".").equalsIgnoreCase(expected.substringBeforeLast("."))
            }) ?? 0
            attachedCueBinUrls[bin.filename.lowercased()] = (bin.filename, existingURL)
            attachedCueBinUrls["file_idx:\(matchedIdx)"] = (bin.filename, existingURL)
            if matchedIdx < parsedHint.fileNames.count {
                attachedCueBinUrls[parsedHint.fileNames[matchedIdx].lowercased()] = (bin.filename, existingURL)
            }
        }

        let (result, newPrimary) = try await inspectCueWithAttachedBinsInternal(cueName: cueName, cueText: cueText)
        activeSectorSource?.close()
        activeSectorSource = newPrimary
        inspectedImage = result
        let linkedCount = result.cueFileTracks.filter { $0.isAttached }.count
        let totalTracks = max(result.cueFileTracks.count, result.audioTracks.count)
        let distinctFiles = Set(result.cueFileTracks.map { $0.fileIndex }).count
        let binFileCount = max(max(distinctFiles, parsedHint.fileCount), 1)
        if let bin = existingBin, result.cueFileTracks.allSatisfy({ $0.isAttached }) {
            explorerStatus = "Loaded \(cueName) linked to \(bin.filename)"
        } else if linkedCount > 0 {
            explorerStatus = "Parsed \(cueName) (\(linkedCount)/\(totalTracks) track(s) linked across \(binFileCount) .BIN file(s))."
        } else {
            explorerStatus = "Parsed \(cueName) (\(binFileCount) .BIN file(s), \(totalTracks) track(s)). Tap 'Locate .BIN' or 'Select Folder'."
        }
    }

    func inspectCueWithAttachedBinsInternal(
        cueName: String,
        cueText: String
    ) async throws -> (ImageInspectionResult, RandomAccessSectorSource?) {
        let parsedHint = AudioCdEngine.parseCueSheetMultiBin(cueText: cueText, attachedBinsByKey: [:])
        let reader = imageReader
        var distinct = [String: IsoImageReader.AttachedBinSource]()
        var distinctOrder = [String]()
        var byKey = [String: IsoImageReader.AttachedBinSource]()
        var keepOpen: RandomAccessSectorSource? = nil
        var succeeded = false
        defer {
            for key in distinctOrder {
                guard let attached = distinct[key] else { continue }
                if !(succeeded && attached.source === keepOpen) {
                    attached.source.close()
                }
            }
        }

        for (key, pair) in attachedCueBinUrls.sorted(by: { $0.key < $1.key }) {
            let binName = pair.0
            let url = pair.1
            let uriKey = url.absoluteString
            let attached: IsoImageReader.AttachedBinSource
            if let existing = distinct[uriKey] {
                attached = existing
            } else {
                ScopedAccessRegistry.shared.retain(url)
                let src: RandomAccessSectorSource = try await Task.detached {
                    try reader.openPickedFile(url: url)
                }.value
                attached = IsoImageReader.AttachedBinSource(filename: binName, uriString: uriKey, source: src)
                distinct[uriKey] = attached
                distinctOrder.append(uriKey)
            }
            byKey[key.lowercased()] = attached
        }

        let dataFileIdx = parsedHint.allFileTracks.first(where: { !$0.isAudio })?.fileIndex ?? 0
        var primary: IsoImageReader.AttachedBinSource? = byKey["file_idx:\(dataFileIdx)"]
        if primary == nil, dataFileIdx < parsedHint.fileNames.count {
            primary = byKey[parsedHint.fileNames[dataFileIdx].lowercased()]
        }
        if primary == nil, let firstKey = distinctOrder.first {
            primary = distinct[firstKey]
        }
        keepOpen = primary?.source

        let fallback: IsoImageReader.AttachedBinSource? = parsedHint.fileCount <= 1
            ? distinctOrder.first.flatMap { distinct[$0] }
            : nil
        let result = try await reader.inspectCueSheetWithBins(
            cueFilename: cueName,
            cueText: cueText,
            attachedSourcesByKey: byKey,
            primaryBinHint: primary?.filename ?? (parsedHint.binFilename ?? ""),
            fallbackSingleBin: fallback
        )
        succeeded = true
        return (result, keepOpen)
    }

    func extractTrackToken(_ name: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "(?:track[\\s_-]*|t)(\\d{1,2})", options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: name) else { return nil }
        return Int(name[r])
    }

    func bindBinUrlIntoCueMap(
        binName: String,
        binURL: URL,
        parsedHint: AudioCdEngine.ParsedCueSheet,
        explicitFileIndex: Int?,
        explicitExpectedFilename: String?
    ) {
        let pair = (binName, binURL)
        attachedCueBinUrls[binName.lowercased()] = pair
        if let fileIdx = explicitFileIndex {
            attachedCueBinUrls["file_idx:\(fileIdx)"] = pair
            if let expected = explicitExpectedFilename, !expected.isBlank {
                attachedCueBinUrls[expected.lowercased()] = pair
            }
            if fileIdx >= 0 && fileIdx < parsedHint.fileNames.count {
                attachedCueBinUrls[parsedHint.fileNames[fileIdx].lowercased()] = pair
            }
            return
        }

        var matched = false
        for (idx, expected) in parsedHint.fileNames.enumerated() {
            if expected.equalsIgnoreCase(binName)
                || expected.substringBeforeLast(".").equalsIgnoreCase(binName.substringBeforeLast(".")) {
                attachedCueBinUrls["file_idx:\(idx)"] = pair
                attachedCueBinUrls[expected.lowercased()] = pair
                matched = true
            }
        }
        if matched { return }

        // Redump style "(Track XX)" naming.
        if let pickedTrackNum = extractTrackToken(binName),
           let tr = parsedHint.allFileTracks.first(where: { $0.trackNumber == pickedTrackNum }) {
            attachedCueBinUrls["file_idx:\(tr.fileIndex)"] = pair
            attachedCueBinUrls[tr.binFilename.lowercased()] = pair
            matched = true
        }
        if !matched && parsedHint.fileCount <= 1 {
            attachedCueBinUrls["file_idx:0"] = pair
            if let name = parsedHint.binFilename {
                attachedCueBinUrls[name.lowercased()] = pair
            }
        }
    }

    func locateAudioBinForExplorer(_ binURL: URL) {
        locateAudioBinsForExplorer([binURL])
    }

    func locateAudioBinsForExplorer(
        _ binURLs: [URL],
        targetFileIndex: Int? = nil,
        targetExpectedFilename: String? = nil
    ) {
        if binURLs.isEmpty { return }
        stopAudioTrackPreview()
        Task {
            isInspecting = true
            processingMessage = "Processing..... Linking \(binURLs.count) .BIN file(s)..."
            do {
                var resolved = [(String, URL)]()
                for url in binURLs {
                    ScopedAccessRegistry.shared.retain(url)
                    let name = PickedFileInfo.describe(url).name
                    resolved.append((name.isBlank ? "disc_image.bin" : name, url))
                }
                let cueText = pendingCueText ?? inspectedImage?.cueSheetSource
                var cueName = pendingCueFilename
                if cueName == nil, let name = inspectedImage?.filename, name.lowercased().hasSuffix(".cue") {
                    cueName = name
                }
                let effectiveCueName = cueName ?? resolved[0].0

                if let cueText = cueText, !cueText.isBlank {
                    pendingCueText = cueText
                    pendingCueFilename = effectiveCueName
                    let parsedHint = AudioCdEngine.parseCueSheetMultiBin(cueText: cueText, attachedBinsByKey: [:])
                    for (name, url) in resolved {
                        bindBinUrlIntoCueMap(
                            binName: name,
                            binURL: url,
                            parsedHint: parsedHint,
                            explicitFileIndex: resolved.count == 1 ? targetFileIndex : nil,
                            explicitExpectedFilename: resolved.count == 1 ? targetExpectedFilename : nil
                        )
                    }
                    let (result, newPrimary) = try await inspectCueWithAttachedBinsInternal(cueName: effectiveCueName, cueText: cueText)
                    activeSectorSource?.close()
                    activeSectorSource = newPrimary
                    inspectedImage = result
                    let linked = result.cueFileTracks.filter { $0.isAttached }.count
                    let totalTracks = max(result.cueFileTracks.count, result.audioTracks.count)
                    let readyAudio = result.audioTracks.filter { !$0.binUriString.isBlank }.count
                    explorerStatus = "Linked \(linked)/\(totalTracks) track(s) (\(readyAudio)/\(result.audioTracks.count) audio track(s) ready)"
                } else {
                    let (binName, firstURL) = resolved[0]
                    let reader = imageReader
                    let source: RandomAccessSectorSource = try await Task.detached {
                        try reader.openPickedFile(url: firstURL)
                    }.value
                    let result = try await reader.inspectImage(source: source, filename: binName, uriString: firstURL.absoluteString)
                    activeSectorSource?.close()
                    activeSectorSource = source
                    inspectedImage = result
                    explorerStatus = "Linked \(binName) (\(result.audioTracks.count) audio track(s) ready)"
                }
            } catch {
                explorerStatus = "Failed to open .BIN: \(error.friendlyMessage)"
            }
            isInspecting = false
            processingMessage = nil
        }
    }

    func locateAudioBinsFromFolder(_ folderURL: URL) {
        stopAudioTrackPreview()
        Task {
            isInspecting = true
            processingMessage = "Processing..... Scanning folder for matching .BIN files..."
            ScopedAccessRegistry.shared.retain(folderURL)
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
                let children = urls.map { ($0.lastPathComponent, $0) }

                var cueText = pendingCueText ?? inspectedImage?.cueSheetSource
                var cueName = pendingCueFilename
                if cueName == nil, let name = inspectedImage?.filename, name.lowercased().hasSuffix(".cue") {
                    cueName = name
                }
                if cueText == nil || cueText!.isBlank {
                    if let cueEntry = children.first(where: { $0.0.lowercased().hasSuffix(".cue") }) {
                        cueName = cueEntry.0
                        let entryURL = cueEntry.1
                        cueText = try await Task.detached {
                            let stream = try FileInputByteStream(url: entryURL)
                            defer { stream.close() }
                            return String(decoding: try stream.readAll(), as: UTF8.self)
                        }.value
                        pendingCueText = cueText
                        pendingCueFilename = cueName
                        attachedCueBinUrls.removeAll()
                    }
                }
                guard let text = cueText, !text.isBlank, let name = cueName, !name.isBlank else {
                    explorerStatus = "No .CUE sheet loaded or found in that folder."
                    isInspecting = false
                    processingMessage = nil
                    return
                }

                let parsedHint = AudioCdEngine.parseCueSheetMultiBin(cueText: text, attachedBinsByKey: [:])
                var matchedFiles = 0
                for (fileIdx, expectedName) in parsedHint.fileNames.enumerated() {
                    let lowerExpected = expectedName.lowercased()
                    let stem = expectedName.substringBeforeLast(".").lowercased()
                    let trackNum = extractTrackToken(expectedName)
                    var matchedPair = children.first(where: { $0.0.lowercased() == lowerExpected })
                    if matchedPair == nil {
                        matchedPair = children.first(where: {
                            $0.0.lowercased().hasSuffix(".bin") && $0.0.substringBeforeLast(".").lowercased() == stem
                        })
                    }
                    if matchedPair == nil, let tn = trackNum {
                        matchedPair = children.first(where: {
                            $0.0.lowercased().hasSuffix(".bin") && extractTrackToken($0.0) == tn
                        })
                    }
                    if let pair = matchedPair {
                        bindBinUrlIntoCueMap(
                            binName: pair.0,
                            binURL: pair.1,
                            parsedHint: parsedHint,
                            explicitFileIndex: fileIdx,
                            explicitExpectedFilename: expectedName
                        )
                        matchedFiles += 1
                    }
                }

                let (result, newPrimary) = try await inspectCueWithAttachedBinsInternal(cueName: name, cueText: text)
                activeSectorSource?.close()
                activeSectorSource = newPrimary
                inspectedImage = result
                let linked = result.cueFileTracks.filter { $0.isAttached }.count
                let totalTracks = max(result.cueFileTracks.count, result.audioTracks.count)
                explorerStatus = "Auto-matched \(matchedFiles) .BIN file(s): \(linked)/\(totalTracks) track(s) linked"
            } catch {
                explorerStatus = "Auto-match folder failed: \(error.friendlyMessage)"
            }
            isInspecting = false
            processingMessage = nil
        }
    }

    // MARK: - Clear

    func clearExplorerImage() {
        stopAudioTrackPreview()
        activeExplorerTask?.cancel()
        activeExplorerTask = nil
        activeSectorSource?.close()
        activeSectorSource = nil
        pendingCueText = nil
        pendingCueFilename = nil
        attachedCueBinUrls.removeAll()
        inspectedImage = nil
        explorerStatus = nil
        extractionProgress = nil
        explorerTaskProgress = nil
        checksumResult = nil
        isInspecting = false
        isComputingChecksums = false
    }

    // MARK: - CD-DA preview

    func stopAudioTrackPreview() {
        audioPreviewTask?.cancel()
        audioPreviewTask = nil
        audioPreviewPlayer?.stop()
        audioPreviewPlayer = nil
        audioPreviewState = nil
    }

    func toggleAudioTrackPreview(_ track: InspectedAudioTrack) {
        if let current = audioPreviewState, current.trackNumber == track.trackNumber, current.isPlaying {
            stopAudioTrackPreview()
            return
        }
        guard !track.binUriString.isBlank, track.sectorCount > 0, let binURL = URL(string: track.binUriString) else {
            explorerStatus = "Tap 'Locate .BIN' first to preview CD-DA audio."
            return
        }
        stopAudioTrackPreview()
        let totalSectors = track.sectorCount
        let totalMsf = AudioCdEngine.formatCdMsf(sectorOffset: totalSectors)
        let trackNumber = track.trackNumber
        let trackTitle = track.title
        let startSector = track.startSector
        audioPreviewState = AudioPreviewState(
            trackNumber: trackNumber,
            trackTitle: trackTitle,
            currentMsf: "00:00:00",
            totalMsf: totalMsf,
            progress: 0,
            isPlaying: true
        )
        let player = AudioCdPreviewPlayer()
        audioPreviewPlayer = player
        let reader = imageReader
        audioPreviewTask = Task { [weak self] in
            do {
                ScopedAccessRegistry.shared.retain(binURL)
                let src: RandomAccessSectorSource = try await Task.detached {
                    try reader.openPickedFile(url: binURL)
                }.value
                defer { src.close() }
                try player.start()
                let chunkSectors = 16
                let sectorSize = AudioCdEngine.CD_SECTOR_SIZE
                var chunk = [UInt8](repeating: 0, count: chunkSectors * sectorSize)
                var doneSectors = 0
                while doneSectors < totalSectors {
                    try Task.checkCancellation()
                    let count = min(chunkSectors, totalSectors - doneSectors)
                    let wantBytes = count * sectorSize
                    let filePos = (startSector + doneSectors) * sectorSize
                    let read = try src.readRawBytesAt(fileOffset: filePos, dest: &chunk, destOff: 0, length: wantBytes)
                    if read <= 0 { break }
                    try await player.enqueue(pcm: chunk, byteCount: read)
                    doneSectors += count
                    guard let self else { return }
                    self.audioPreviewState = AudioPreviewState(
                        trackNumber: trackNumber,
                        trackTitle: trackTitle,
                        currentMsf: AudioCdEngine.formatCdMsf(sectorOffset: doneSectors),
                        totalMsf: totalMsf,
                        progress: min(max(Double(doneSectors) / Double(totalSectors), 0), 1),
                        isPlaying: true
                    )
                }
                try await player.drain()
            } catch is CancellationError {
                // stopped by the user
            } catch {
                self?.explorerStatus = "Preview error: \(error.friendlyMessage)"
            }
            player.stop()
            if let self, self.audioPreviewPlayer === player {
                self.audioPreviewPlayer = nil
                self.audioPreviewState = nil
            }
        }
    }
}
