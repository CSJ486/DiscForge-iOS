import Foundation

/// Limits how often progress callbacks from background work touch the UI.
final class ProgressThrottle: @unchecked Sendable {
    private var lastMs = 0
    private let intervalMs: Int

    init(intervalMs: Int = 150) {
        self.intervalMs = intervalMs
    }

    /// True when enough time passed since the last accepted update (or `force` is set).
    func shouldUpdate(force: Bool = false) -> Bool {
        let now = nowMillis()
        if force || now - lastMs >= intervalMs {
            lastMs = now
            return true
        }
        return false
    }
}

/// File-system helpers for writing extracted content below a destination folder.
enum ExtractionPaths {
    /// Splits a relative path into safe components (drops empty, "." and ".." parts).
    static func components(_ rel: String) -> [String] {
        rel.split(separator: "/")
            .map { String($0) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func safeFileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        return cleaned.isBlank ? "untitled" : cleaned
    }

    /// Creates (when needed) and returns `base/rel...`.
    static func ensureSubfolder(base: URL, rel: String) throws -> URL {
        var current = base
        for part in components(rel) {
            current = current.appendingPathComponent(safeFileName(part), isDirectory: true)
            try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        }
        return current
    }
}

extension DiscForgeViewModel {

    // MARK: - Opening images

    func openAndInspectIso(_ url: URL) {
        Task {
            isInspecting = true
            processingMessage = "Processing..... Reading disc descriptors..."
            explorerStatus = nil
            checksumResult = nil
            ScopedAccessRegistry.shared.retain(url)
            do {
                let resolvedName = PickedFileInfo.describe(url).name
                if resolvedName.lowercased().hasSuffix(".cue") {
                    try await openCueSheetInternal(url: url, cueName: resolvedName)
                } else {
                    pendingCueText = nil
                    pendingCueFilename = nil
                    activeSectorSource?.close()
                    activeSectorSource = nil
                    let reader = imageReader
                    let source: RandomAccessSectorSource = try await Task.detached {
                        try reader.openPickedFile(url: url)
                    }.value
                    activeSectorSource = source
                    let result = try await reader.inspectImage(source: source, filename: resolvedName, uriString: url.absoluteString)
                    inspectedImage = result
                    explorerStatus = result.integrity.summary
                }
            } catch {
                explorerStatus = "Failed to open image: \(error.friendlyMessage)"
            }
            isInspecting = false
            processingMessage = nil
        }
    }

    func computeOpenedImageChecksums() {
        guard let inspected = inspectedImage else { return }
        if isComputingChecksums || inspected.uriString.isBlank { return }
        guard let url = URL(string: inspected.uriString) else { return }
        Task {
            isComputingChecksums = true
            do {
                checksumResult = try await imageReader.computeChecksums(url: url)
            } catch {
                projectState.statusBanner = "Checksum failed: \(error.friendlyMessage)"
            }
            isComputingChecksums = false
        }
    }

    // MARK: - Import opened image into the Author workspace

    func importOpenedIsoToWorkspace(onComplete: @escaping () -> Void = {}) {
        guard let inspected = inspectedImage else { return }
        if inspected.uriString.isBlank {
            explorerStatus = "Cannot open image in Author: missing source URI."
            return
        }
        guard let imageURL = URL(string: inspected.uriString) else {
            explorerStatus = "Cannot open image in Author: invalid source location."
            return
        }
        Task {
            processingMessage = "Processing..... Loading \(inspected.fileCount) files (zero-copy)..."
            ScopedAccessRegistry.shared.retain(imageURL)
            let newState: DiscProjectUiState = await Task.detached {
                DiscForgeViewModel.buildProjectState(from: inspected, imageURL: imageURL)
            }.value
            projectState = newState
            processingMessage = nil
            onComplete()
        }
    }

    nonisolated private static func buildProjectState(from inspected: ImageInspectionResult, imageURL: URL) -> DiscProjectUiState {
        var folderMap = [String: DiscFolder]()
        var subDirPathsByParent = [String: [String]]()
        var filesByParent = [String: [DiscEntry]]()
        subDirPathsByParent[""] = []
        filesByParent[""] = []

        func ensureDir(_ path: String) {
            let clean = path.trimmingCharacters(inString: "/")
            if clean.isEmpty || folderMap[clean] != nil { return }
            let parent = clean.contains("/") ? clean.substringBeforeLast("/") : ""
            if !parent.isEmpty { ensureDir(parent) }
            let name = clean.substringAfterLast("/")
            folderMap[clean] = DiscFolder(
                id: "iso_dir_\(clean)",
                name: name,
                parentId: parent.isEmpty ? "root" : "iso_dir_\(parent)"
            )
            subDirPathsByParent[parent, default: []].append(clean)
            if subDirPathsByParent[clean] == nil { subDirPathsByParent[clean] = [] }
            if filesByParent[clean] == nil { filesByParent[clean] = [] }
        }

        for (idx, entry) in inspected.entries.enumerated() {
            let cleanPath = entry.path.trimmingCharacters(inString: "/")
            if cleanPath.isEmpty { continue }
            if entry.isDirectory {
                ensureDir(cleanPath)
            } else {
                let parentPath = cleanPath.contains("/") ? cleanPath.substringBeforeLast("/") : ""
                if !parentPath.isEmpty { ensureDir(parentPath) }
                let parentId = parentPath.isEmpty ? "root" : "iso_dir_\(parentPath)"
                let contentSource: FileContentSource
                if let inline = entry.inlineData {
                    contentSource = .inMemoryBytes(bytes: inline)
                } else {
                    contentSource = .isoExtentSlice(
                        url: imageURL,
                        extentLba: entry.extentLba,
                        sizeBytes: entry.sizeBytes,
                        displayName: entry.name
                    )
                }
                let file = DiscFile(id: "iso_file_\(idx)", name: entry.name, parentId: parentId, source: contentSource)
                filesByParent[parentPath, default: []].append(.file(file))
            }
        }

        func assemble(_ path: String) -> DiscFolder {
            var folder: DiscFolder
            if path.isEmpty {
                folder = DiscFolder(id: "root", name: "ROOT", parentId: nil)
            } else if let known = folderMap[path] {
                folder = known
            } else {
                folder = DiscFolder(id: "iso_dir_\(path)", name: path.substringAfterLast("/"), parentId: "root")
            }
            let subPaths = subDirPathsByParent[path] ?? []
            let subFolders: [DiscEntry] = subPaths.map { .folder(assemble($0)) }
            let files = filesByParent[path] ?? []
            folder.children = subFolders + files
            return folder
        }

        let hasIso = inspected.iso9660Level != nil
        let hasUdf = inspected.udfRevision != nil
        let preset: FileSystemPreset
        if hasIso && inspected.hasJoliet && hasUdf {
            preset = .iso9660JolietUdf
        } else if hasIso && hasUdf {
            preset = .iso9660Udf
        } else if hasUdf {
            preset = .udfOnly
        } else if hasIso && inspected.hasJoliet {
            preset = .iso9660Joliet
        } else {
            preset = .iso9660
        }
        let udfRev = UdfRevision.allCases.first(where: { $0.label == inspected.udfRevision }) ?? .rev102
        let isoLevel: Iso9660Level = (inspected.iso9660Level?.contains("Level 1") == true) ? .level1 : .level2

        let assembledRoot = assemble("")
        let totalPayload = DiscTreeManager.computeFolderSize(folder: assembledRoot)
        let mediaPreset: DiscMediaPreset
        if totalPayload > DiscMediaPreset.dvd9.defaultSectors * 2048 {
            mediaPreset = .bluray25
        } else if totalPayload > DiscMediaPreset.dvd5.defaultSectors * 2048 {
            mediaPreset = .dvd9
        } else if totalPayload > DiscMediaPreset.cdR700.defaultSectors * 2048 {
            mediaPreset = .dvd5
        } else {
            mediaPreset = .cdR700
        }

        let is2352 = inspected.sectorSize == 2352
        let outputFormat: OutputImageFormat = is2352 ? .binCue : .iso
        let sectorMode: SectorMode = is2352 ? .mode2Form1_2048 : .mode1_2048

        let primaryBoot = inspected.bootEntries.first
        let secondaryEfi = inspected.bootEntries.dropFirst().first(where: { $0.platform == .efi })
        var importedBoot = BootConfig()
        if inspected.isBootable, let primaryBoot = primaryBoot {
            let matching = inspected.entries.first(where: { !$0.isDirectory && $0.extentLba == primaryBoot.bootImageLba })
            let bootName = matching?.name ?? "el_torito_boot.img"
            let bootSize = matching?.sizeBytes ?? primaryBoot.estimatedSizeBytes
            let bootSrc = FileContentSource.isoExtentSlice(
                url: imageURL,
                extentLba: primaryBoot.bootImageLba,
                sizeBytes: bootSize,
                displayName: bootName
            )
            var efiName = ""
            var efiSize = 0
            var efiSrc: FileContentSource? = nil
            if let efi = secondaryEfi {
                let efiMatching = inspected.entries.first(where: { !$0.isDirectory && $0.extentLba == efi.bootImageLba })
                efiName = efiMatching?.name ?? "uefi_boot.img"
                efiSize = efiMatching?.sizeBytes ?? efi.estimatedSizeBytes
                efiSrc = .isoExtentSlice(url: imageURL, extentLba: efi.bootImageLba, sizeBytes: efiSize, displayName: efiName)
            }
            importedBoot = BootConfig(
                enabled: true,
                bootImageName: bootName,
                bootImageSource: bootSrc,
                bootImageSize: bootSize,
                emulationType: primaryBoot.emulationType,
                platform: primaryBoot.platform,
                loadSegment: primaryBoot.loadSegment,
                sectorsToLoad: primaryBoot.sectorCount.coerceAtLeast(1),
                patchBootInfoTable: primaryBoot.hasBootInfoTable,
                secondaryEfiSource: efiSrc,
                secondaryEfiName: efiSrc != nil ? efiName : "",
                secondaryEfiSize: efiSrc != nil ? efiSize : 0
            )
        }

        let bootNote = importedBoot.enabled ? ", El Torito boot preserved" : ""
        let baseName = inspected.filename.substringBeforeLast(".")
        var state = DiscProjectUiState()
        state.projectName = baseName.isBlank ? "Imported Disc" : baseName
        state.rootFolder = assembledRoot
        state.currentFolderId = "root"
        state.fsConfig = FileSystemConfig(
            preset: preset,
            isoLevel: isoLevel,
            includeJoliet: inspected.hasJoliet,
            includeRockRidge: inspected.hasRockRidge,
            includeUdf: hasUdf,
            udfRevision: udfRev,
            outputFormat: outputFormat,
            sectorMode: sectorMode
        )
        state.capacityConfig = DiscCapacityConfig(
            mediaPreset: mediaPreset,
            totalSectors: mediaPreset.defaultSectors,
            sectorMode: sectorMode
        )
        state.metadata = DiscMetadata(
            volumeLabel: inspected.volumeLabel.isBlank ? "IMPORTED_DISC" : inspected.volumeLabel,
            systemId: inspected.systemId.isBlank ? "IOS_DISCFORGE" : inspected.systemId,
            publisherId: inspected.publisherId,
            applicationId: inspected.applicationId.isBlank ? "DISCFORGE_AUTHORING_ENGINE" : inspected.applicationId
        )
        state.bootConfig = importedBoot
        state.statusBanner = "Loaded '\(inspected.filename)' (\(inspected.fileCount) files, zero-copy\(bootNote))"
        return state
    }

    // MARK: - Extraction

    func extractSingleFile(_ entry: InspectedDiscEntry, folder: URL?) {
        guard let source = activeSectorSource else { return }
        Task { [weak self] in
            guard let self else { return }
            let destination = OutputLocation.resolve(folder)
            let finalName = FileImportHelper.uniqueCopyFilename(
                inDirectory: destination,
                desiredName: ExtractionPaths.safeFileName(entry.name)
            )
            let target = destination.appendingPathComponent(finalName)
            extractionProgress = "Extracting \(entry.name)..."
            let reader = imageReader
            let throttle = ProgressThrottle()
            let entryName = entry.name
            do {
                let out = try FileOutputByteStream(url: target)
                do {
                    try await reader.extractEntryToStream(source: source, entry: entry, output: out) { [weak self] done, total in
                        if throttle.shouldUpdate() {
                            let text = "Extracting \(entryName): \(CapacityCalculator.formatBytes(bytes: done)) / \(CapacityCalculator.formatBytes(bytes: total))"
                            Task { @MainActor in self?.extractionProgress = text }
                        }
                    }
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                extractionProgress = "Extracted '\(entry.name)' successfully (saved as \(finalName))"
            } catch {
                try? FileManager.default.removeItem(at: target)
                extractionProgress = "Extraction failed: \(error.friendlyMessage)"
            }
        }
    }

    func extractAllToFolder(_ folder: URL?, folderPrefix: String? = nil) {
        guard let source = activeSectorSource, let inspected = inspectedImage else { return }
        Task {
            let taskId = "extract_\(nowMillis())"
            let label = folderPrefix ?? inspected.filename
            beginBackgroundTask(taskId: taskId, title: "Extracting \(label)", message: "Preparing extraction...")
            do {
                let destination = OutputLocation.resolve(folder)
                let targetEntries = inspected.entries.filter { entry in
                    guard let prefix = folderPrefix else { return true }
                    return entry.path == prefix || entry.path.hasPrefix(prefix + "/")
                }
                // Folder structure is kept relative to the parent of the selected folder.
                var basePrefix = ""
                if let prefix = folderPrefix, prefix.contains("/") {
                    basePrefix = prefix.substringBeforeLast("/")
                }
                func relative(_ path: String) -> String {
                    let clean = path.trimmingCharacters(inString: "/")
                    if basePrefix.isEmpty { return clean }
                    return clean.removePrefix(basePrefix).trimmingCharacters(inString: "/")
                }

                let dirs = targetEntries.filter { $0.isDirectory }
                let files = targetEntries.filter { !$0.isDirectory }
                for dir in dirs {
                    let rel = relative(dir.path)
                    if !rel.isEmpty {
                        _ = try ExtractionPaths.ensureSubfolder(base: destination, rel: rel)
                    }
                }

                var batchAction: FileConflictAction? = nil
                var extractedCount = 0
                var cancelledFile: String? = nil
                let reader = imageReader

                for (index, file) in files.enumerated() {
                    try Task.checkCancellation()
                    let relPath = relative(file.path)
                    let parentRel = relPath.contains("/") ? relPath.substringBeforeLast("/") : ""
                    let parentDir = try ExtractionPaths.ensureSubfolder(base: destination, rel: parentRel)
                    let safeName = ExtractionPaths.safeFileName(file.name)
                    let existing = FileManager.default.fileExists(atPath: parentDir.appendingPathComponent(safeName).path)

                    var chosenAction: FileConflictAction? = nil
                    if existing {
                        if let batch = batchAction {
                            chosenAction = batch
                        } else {
                            let decision = await requestConflictDecision(
                                filename: file.name,
                                targetLocation: parentRel.isBlank ? "Selected Folder" : parentRel,
                                detailMessage: "\"\(file.name)\" already exists in the destination folder. Choose Overwrite, Copy, or Cancel.",
                                remainingConflictCount: max(files.count - index - 1, 0)
                            )
                            if decision.applyToAll { batchAction = decision.action }
                            chosenAction = decision.action
                        }
                    }
                    if chosenAction == .cancel {
                        cancelledFile = file.name
                        break
                    }

                    let opMsg = "Extracting (\(index + 1)/\(files.count)): \(file.name)"
                    extractionProgress = opMsg
                    updateBackgroundTaskProgress(
                        taskId: taskId,
                        detail: opMsg,
                        progressFloat: Float(index) / Float(max(files.count, 1))
                    )

                    var outName = safeName
                    if existing && chosenAction == .copy {
                        outName = FileImportHelper.uniqueCopyFilename(inDirectory: parentDir, desiredName: safeName)
                    }
                    let outURL = parentDir.appendingPathComponent(outName)
                    let out = try FileOutputByteStream(url: outURL)
                    do {
                        try await reader.extractEntryToStream(source: source, entry: file, output: out)
                        try out.close()
                    } catch {
                        try? out.close()
                        try? FileManager.default.removeItem(at: outURL)
                        throw error
                    }
                    extractedCount += 1
                }

                if let cancelled = cancelledFile {
                    let cancelMsg = "Extraction cancelled: '\(cancelled)' already exists (\(extractedCount)/\(files.count) written)"
                    extractionProgress = cancelMsg
                    finishBackgroundTask(taskId: taskId, title: "Extraction Cancelled", message: cancelMsg, isSuccess: false)
                } else {
                    let doneMsg = "Extracted \(extractedCount) file(s) successfully"
                    extractionProgress = doneMsg
                    finishBackgroundTask(taskId: taskId, title: "Extraction Completed", message: doneMsg, isSuccess: true)
                }
            } catch {
                let err = error.friendlyMessage
                extractionProgress = "Extraction error: \(err)"
                finishBackgroundTask(taskId: taskId, title: "Extraction Failed", message: err, isSuccess: false)
            }
        }
    }

    // MARK: - Audio CD explorer (.CUE / .BIN) and ripper

    func openCueSheetForExplorer(_ url: URL) {
        Task {
            isInspecting = true
            processingMessage = "Processing..... Parsing .CUE sheet..."
            explorerStatus = nil
            checksumResult = nil
            ScopedAccessRegistry.shared.retain(url)
            do {
                let resolvedName = PickedFileInfo.describe(url).name
                try await openCueSheetInternal(url: url, cueName: resolvedName.isEmpty ? "disc_sheet.cue" : resolvedName)
            } catch {
                explorerStatus = "Failed to open .CUE: \(error.friendlyMessage)"
            }
            isInspecting = false
            processingMessage = nil
        }
    }

    func openCueSheetInternal(url: URL, cueName: String) async throws {
        let cueText: String = try await Task.detached {
            let stream = try FileInputByteStream(url: url)
            defer { stream.close() }
            let data = try stream.readAll()
            return String(decoding: data, as: UTF8.self)
        }.value

        let parsedHint = AudioCdEngine.parseCueSheet(cueText: cueText, totalBinBytes: 0, binUriString: "")
        pendingCueText = cueText
        pendingCueFilename = cueName

        // Reuse an already-opened raw .BIN only if it matches this CUE's BIN target.
        var existingBin: ImageInspectionResult? = nil
        if let cur = inspectedImage, !cur.uriString.isBlank {
            let isBin = cur.imageFormat.lowercased().contains("bin") || cur.sectorSize == 2352
            if isBin && cur.cueSheetSource == nil {
                let targetBin = parsedHint.binFilename ?? ""
                if targetBin.isBlank {
                    if cur.filename.substringBeforeLast(".").equalsIgnoreCase(cueName.substringBeforeLast(".")) {
                        existingBin = cur
                    }
                } else if cur.filename.equalsIgnoreCase(targetBin)
                            || cur.filename.substringBeforeLast(".").equalsIgnoreCase(targetBin.substringBeforeLast(".")) {
                    existingBin = cur
                }
            }
        }

        let result: ImageInspectionResult
        if let bin = existingBin, let source = activeSectorSource {
            result = try await imageReader.inspectCueSheetWithBin(
                cueFilename: cueName,
                cueText: cueText,
                binSource: source,
                binFilename: bin.filename,
                binUriString: bin.uriString
            )
        } else {
            activeSectorSource?.close()
            activeSectorSource = nil
            result = try await imageReader.inspectCueSheetWithBin(
                cueFilename: cueName,
                cueText: cueText,
                binSource: nil,
                binFilename: parsedHint.binFilename ?? "",
                binUriString: ""
            )
        }
        inspectedImage = result
        if let bin = existingBin {
            explorerStatus = "Loaded \(cueName) linked to \(bin.filename)"
        } else {
            explorerStatus = "Parsed \(cueName) (\(result.audioTracks.count) track(s)). Tap 'Locate .BIN' to link sectors for ripping."
        }
    }

    func locateAudioBinForExplorer(_ binURL: URL) {
        Task {
            isInspecting = true
            processingMessage = "Processing..... Linking .BIN sectors..."
            ScopedAccessRegistry.shared.retain(binURL)
            do {
                activeSectorSource?.close()
                activeSectorSource = nil
                let binName = PickedFileInfo.describe(binURL).name
                let reader = imageReader
                let source: RandomAccessSectorSource = try await Task.detached {
                    try reader.openPickedFile(url: binURL)
                }.value
                activeSectorSource = source
                let cueText = pendingCueText ?? inspectedImage?.cueSheetSource
                var cueName = pendingCueFilename
                if cueName == nil, let name = inspectedImage?.filename, name.lowercased().hasSuffix(".cue") {
                    cueName = name
                }
                let result: ImageInspectionResult
                if let cueText = cueText, !cueText.isBlank {
                    result = try await reader.inspectCueSheetWithBin(
                        cueFilename: cueName ?? binName,
                        cueText: cueText,
                        binSource: source,
                        binFilename: binName,
                        binUriString: binURL.absoluteString
                    )
                } else {
                    result = try await reader.inspectImage(source: source, filename: binName, uriString: binURL.absoluteString)
                }
                inspectedImage = result
                explorerStatus = "Linked \(binName) (\(result.audioTracks.count) audio track(s) ready to rip)"
            } catch {
                explorerStatus = "Failed to open .BIN: \(error.friendlyMessage)"
            }
            isInspecting = false
            processingMessage = nil
        }
    }

    private func ripFileName(for track: InspectedAudioTrack, format: AudioRipFormat) -> String {
        let cleanTitle = track.title.replacingOccurrences(
            of: "[/\\\\:*?\"<>|]",
            with: "_",
            options: .regularExpression
        )
        let title = cleanTitle.isBlank ? String(format: "Track_%02d", track.trackNumber) : cleanTitle
        return String(format: "%02d - ", track.trackNumber) + title + "." + format.fileExtension
    }

    func ripSingleAudioTrack(_ track: InspectedAudioTrack, format: AudioRipFormat, folder: URL?) {
        guard let binURL = URL(string: track.binUriString), !track.binUriString.isBlank else {
            extractionProgress = "Please tap 'Locate .BIN' first to link the CD-DA .bin image."
            return
        }
        Task {
            let taskId = "rip_single_\(nowMillis())"
            let trackLabel = String(format: "Track %02d (%@)", track.trackNumber, track.title)
            processingMessage = "Processing..... Ripping \(trackLabel) to \(format.fileExtension.uppercased())..."
            beginBackgroundTask(
                taskId: taskId,
                title: "Ripping \(trackLabel)",
                message: "Encoding \(format.label) in background..."
            )
            let destination = OutputLocation.resolve(folder)
            let outName = FileImportHelper.uniqueCopyFilename(
                inDirectory: destination,
                desiredName: ripFileName(for: track, format: format)
            )
            let target = destination.appendingPathComponent(outName)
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
                        output: out
                    )
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
                let writtenBytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                let doneMsg = String(format: "Ripped Track %02d as %@ (%@)", track.trackNumber, format.fileExtension.uppercased(), CapacityCalculator.formatBytes(bytes: writtenBytes))
                extractionProgress = doneMsg
                finishBackgroundTask(taskId: taskId, title: "Audio CD Track Ripped", message: doneMsg, isSuccess: true)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = error.friendlyMessage
                extractionProgress = "Rip failed: \(err)"
                finishBackgroundTask(taskId: taskId, title: "Audio Rip Failed", message: err, isSuccess: false)
            }
            processingMessage = nil
        }
    }

    func ripAllAudioTracksToFolder(_ format: AudioRipFormat, folder: URL?) {
        guard let inspected = inspectedImage else { return }
        let tracks = inspected.audioTracks.filter { !$0.binUriString.isBlank }
        guard let first = tracks.first, let binURL = URL(string: first.binUriString) else {
            extractionProgress = "Please tap 'Locate .BIN' first to link audio tracks."
            return
        }
        Task {
            let taskId = "rip_all_\(nowMillis())"
            processingMessage = "Processing..... Ripping \(tracks.count) tracks to \(format.fileExtension.uppercased())..."
            beginBackgroundTask(
                taskId: taskId,
                title: "Ripping \(tracks.count) Audio CD Tracks",
                message: "Output format: \(format.label)"
            )
            do {
                let albumTitle = inspected.volumeLabel
                let destination = OutputLocation.resolve(folder)
                var batchAction: FileConflictAction? = nil
                var rippedCount = 0
                var cancelledTrack: String? = nil

                ScopedAccessRegistry.shared.retain(binURL)
                let src = try imageReader.openPickedFile(url: binURL)
                defer { src.close() }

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

                    let stepMsg = String(format: "Ripping (%d/%d): ", idx + 1, tracks.count) + track.title + "." + format.fileExtension
                    extractionProgress = stepMsg
                    updateBackgroundTaskProgress(
                        taskId: taskId,
                        detail: stepMsg,
                        progressFloat: Float(idx) / Float(max(tracks.count, 1))
                    )

                    var finalName = outName
                    if existing && chosenAction == .copy {
                        finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: outName)
                    }
                    let outURL = destination.appendingPathComponent(finalName)
                    let out = try FileOutputByteStream(url: outURL)
                    do {
                        try await AudioRipperEncoder.ripTrackToStream(
                            sectorSource: src,
                            track: track,
                            format: format,
                            albumTitle: albumTitle,
                            output: out
                        )
                        try out.close()
                    } catch {
                        try? out.close()
                        try? FileManager.default.removeItem(at: outURL)
                        throw error
                    }
                    rippedCount += 1
                }

                if let cancelled = cancelledTrack {
                    let cancelMsg = "Audio rip cancelled: '\(cancelled)' already exists (\(rippedCount)/\(tracks.count) ripped)"
                    extractionProgress = cancelMsg
                    finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Cancelled", message: cancelMsg, isSuccess: false)
                } else {
                    let doneMsg = "Ripped \(rippedCount) Audio CD track(s) as \(format.fileExtension.uppercased())"
                    extractionProgress = doneMsg
                    finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Completed", message: doneMsg, isSuccess: true)
                }
            } catch {
                let err = error.friendlyMessage
                extractionProgress = "Batch rip error: \(err)"
                finishBackgroundTask(taskId: taskId, title: "Audio CD Rip Failed", message: err, isSuccess: false)
            }
            processingMessage = nil
        }
    }
}
