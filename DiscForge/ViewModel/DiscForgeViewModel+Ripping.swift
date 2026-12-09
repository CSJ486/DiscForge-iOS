import Foundation

/// Audio CD ripping: single track, whole disc to a folder (with optional .m3u) and to a STORED .zip.
extension DiscForgeViewModel {

    func ripFileName(for track: InspectedAudioTrack, format: AudioRipFormat) -> String {
        let cleanTitle = track.title.replacingOccurrences(
            of: "[/\\\\:*?\"<>|]",
            with: "_",
            options: .regularExpression
        )
        let title = cleanTitle.isBlank ? String(format: "Track_%02d", track.trackNumber) : cleanTitle
        return String(format: "%02d - ", track.trackNumber) + title + "." + format.fileExtension
    }

    private func pcmBytes(of track: InspectedAudioTrack) -> Int {
        return max(track.sectorCount, 1) * AudioCdEngine.CD_SECTOR_SIZE
    }

    // MARK: - Single track

    func ripSingleAudioTrack(_ track: InspectedAudioTrack, format: AudioRipFormat, folder: URL?) {
        stopAudioTrackPreview()
        guard let binURL = URL(string: track.binUriString), !track.binUriString.isBlank else {
            extractionProgress = "Please tap 'Locate .BIN' first to link the CD-DA .bin image."
            return
        }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "rip_single_\(nowMillis())"
            let trackLabel = String(format: "Track %02d (%@)", track.trackNumber, track.title)
            let trackPcmTotal = pcmBytes(of: track)
            publishExplorerTask(
                title: "Ripping \(trackLabel)",
                detail: "Encoding \(format.label) (0%)...",
                totalItems: 1,
                totalBytes: trackPcmTotal
            )
            beginBackgroundTask(taskId: taskId, title: "Ripping \(trackLabel)", message: "Encoding \(format.label) in background...")
            let destination = OutputLocation.resolve(folder)
            let outName = FileImportHelper.uniqueCopyFilename(
                inDirectory: destination,
                desiredName: ripFileName(for: track, format: format)
            )
            let target = destination.appendingPathComponent(outName)
            let throttle = ProgressThrottle(intervalMs: 60)
            do {
                let albumTitle = inspectedImage?.volumeLabel ?? ""
                ScopedAccessRegistry.shared.retain(binURL)
                let binSource = try imageReader.openPickedFile(url: binURL)
                defer { binSource.close() }
                let out = try FileOutputByteStream(url: target)
                do {
                    try await AudioRipperEncoder.ripTrackToStream(
                        sectorSource: binSource,
                        track: track,
                        format: format,
                        albumTitle: albumTitle,
                        output: out,
                        onProgress: { [weak self] donePcm, totalPcm in
                            let pct = min(max(Int(Double(donePcm) / Double(max(totalPcm, 1)) * 100.0), 0), 100)
                            if throttle.shouldUpdate(force: pct >= 100) {
                                let detail = "\(trackLabel) • \(format.fileExtension.uppercased()) (\(pct)%)"
                                Task { @MainActor in
                                    guard let self else { return }
                                    self.extractionProgress = "Ripping (\(pct)%): \(trackLabel)"
                                    self.publishExplorerTask(
                                        title: "Ripping \(trackLabel)", detail: detail, percent: pct,
                                        completedItems: pct >= 100 ? 1 : 0, totalItems: 1,
                                        bytesProcessed: donePcm, totalBytes: totalPcm
                                    )
                                    self.updateBackgroundTaskProgress(taskId: taskId, detail: detail, progressFloat: Float(pct) / 100)
                                }
                            }
                        }
                    )
                    try Task.checkCancellation()
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
                let writtenBytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                let doneMsg = String(
                    format: "Ripped Track %02d as %@ (%@, 100%%)",
                    track.trackNumber,
                    format.fileExtension.uppercased(),
                    CapacityCalculator.formatBytes(bytes: writtenBytes)
                )
                extractionProgress = doneMsg
                publishExplorerTask(
                    title: "Audio Track Ripped", detail: doneMsg, percent: 100,
                    completedItems: 1, totalItems: 1, bytesProcessed: trackPcmTotal, totalBytes: trackPcmTotal,
                    isRunning: false, isCompleted: true
                )
                finishBackgroundTask(taskId: taskId, title: "Audio CD Track Ripped", message: doneMsg, isSuccess: true)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: target)
                let cancelMsg = "Rip cancelled for \(trackLabel)"
                extractionProgress = cancelMsg
                publishExplorerTask(title: "Audio Rip Cancelled", detail: cancelMsg, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio Rip Cancelled", message: cancelMsg, isSuccess: false)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = error.friendlyMessage
                extractionProgress = "Rip failed: \(err)"
                publishExplorerTask(title: "Audio Rip Failed", detail: err, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio Rip Failed", message: err, isSuccess: false)
            }
        }
    }

    // MARK: - Whole disc to folder

    func ripAllAudioTracksToFolder(
        _ format: AudioRipFormat,
        folder: URL?,
        createM3uPlaylist: Bool = true,
        selectedTrackNumbers: Set<Int>? = nil
    ) {
        stopAudioTrackPreview()
        guard let inspected = inspectedImage else { return }
        var tracks = inspected.audioTracks.filter { !$0.binUriString.isBlank }
        if let selected = selectedTrackNumbers, !selected.isEmpty {
            tracks = tracks.filter { selected.contains($0.trackNumber) }
        }
        if tracks.isEmpty {
            extractionProgress = "Please tap 'Locate .BIN' first to link audio tracks."
            return
        }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "rip_all_\(nowMillis())"
            var totalAllPcmBytes = 0
            for t in tracks { totalAllPcmBytes += pcmBytes(of: t) }
            totalAllPcmBytes = max(totalAllPcmBytes, 1)
            publishExplorerTask(
                title: "Ripping \(tracks.count) Audio Track(s)",
                detail: "Output format: \(format.label)",
                totalItems: tracks.count,
                totalBytes: totalAllPcmBytes
            )
            beginBackgroundTask(
                taskId: taskId,
                title: "Ripping \(tracks.count) Audio CD Tracks",
                message: "Output format: \(format.label)"
            )
            var sourceCache = [String: RandomAccessSectorSource]()
            defer { for src in sourceCache.values { src.close() } }
            do {
                let albumTitle = inspected.volumeLabel
                let destination = OutputLocation.resolve(folder)
                var batchAction: FileConflictAction? = nil
                var rippedCount = 0
                var cancelledTrack: String? = nil
                var rippedTracks = [InspectedAudioTrack]()
                var rippedFilenames = [String]()
                var completedPcmBeforeTrack = 0
                let throttle = ProgressThrottle(intervalMs: 110)

                for (idx, track) in tracks.enumerated() {
                    try Task.checkCancellation()
                    let outName = ripFileName(for: track, format: format)
                    let existing = FileManager.default.fileExists(atPath: destination.appendingPathComponent(outName).path)
                    var chosenAction: FileConflictAction? = nil
                    if existing {
                        if let batch = batchAction {
                            chosenAction = batch
                        } else {
                            let decision = await requestConflictDecision(
                                filename: outName,
                                targetLocation: "Selected Folder",
                                detailMessage: "\"\(outName)\" already exists in the destination folder. Choose Overwrite, Copy, or Cancel.",
                                remainingConflictCount: max(tracks.count - idx - 1, 0)
                            )
                            if decision.applyToAll { batchAction = decision.action }
                            chosenAction = decision.action
                        }
                    }
                    if chosenAction == .cancel {
                        cancelledTrack = outName
                        break
                    }

                    let trackPcm = pcmBytes(of: track)
                    let baseDone = completedPcmBeforeTrack
                    let trackCount = tracks.count
                    let totalPcm = totalAllPcmBytes
                    let publish: (Int, Bool) -> Void = { [weak self] doneInTrack, force in
                        let overall = min(max(baseDone + min(doneInTrack, trackPcm), 0), totalPcm)
                        let pct = min(max(Int(Double(overall) / Double(totalPcm) * 100.0), 0), 100)
                        if throttle.shouldUpdate(force: force || pct >= 100) {
                            let stepMsg = "Ripping (\(pct)%) • (\(idx + 1)/\(trackCount)): \(track.title).\(format.fileExtension)"
                            Task { @MainActor in
                                guard let self else { return }
                                self.extractionProgress = stepMsg
                                self.publishExplorerTask(
                                    title: "Ripping \(trackCount) Audio Track(s)",
                                    detail: "(\(idx + 1)/\(trackCount)) \(track.title).\(format.fileExtension)",
                                    percent: pct, completedItems: idx, totalItems: trackCount,
                                    bytesProcessed: overall, totalBytes: totalPcm
                                )
                                self.updateBackgroundTaskProgress(taskId: taskId, detail: stepMsg, progressFloat: Float(pct) / 100)
                            }
                        }
                    }
                    publish(0, true)

                    var finalName = outName
                    if existing && chosenAction == .copy {
                        finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: outName)
                    }
                    let outURL = destination.appendingPathComponent(finalName)

                    let src: RandomAccessSectorSource
                    if let cached = sourceCache[track.binUriString] {
                        src = cached
                    } else {
                        guard let binURL = URL(string: track.binUriString) else {
                            throw DiscForgeError.invalidState("Invalid BIN location for track \(track.trackNumber).")
                        }
                        ScopedAccessRegistry.shared.retain(binURL)
                        src = try imageReader.openPickedFile(url: binURL)
                        sourceCache[track.binUriString] = src
                    }

                    let out = try FileOutputByteStream(url: outURL)
                    do {
                        try await AudioRipperEncoder.ripTrackToStream(
                            sectorSource: src,
                            track: track,
                            format: format,
                            albumTitle: albumTitle,
                            output: out,
                            onProgress: { done, _ in publish(done, false) }
                        )
                        try Task.checkCancellation()
                        try out.close()
                    } catch {
                        try? out.close()
                        try? FileManager.default.removeItem(at: outURL)
                        throw error
                    }
                    completedPcmBeforeTrack += trackPcm
                    rippedCount += 1
                    rippedTracks.append(track)
                    rippedFilenames.append(finalName)
                }

                var m3uSavedName: String? = nil
                if cancelledTrack == nil && createM3uPlaylist && !rippedFilenames.isEmpty {
                    let stemRaw = albumTitle.replacingOccurrences(
                        of: "[/\\\\:*?\"<>|]", with: "_", options: .regularExpression
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    let m3uStem = stemRaw.isEmpty ? "audio_cd_playlist" : stemRaw
                    let m3uName = "\(m3uStem).m3u"
                    let existingM3u = FileManager.default.fileExists(atPath: destination.appendingPathComponent(m3uName).path)
                    var m3uAction: FileConflictAction? = nil
                    if existingM3u {
                        if let batch = batchAction {
                            m3uAction = batch
                        } else {
                            let decision = await requestConflictDecision(
                                filename: m3uName,
                                targetLocation: "Selected Folder",
                                detailMessage: "\"\(m3uName)\" playlist already exists. Choose Overwrite, Copy, or Cancel.",
                                remainingConflictCount: 0
                            )
                            m3uAction = decision.action
                        }
                    }
                    if m3uAction != .cancel {
                        var savedName = m3uName
                        if existingM3u && m3uAction == .copy {
                            savedName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: m3uName)
                        }
                        let playlist = AudioRipperEncoder.buildM3uPlaylist(
                            tracks: rippedTracks,
                            albumTitle: albumTitle,
                            exportedFilenames: rippedFilenames
                        )
                        try Data(playlist.utf8).write(to: destination.appendingPathComponent(savedName), options: .atomic)
                        m3uSavedName = savedName
                    }
                }

                if let cancelled = cancelledTrack {
                    let cancelMsg = "Audio rip cancelled: '\(cancelled)' already exists (\(rippedCount)/\(tracks.count) ripped)"
                    extractionProgress = cancelMsg
                    publishExplorerTask(
                        title: "Audio CD Rip Cancelled", detail: cancelMsg,
                        completedItems: rippedCount, totalItems: tracks.count,
                        bytesProcessed: completedPcmBeforeTrack, totalBytes: totalAllPcmBytes,
                        isRunning: false, isError: true
                    )
                    finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Cancelled", message: cancelMsg, isSuccess: false)
                } else {
                    let playlistNote = m3uSavedName.map { " + \($0)" } ?? ""
                    let doneMsg = "Ripped \(rippedCount) Audio CD track(s) as \(format.fileExtension.uppercased())\(playlistNote) (100%)"
                    extractionProgress = doneMsg
                    publishExplorerTask(
                        title: "Audio CD Rip Completed", detail: doneMsg, percent: 100,
                        completedItems: tracks.count, totalItems: tracks.count,
                        bytesProcessed: totalAllPcmBytes, totalBytes: totalAllPcmBytes,
                        isRunning: false, isCompleted: true
                    )
                    finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Completed", message: doneMsg, isSuccess: true)
                }
            } catch is CancellationError {
                let cancelMsg = "Audio CD rip cancelled by user"
                extractionProgress = cancelMsg
                publishExplorerTask(title: "Audio CD Rip Cancelled", detail: cancelMsg, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Cancelled", message: cancelMsg, isSuccess: false)
            } catch {
                let err = error.friendlyMessage
                extractionProgress = "Batch rip error: \(err)"
                publishExplorerTask(title: "Audio CD Rip Failed", detail: err, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Failed", message: err, isSuccess: false)
            }
        }
    }

    // MARK: - Whole disc to ZIP

    func ripAudioTracksToZip(
        _ format: AudioRipFormat,
        folder: URL?,
        zipName: String,
        createM3uPlaylist: Bool = true,
        selectedTrackNumbers: Set<Int>? = nil
    ) {
        stopAudioTrackPreview()
        guard let inspected = inspectedImage else { return }
        var tracks = inspected.audioTracks.filter { !$0.binUriString.isBlank }
        if let selected = selectedTrackNumbers, !selected.isEmpty {
            tracks = tracks.filter { selected.contains($0.trackNumber) }
        }
        if tracks.isEmpty {
            extractionProgress = "Please tap 'Locate .BIN' and select at least 1 audio track."
            return
        }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "rip_zip_\(nowMillis())"
            var totalAllPcmBytes = 0
            for t in tracks { totalAllPcmBytes += pcmBytes(of: t) }
            totalAllPcmBytes = max(totalAllPcmBytes, 1)
            publishExplorerTask(
                title: "Ripping & Archiving \(tracks.count) Track(s) to .ZIP",
                detail: "Encoding \(format.label) -> .ZIP (0%)",
                totalItems: tracks.count,
                totalBytes: totalAllPcmBytes
            )
            beginBackgroundTask(
                taskId: taskId,
                title: "Ripping \(tracks.count) Track(s) to .ZIP",
                message: "Archiving \(format.label) tracks..."
            )
            let destination = OutputLocation.resolve(folder)
            let finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: zipName)
            let target = destination.appendingPathComponent(finalName)
            var sourceCache = [String: RandomAccessSectorSource]()
            defer { for src in sourceCache.values { src.close() } }
            do {
                let albumTitle = inspected.volumeLabel
                let reader = imageReader
                let throttle = ProgressThrottle(intervalMs: 110)
                let out = try FileOutputByteStream(url: target)
                let exportedNames: [String]
                do {
                    exportedNames = try await AudioRipperEncoder.ripTracksToZipStream(
                        tracks: tracks,
                        format: format,
                        albumTitle: albumTitle,
                        includeM3uPlaylist: createM3uPlaylist,
                        output: out,
                        trackSourceProvider: { tr in
                            if let cached = sourceCache[tr.binUriString] { return cached }
                            guard let binURL = URL(string: tr.binUriString) else {
                                throw DiscForgeError.invalidState("Invalid BIN location for track \(tr.trackNumber).")
                            }
                            ScopedAccessRegistry.shared.retain(binURL)
                            let src = try reader.openPickedFile(url: binURL)
                            sourceCache[tr.binUriString] = src
                            return src
                        },
                        onProgress: { [weak self] trackIdx, totalTracks, trackTitle, doneBytes, totalBytes in
                            let pct = min(max(Int(Double(doneBytes) / Double(max(totalBytes, 1)) * 100.0), 0), 100)
                            if throttle.shouldUpdate(force: pct >= 100 || trackIdx >= totalTracks) {
                                let detail = "(\(min(trackIdx, totalTracks))/\(totalTracks)) \(trackTitle) (\(format.fileExtension.uppercased()))"
                                Task { @MainActor in
                                    guard let self else { return }
                                    self.extractionProgress = "Ripping & Archiving (\(pct)%): \(detail)"
                                    self.publishExplorerTask(
                                        title: "Ripping & Archiving to .ZIP", detail: detail, percent: pct,
                                        completedItems: trackIdx, totalItems: totalTracks,
                                        bytesProcessed: doneBytes, totalBytes: totalBytes
                                    )
                                    self.updateBackgroundTaskProgress(taskId: taskId, detail: "(\(pct)%) \(detail)", progressFloat: Float(pct) / 100)
                                }
                            }
                        }
                    )
                    try Task.checkCancellation()
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let m3uNote = createM3uPlaylist ? " + .m3u playlist" : ""
                let doneMsg = "Ripped & archived \(exportedNames.count) track(s) (\(format.fileExtension.uppercased())\(m3uNote)) as \(finalName) (100%)"
                extractionProgress = doneMsg
                publishExplorerTask(
                    title: "Audio CD ZIP Completed", detail: doneMsg, percent: 100,
                    completedItems: tracks.count, totalItems: tracks.count,
                    bytesProcessed: totalAllPcmBytes, totalBytes: totalAllPcmBytes,
                    isRunning: false, isCompleted: true
                )
                finishBackgroundTask(taskId: taskId, title: "Audio CD ZIP Completed", message: doneMsg, isSuccess: true)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: target)
                let cancelMsg = "Audio CD ZIP rip cancelled"
                extractionProgress = cancelMsg
                publishExplorerTask(title: "Audio CD ZIP Cancelled", detail: cancelMsg, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio CD ZIP Cancelled", message: cancelMsg, isSuccess: false)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = error.friendlyMessage
                extractionProgress = "ZIP rip error: \(err)"
                publishExplorerTask(title: "Audio CD ZIP Failed", detail: err, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Audio CD ZIP Failed", message: err, isSuccess: false)
            }
        }
    }
}
