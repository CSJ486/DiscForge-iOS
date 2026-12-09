import Foundation

extension DiscForgeViewModel {

    // MARK: - Floppy Disk Creator

    func addFloppyFiles(_ urls: [URL]) {
        if urls.isEmpty { return }
        Task {
            let incoming: [FloppyInputFile] = urls.map { url in
                let doc = FileImportHelper.resolveFile(url: url, parentId: "floppy")
                return FloppyInputFile(name: doc.name, source: doc.source)
            }
            var currentList = floppyFiles
            var existingNamesLower = Set(currentList.map { $0.name.lowercased() })
            var batchAction: FileConflictAction? = nil
            var applied = 0

            for (idx, file) in incoming.enumerated() {
                let lower = file.name.lowercased()
                if existingNamesLower.contains(lower) {
                    let action: FileConflictAction
                    if let batch = batchAction {
                        action = batch
                    } else {
                        let decision = await requestConflictDecision(
                            filename: file.name,
                            targetLocation: "Floppy Image Payload",
                            detailMessage: "\"\(file.name)\" already exists in the floppy payload. Choose Overwrite, Copy, or Cancel.",
                            remainingConflictCount: max(incoming.count - idx - 1, 0)
                        )
                        if decision.applyToAll { batchAction = decision.action }
                        action = decision.action
                    }
                    switch action {
                    case .overwrite:
                        if let replaceIdx = currentList.firstIndex(where: { $0.name.equalsIgnoreCase(file.name) }) {
                            currentList[replaceIdx] = file
                        }
                        applied += 1
                    case .copy:
                        let unique = DiscTreeManager.makeUniqueCopyName(
                            existingNamesLower: existingNamesLower,
                            desiredName: file.name,
                            isDirectory: false
                        )
                        existingNamesLower.insert(unique.lowercased())
                        var copy = file
                        copy.name = unique
                        currentList.append(copy)
                        applied += 1
                    case .cancel:
                        break
                    }
                } else {
                    existingNamesLower.insert(lower)
                    currentList.append(file)
                    applied += 1
                }
            }
            floppyFiles = currentList
            floppyStatus = "Processed \(incoming.count) file(s) (\(applied) added/updated)"
        }
    }

    func removeFloppyFile(at index: Int) {
        if floppyFiles.indices.contains(index) {
            floppyFiles.remove(at: index)
        }
    }

    func clearFloppyFiles() {
        floppyFiles = []
        floppyStatus = "Cleared floppy payload files"
    }

    func exportFloppyImg(
        preset: FloppyPreset,
        tracks: Int,
        heads: Int,
        spt: Int,
        volumeLabel: String,
        oemName: String,
        writeBootStub: Bool,
        folder: URL?
    ) {
        Task {
            let taskId = "floppy_\(nowMillis())"
            processingMessage = "Processing..... Building FAT12 floppy image..."
            beginBackgroundTask(
                taskId: taskId,
                title: "Creating \(preset.label) Floppy",
                message: "Formatting FAT12 tables and injecting files..."
            )
            let destination = OutputLocation.resolve(folder)
            let baseName = sanitizeFileBaseName(volumeLabel.isBlank ? "floppy" : volumeLabel)
            let outName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(baseName).img")
            let target = destination.appendingPathComponent(outName)
            do {
                let geom = FloppyDiskEngine.geometryFromPreset(
                    preset: preset,
                    customTracks: tracks,
                    customHeads: heads,
                    customSpt: spt
                )
                let out = try FileOutputByteStream(url: target)
                do {
                    try await FloppyDiskEngine.writeFloppyImage(
                        streamResolver: streamResolver,
                        geometry: geom,
                        volumeLabel: volumeLabel,
                        oemName: oemName,
                        files: floppyFiles,
                        writeBootablePromptStub: writeBootStub,
                        outputStream: out
                    )
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let doneMsg = "Exported \(preset.label) FAT12 image (\(CapacityCalculator.formatBytes(bytes: geom.totalBytes))) as \(outName)"
                floppyStatus = doneMsg
                finishBackgroundTask(taskId: taskId, title: "Floppy Image Created", message: doneMsg, isSuccess: true)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = error.friendlyMessage
                floppyStatus = "Floppy creation failed: \(err)"
                finishBackgroundTask(taskId: taskId, title: "Floppy Creation Failed", message: err, isSuccess: false)
            }
            processingMessage = nil
        }
    }

    func buildAndAttachFloppyToElTorito(
        preset: FloppyPreset,
        tracks: Int,
        heads: Int,
        spt: Int,
        volumeLabel: String,
        oemName: String,
        writeBootStub: Bool,
        onAttached: @escaping () -> Void
    ) {
        if projectState.capacityConfig.sectorMode == .audio2352 {
            floppyStatus = "Audio CD projects do not support El Torito boot images."
            projectState.statusBanner = "Bootable Disc is not supported on Audio CD templates."
            return
        }
        Task {
            processingMessage = "Processing..... Building & attaching El Torito floppy..."
            do {
                let geom = FloppyDiskEngine.geometryFromPreset(
                    preset: preset,
                    customTracks: tracks,
                    customHeads: heads,
                    customSpt: spt
                )
                let floppyBytes = try await FloppyDiskEngine.buildFloppyImageBytes(
                    streamResolver: streamResolver,
                    geometry: geom,
                    volumeLabel: volumeLabel,
                    oemName: oemName,
                    files: floppyFiles,
                    writeBootablePromptStub: writeBootStub
                )
                let cleaned = volumeLabel.lowercased()
                    .replacingOccurrences(of: "[^a-z0-9_-]", with: "_", options: .regularExpression)
                let bootFilename = (cleaned.isBlank ? "boot_floppy" : cleaned) + ".img"
                let inferred = DiscForgeViewModel.inferBootDefaults(
                    filename: bootFilename,
                    sizeBytes: floppyBytes.count,
                    header: floppyBytes,
                    headerLen: min(512, floppyBytes.count)
                )
                var state = projectState
                state.bootConfig.enabled = true
                state.bootConfig.bootImageName = bootFilename
                state.bootConfig.bootImageSource = .inMemoryBytes(bytes: floppyBytes)
                state.bootConfig.bootImageSize = floppyBytes.count
                state.bootConfig.emulationType = inferred.emulationType
                state.bootConfig.platform = inferred.platform
                state.bootConfig.loadSegment = inferred.loadSegment
                state.bootConfig.sectorsToLoad = inferred.sectorsToLoad
                state.bootConfig.patchBootInfoTable = false
                state.statusBanner = "Attached \(bootFilename) (\(inferred.emulationType.label)) for El Torito booting"
                projectState = state
                floppyStatus = "Attached \(bootFilename) to active El Torito project"
                onAttached()
            } catch {
                floppyStatus = "Error: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    // MARK: - CDs and optical image converter

    func updateConverterOptions(_ transform: (DiscConversionOptions) -> DiscConversionOptions) {
        converterOptions = transform(converterOptions)
    }

    func clearConverterSource() {
        if converterIsConverting { return }
        converterSourceURL = nil
        converterDescriptorURL = nil
        converterSourceFilename = nil
        converterSourceBytes = 0
        converterDetectedLayout = nil
        converterDescriptorFilename = nil
        converterParsedSheet = nil
        converterLastReport = nil
        converterProgress = 0
        converterStatus = nil
    }

    func clearConverterDescriptor() {
        if converterIsConverting { return }
        converterDescriptorURL = nil
        converterDescriptorFilename = nil
        converterParsedSheet = nil
        guard let srcURL = converterSourceURL, let srcName = converterSourceFilename else { return }
        Task {
            let reader = imageReader
            let layout: DetectedOpticalImageLayout? = try? await Task.detached {
                let src = try reader.openPickedFile(url: srcURL)
                defer { src.close() }
                return try DiscConverterEngine.detectInputLayout(source: src, filename: srcName, attachedSheet: nil)
            }.value
            if let layout = layout { converterDetectedLayout = layout }
        }
    }

    func cancelConverterTask() {
        converterTask?.cancel()
    }

    func pickConverterSource(_ url: URL) {
        Task {
            processingMessage = "Processing..... Detecting optical image layout..."
            ScopedAccessRegistry.shared.retain(url)
            do {
                let described = PickedFileInfo.describe(url)
                let ext = described.name.substringAfterLast(".", missingDelimiterValue: "").lowercased()
                if (ext == "ccd" || ext == "cue") && described.size >= 1 && described.size <= 1024 * 1024 {
                    let text = try String(contentsOf: url, encoding: .utf8)
                    let sheet = ext == "ccd" ? CcdCueSheetParser.parseCcd(text) : CcdCueSheetParser.parseCue(text)
                    converterDescriptorURL = url
                    converterDescriptorFilename = described.name
                    converterParsedSheet = sheet
                    converterLastReport = nil

                    if let existingURL = converterSourceURL,
                       let existingName = converterSourceFilename,
                       converterDetectedLayout?.isDescriptorOnly != true {
                        let reader = imageReader
                        let updated: DetectedOpticalImageLayout = try await Task.detached {
                            let src = try reader.openPickedFile(url: existingURL)
                            defer { src.close() }
                            return try DiscConverterEngine.detectInputLayout(source: src, filename: existingName, attachedSheet: sheet)
                        }.value
                        converterDetectedLayout = updated
                        converterStatus = "Paired \(described.name) (\(sheet.tracks.count) track(s)) with \(existingName)"
                    } else {
                        converterSourceURL = nil
                        converterSourceFilename = described.name
                        converterSourceBytes = described.size
                        let firstIsMode2 = sheet.tracks.first?.isMode2 == true
                        converterDetectedLayout = DetectedOpticalImageLayout(
                            detectedFormatLabel: "\(sheet.formatLabel) (\(sheet.tracks.count) track(s))",
                            physicalSectorSize: 2352,
                            userDataOffset: firstIsMode2 ? 24 : 16,
                            isMode2: firstIsMode2,
                            sectorCount: 0,
                            isDescriptorOnly: true,
                            tracks: sheet.tracks
                        )
                        converterProgress = 0
                        converterStatus = "Loaded \(described.name) (\(sheet.tracks.count) track(s)). Now pick the paired .img / .bin optical data file."
                    }
                    processingMessage = nil
                    return
                }

                let currentSheet = converterParsedSheet
                let reader = imageReader
                let info: (size: Int, layout: DetectedOpticalImageLayout) = try await Task.detached {
                    let src = try reader.openPickedFile(url: url)
                    defer { src.close() }
                    let detected = try DiscConverterEngine.detectInputLayout(source: src, filename: described.name, attachedSheet: currentSheet)
                    let exactBytes = max(src.totalRawBytes, described.size)
                    return (exactBytes, detected)
                }.value
                converterSourceURL = url
                converterSourceFilename = described.name
                converterSourceBytes = info.size
                converterDetectedLayout = info.layout
                converterLastReport = nil
                converterProgress = 0
                if info.layout.isChd, let chd = info.layout.chdInfo, !chd.isReadableCodec {
                    converterStatus = chd.unsupportedCodecReason
                } else if currentSheet != nil {
                    converterStatus = "Ready: \(info.layout.detectedFormatLabel) + \(converterDescriptorFilename ?? "")"
                } else {
                    converterStatus = "Ready: \(info.layout.detectedFormatLabel)"
                }
            } catch {
                converterStatus = "Failed to open source image: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    func pickConverterDescriptor(_ url: URL) {
        Task {
            processingMessage = "Processing..... Parsing .ccd / .cue descriptor..."
            ScopedAccessRegistry.shared.retain(url)
            do {
                let name = PickedFileInfo.describe(url).name
                let text = try String(contentsOf: url, encoding: .utf8)
                let ext = name.substringAfterLast(".", missingDelimiterValue: "").lowercased()
                let sheet = (ext == "ccd" || text.range(of: "[CloneCD]", options: .caseInsensitive) != nil)
                    ? CcdCueSheetParser.parseCcd(text)
                    : CcdCueSheetParser.parseCue(text)
                converterDescriptorURL = url
                converterDescriptorFilename = name
                converterParsedSheet = sheet

                if let srcURL = converterSourceURL, let srcName = converterSourceFilename {
                    let reader = imageReader
                    let updated: DetectedOpticalImageLayout = try await Task.detached {
                        let src = try reader.openPickedFile(url: srcURL)
                        defer { src.close() }
                        return try DiscConverterEngine.detectInputLayout(source: src, filename: srcName, attachedSheet: sheet)
                    }.value
                    converterDetectedLayout = updated
                    converterStatus = "Attached \(name) (\(sheet.tracks.count) track(s))"
                }
            } catch {
                converterStatus = "Failed to parse descriptor: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    /// Opens the converter's source in the ISO explorer. Returns false when not applicable.
    @discardableResult
    func inspectConverterSourceInExplorer() -> Bool {
        guard let srcURL = converterSourceURL else { return false }
        if converterDetectedLayout?.isDescriptorOnly == true || converterDetectedLayout?.isChd == true { return false }
        openAndInspectIso(srcURL)
        return true
    }

    func convertOpticalImage(
        targetFormat: DiscConvertFormat,
        folder: URL?,
        primaryDisplayName: String,
        writeSidecar: Bool
    ) {
        guard let srcURL = converterSourceURL else { return }
        let srcName = converterSourceFilename ?? "disc.iso"
        let currentSheet = converterParsedSheet
        let currentOptions = converterOptions
        converterTask?.cancel()
        converterTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "conv_\(nowMillis())"
            converterIsConverting = true
            converterProgress = 0
            converterLastReport = nil
            converterStatus = "Converting to \(targetFormat.label)..."
            beginBackgroundTask(taskId: taskId, title: "Converting \(srcName)", message: "Converting to \(targetFormat.label)...")

            let destination = OutputLocation.resolve(folder)
            let primaryName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: primaryDisplayName)
            let primaryURL = destination.appendingPathComponent(primaryName)
            var sidecarURL: URL? = nil
            var sidecarName: String? = nil
            if writeSidecar, let sidecarExt = targetFormat.sidecarExtension, !sidecarExt.isEmpty {
                let base = primaryName.substringBeforeLast(".", missingDelimiterValue: primaryName)
                let name = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(base).\(sidecarExt)")
                sidecarName = name
                sidecarURL = destination.appendingPathComponent(name)
            }

            var primaryStream: FileOutputByteStream? = nil
            var sidecarStream: FileOutputByteStream? = nil
            let reader = imageReader
            let throttle = ProgressThrottle()
            let cacheDir = FileManager.default.temporaryDirectory
            do {
                let ps = try FileOutputByteStream(url: primaryURL)
                primaryStream = ps
                if let sidecarURL = sidecarURL {
                    sidecarStream = try FileOutputByteStream(url: sidecarURL)
                }
                let src = try reader.openPickedFile(url: srcURL)
                defer { src.close() }
                let outcome = try await DiscConverterEngine.convertImageWithReport(
                    source: src,
                    sourceFilename: srcName,
                    targetFormat: targetFormat,
                    primaryOut: ps,
                    sidecarOut: sidecarStream,
                    primaryOutputFilename: primaryName,
                    sidecarOutputFilename: sidecarName,
                    attachedSheet: currentSheet,
                    options: currentOptions,
                    cacheDir: cacheDir,
                    onProgress: { [weak self] done, total in
                        if throttle.shouldUpdate(force: done >= total) {
                            let frac = min(max(Float(done) / Float(max(total, 1)), 0), 1)
                            let label = targetFormat.label
                            Task { @MainActor in
                                self?.converterProgress = frac
                                self?.updateBackgroundTaskProgress(
                                    taskId: taskId,
                                    detail: "Sector \(done) / \(total) -> \(label)",
                                    progressFloat: frac
                                )
                            }
                        }
                    }
                )
                try Task.checkCancellation()
                try ps.close()
                try sidecarStream?.close()
                primaryStream = nil
                sidecarStream = nil

                let report = outcome.report
                var resultMsg = "Converted \(report.sectorCount) sectors "
                    + "(\(CapacityCalculator.formatBytes(bytes: report.outputBytes))) "
                    + "to \(targetFormat.label) as \(primaryName)"
                if let saved = report.compressionSavedPercent, saved > 0 {
                    resultMsg += " • Saved \(String(format: "%.1f", saved))%"
                }
                converterProgress = 1
                converterLastReport = report
                converterStatus = resultMsg
                finishBackgroundTask(taskId: taskId, title: "Disc Conversion Completed", message: resultMsg, isSuccess: true)
            } catch is CancellationError {
                try? primaryStream?.close()
                try? sidecarStream?.close()
                try? FileManager.default.removeItem(at: primaryURL)
                if let sidecarURL = sidecarURL { try? FileManager.default.removeItem(at: sidecarURL) }
                converterStatus = "Conversion cancelled."
                finishBackgroundTask(taskId: taskId, title: "Disc Conversion Cancelled", message: "Cancelled by user.", isSuccess: false)
            } catch {
                try? primaryStream?.close()
                try? sidecarStream?.close()
                try? FileManager.default.removeItem(at: primaryURL)
                if let sidecarURL = sidecarURL { try? FileManager.default.removeItem(at: sidecarURL) }
                let err = error.friendlyMessage
                converterStatus = "Conversion failed: \(err)"
                finishBackgroundTask(taskId: taskId, title: "Disc Conversion Failed", message: err, isSuccess: false)
            }
            converterIsConverting = false
        }
    }


    // MARK: - DiscUtils toolkit

    private func inferredDiscUtilsSectorSize(_ analysis: DiscUtilsAnalysis) -> Int {
        if analysis.detectedContainer.contains("2352") { return 2352 }
        if analysis.detectedContainer.contains("ISO 9660") || analysis.detectedContainer.contains("UDF") { return 2048 }
        return 512
    }

    func openDiscUtils(_ url: URL) {
        Task {
            processingMessage = "Processing..... Analyzing disk & filesystem structures..."
            ScopedAccessRegistry.shared.retain(url)
            do {
                let reader = imageReader
                let analysis: DiscUtilsAnalysis = try await Task.detached {
                    let described = PickedFileInfo.describe(url).name
                    let name = described.isEmpty ? "disk_image.img" : described
                    let src = try reader.openPickedFile(url: url)
                    defer { src.close() }
                    return try DiscUtilsEngine.inspectContainerAndFilesystems(source: src, filename: name)
                }.value
                discUtilsSourceURL = url
                discUtilsAnalysis = analysis
                discUtilsSectorLba = 0
                discUtilsSectorHex = analysis.lba0HexDump
                discUtilsStatus = "Analyzed \(analysis.filename) (\(analysis.detectedContainer))"
            } catch {
                discUtilsStatus = "Analysis failed: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    func readDiscUtilsSector(_ lba: Int) {
        guard let url = discUtilsSourceURL, let analysis = discUtilsAnalysis else { return }
        Task {
            do {
                let secSize = inferredDiscUtilsSectorSize(analysis)
                let maxSectors = (analysis.totalBytes / secSize).coerceAtLeast(1)
                let safeLba = lba.coerceIn(0, maxSectors - 1)
                let reader = imageReader
                let hex: String = try await Task.detached {
                    let src = try reader.openPickedFile(url: url)
                    defer { src.close() }
                    let offset = safeLba * secSize
                    let avail = (src.totalRawBytes - offset).coerceIn(0, secSize)
                    var buf = [UInt8](repeating: 0, count: avail)
                    var n = 0
                    if avail > 0 {
                        n = try src.readRawBytesAt(fileOffset: offset, dest: &buf, destOff: 0, length: avail)
                    }
                    let data = Array(buf.prefix(max(n, 0)))
                    return DiscUtilsEngine.formatSectorHexDump(data: data, baseOffset: offset, maxBytes: min(n, 512))
                }.value
                discUtilsSectorLba = safeLba
                discUtilsSectorHex = hex
            } catch {
                discUtilsStatus = "Sector read error: \(error.friendlyMessage)"
            }
        }
    }

    func extractDiscUtilsSector0(folder: URL?) {
        guard let url = discUtilsSourceURL else { return }
        Task {
            let destination = OutputLocation.resolve(folder)
            let outName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "sector0_mbr.bin")
            let target = destination.appendingPathComponent(outName)
            do {
                let reader = imageReader
                try await Task.detached {
                    let src = try reader.openPickedFile(url: url)
                    defer { src.close() }
                    let want = min(512, src.totalRawBytes)
                    var buf = [UInt8](repeating: 0, count: max(want, 0))
                    var n = 0
                    if want > 0 {
                        n = try src.readRawBytesAt(fileOffset: 0, dest: &buf, destOff: 0, length: want)
                    }
                    let out = try FileOutputByteStream(url: target)
                    defer { try? out.close() }
                    try out.write(Array(buf.prefix(max(n, 0))))
                    try out.flush()
                }.value
                discUtilsStatus = "Extracted 512-byte Boot Sector / MBR (LBA 0) as \(outName)"
            } catch {
                try? FileManager.default.removeItem(at: target)
                discUtilsStatus = "Sector 0 extract failed: \(error.friendlyMessage)"
            }
        }
    }

    func convertDiscUtilsImgToVhd(folder: URL?) {
        guard let url = discUtilsSourceURL else { return }
        Task {
            processingMessage = "Processing..... Converting raw disk to Fixed .VHD..."
            let destination = OutputLocation.resolve(folder)
            let baseName = (discUtilsAnalysis?.filename ?? "disk").substringBeforeLast(".")
            let outName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(baseName).vhd")
            let target = destination.appendingPathComponent(outName)
            do {
                let src = try imageReader.openPickedFile(url: url)
                defer { src.close() }
                let expectedVhdBytes = ((src.totalRawBytes + 511) / 512) * 512 + 512
                let out = try FileOutputByteStream(url: target)
                do {
                    try await DiscUtilsEngine.convertRawImgToFixedVhd(source: src, output: out)
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                discUtilsStatus = "Exported Fixed Virtual Hard Disk (.vhd, \(CapacityCalculator.formatBytes(bytes: expectedVhdBytes))) as \(outName)"
            } catch {
                try? FileManager.default.removeItem(at: target)
                discUtilsStatus = "VHD conversion failed: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }

    func convertDiscUtilsVhdToImg(folder: URL?) {
        guard let url = discUtilsSourceURL else { return }
        Task {
            processingMessage = "Processing..... Extracting raw .IMG from Fixed .VHD..."
            let destination = OutputLocation.resolve(folder)
            let baseName = (discUtilsAnalysis?.filename ?? "disk").substringBeforeLast(".")
            let outName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: "\(baseName).img")
            let target = destination.appendingPathComponent(outName)
            do {
                let src = try imageReader.openPickedFile(url: url)
                defer { src.close() }
                let expectedRawBytes = max(src.totalRawBytes - 512, 0)
                let out = try FileOutputByteStream(url: target)
                do {
                    try await DiscUtilsEngine.convertFixedVhdToRawImg(source: src, output: out)
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                discUtilsStatus = "Extracted Raw Disk Image (\(CapacityCalculator.formatBytes(bytes: expectedRawBytes))) as \(outName)"
            } catch {
                try? FileManager.default.removeItem(at: target)
                discUtilsStatus = "Raw .IMG extract failed: \(error.friendlyMessage)"
            }
            processingMessage = nil
        }
    }
}
