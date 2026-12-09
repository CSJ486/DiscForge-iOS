import Foundation

/// Cancellable, percent-reporting explorer tasks: single-file / batch extraction and ZIP archiving.
extension DiscForgeViewModel {

    func cancelExplorerTask() {
        activeExplorerTask?.cancel()
    }

    func publishExplorerTask(
        title: String,
        detail: String,
        percent: Int = 0,
        completedItems: Int = 0,
        totalItems: Int = 0,
        bytesProcessed: Int = 0,
        totalBytes: Int = 0,
        isRunning: Bool = true,
        isCompleted: Bool = false,
        isError: Bool = false
    ) {
        explorerTaskProgress = ExplorerTaskProgress(
            title: title,
            detail: detail,
            percent: percent,
            completedItems: completedItems,
            totalItems: totalItems,
            bytesProcessed: bytesProcessed,
            totalBytes: totalBytes,
            isRunning: isRunning,
            isCompleted: isCompleted,
            isError: isError
        )
    }

    private func resolveExtractionTargets(
        inspected: ImageInspectionResult,
        folderPrefix: String?,
        selectedPaths: Set<String>?
    ) -> [InspectedDiscEntry] {
        if let selected = selectedPaths, !selected.isEmpty {
            return imageReader.resolveSelectedEntries(allEntries: inspected.entries, selectedPaths: selected)
        }
        if let prefix = folderPrefix {
            return inspected.entries.filter { $0.path == prefix || $0.path.hasPrefix(prefix + "/") }
        }
        return inspected.entries
    }

    private func extractionLabel(inspected: ImageInspectionResult, folderPrefix: String?, selectedPaths: Set<String>?) -> String {
        if let selected = selectedPaths, !selected.isEmpty { return "\(selected.count) selected item(s)" }
        if let prefix = folderPrefix { return prefix }
        return inspected.filename
    }

    // MARK: - Single file

    func extractSingleFile(_ entry: InspectedDiscEntry, folder: URL?) {
        guard let source = activeSectorSource else { return }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let destination = OutputLocation.resolve(folder)
            let finalName = FileImportHelper.uniqueCopyFilename(
                inDirectory: destination,
                desiredName: ExtractionPaths.safeFileName(entry.name)
            )
            let target = destination.appendingPathComponent(finalName)
            let total = max(entry.sizeBytes, 1)
            let entryName = entry.name
            let entrySize = entry.sizeBytes
            extractionProgress = "Extracting \(entryName) (0%)..."
            publishExplorerTask(title: "Extracting File", detail: entryName, totalItems: 1, totalBytes: entrySize)
            let reader = imageReader
            let throttle = ProgressThrottle(intervalMs: 60)
            do {
                let out = try FileOutputByteStream(url: target)
                do {
                    try await reader.extractEntryToStream(source: source, entry: entry, output: out) { [weak self] done, _ in
                        let pct = min(max(Int(Double(done) / Double(total) * 100.0), 0), 100)
                        if throttle.shouldUpdate(force: pct >= 100) {
                            let detail = "\(entryName) (\(CapacityCalculator.formatBytes(bytes: done)) / \(CapacityCalculator.formatBytes(bytes: entrySize)))"
                            Task { @MainActor in
                                self?.publishExplorerTask(
                                    title: "Extracting File",
                                    detail: detail,
                                    percent: pct,
                                    completedItems: pct >= 100 ? 1 : 0,
                                    totalItems: 1,
                                    bytesProcessed: done,
                                    totalBytes: entrySize
                                )
                            }
                        }
                    }
                    try Task.checkCancellation()
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
                let doneMsg = "Extracted '\(entryName)' (100%) (saved as \(finalName))"
                extractionProgress = doneMsg
                publishExplorerTask(
                    title: "Extraction Completed", detail: doneMsg, percent: 100,
                    completedItems: 1, totalItems: 1, bytesProcessed: entrySize, totalBytes: entrySize,
                    isRunning: false, isCompleted: true
                )
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: target)
                let msg = "Extraction of '\(entryName)' cancelled"
                extractionProgress = msg
                publishExplorerTask(title: "Extraction Cancelled", detail: msg, isRunning: false, isError: true)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = "Extraction failed: \(error.friendlyMessage)"
                extractionProgress = err
                publishExplorerTask(title: "Extraction Failed", detail: err, isRunning: false, isError: true)
            }
        }
    }

    // MARK: - Folder / selection

    func extractAllToFolder(_ folder: URL?, folderPrefix: String? = nil, selectedPaths: Set<String>? = nil) {
        guard let source = activeSectorSource, let inspected = inspectedImage else { return }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "extract_\(nowMillis())"
            let label = extractionLabel(inspected: inspected, folderPrefix: folderPrefix, selectedPaths: selectedPaths)
            beginBackgroundTask(taskId: taskId, title: "Extracting \(label)", message: "Preparing extraction (0%)...")
            publishExplorerTask(title: "Extracting \(label)", detail: "Scanning disc entries...")
            do {
                let destination = OutputLocation.resolve(folder)
                let targetEntries = resolveExtractionTargets(inspected: inspected, folderPrefix: folderPrefix, selectedPaths: selectedPaths)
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
                var totalAllBytes = 0
                for f in files { totalAllBytes += max(f.sizeBytes, 0) }
                for dir in dirs {
                    try Task.checkCancellation()
                    let rel = relative(dir.path)
                    if !rel.isEmpty {
                        _ = try ExtractionPaths.ensureSubfolder(base: destination, rel: rel)
                    }
                }

                var batchAction: FileConflictAction? = nil
                var extractedCount = 0
                var cancelledFile: String? = nil
                var completedBytesBeforeFile = 0
                let reader = imageReader
                let throttle = ProgressThrottle(intervalMs: 60)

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

                    let fileName = file.name
                    let fileCount = files.count
                    let baseBytes = completedBytesBeforeFile
                    let publish: (Int, Bool) -> Void = { [weak self] doneInFile, force in
                        let overall = baseBytes + doneInFile
                        let pct: Int
                        if totalAllBytes > 0 {
                            pct = min(max(Int(Double(overall) / Double(totalAllBytes) * 100.0), 0), 100)
                        } else {
                            pct = min(max(Int(Double(index + 1) / Double(max(fileCount, 1)) * 100.0), 0), 100)
                        }
                        if throttle.shouldUpdate(force: force) {
                            let detail = "(\(index + 1)/\(fileCount)) \(fileName)"
                            Task { @MainActor in
                                guard let self else { return }
                                self.extractionProgress = "Extracting (\(pct)%): \(detail)"
                                self.publishExplorerTask(
                                    title: "Extracting \(label)", detail: detail, percent: pct,
                                    completedItems: index, totalItems: fileCount,
                                    bytesProcessed: overall, totalBytes: totalAllBytes
                                )
                                self.updateBackgroundTaskProgress(taskId: taskId, detail: "(\(pct)%) \(detail)", progressFloat: Float(pct) / 100)
                            }
                        }
                    }
                    publish(0, true)

                    var outName = safeName
                    if existing && chosenAction == .copy {
                        outName = FileImportHelper.uniqueCopyFilename(inDirectory: parentDir, desiredName: safeName)
                    }
                    let outURL = parentDir.appendingPathComponent(outName)
                    let out = try FileOutputByteStream(url: outURL)
                    do {
                        try await reader.extractEntryToStream(source: source, entry: file, output: out) { done, _ in
                            publish(done, false)
                        }
                        try Task.checkCancellation()
                        try out.close()
                    } catch {
                        try? out.close()
                        try? FileManager.default.removeItem(at: outURL)
                        throw error
                    }
                    completedBytesBeforeFile += max(file.sizeBytes, 0)
                    extractedCount += 1
                }

                if let cancelled = cancelledFile {
                    let cancelMsg = "Extraction cancelled: '\(cancelled)' already exists (\(extractedCount)/\(files.count) written)"
                    extractionProgress = cancelMsg
                    publishExplorerTask(
                        title: "Extraction Cancelled", detail: cancelMsg,
                        completedItems: extractedCount, totalItems: files.count,
                        bytesProcessed: completedBytesBeforeFile, totalBytes: totalAllBytes,
                        isRunning: false, isError: true
                    )
                    finishBackgroundTask(taskId: taskId, title: "Extraction Cancelled", message: cancelMsg, isSuccess: false)
                } else {
                    let doneMsg = "Extracted \(extractedCount) file(s) successfully (100%)"
                    extractionProgress = doneMsg
                    publishExplorerTask(
                        title: "Extraction Completed", detail: doneMsg, percent: 100,
                        completedItems: extractedCount, totalItems: files.count,
                        bytesProcessed: totalAllBytes, totalBytes: totalAllBytes,
                        isRunning: false, isCompleted: true
                    )
                    finishBackgroundTask(taskId: taskId, title: "Extraction Completed", message: doneMsg, isSuccess: true)
                }
            } catch is CancellationError {
                let cancelMsg = "Extraction cancelled by user"
                extractionProgress = cancelMsg
                publishExplorerTask(title: "Extraction Cancelled", detail: cancelMsg, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Extraction Cancelled", message: cancelMsg, isSuccess: false)
            } catch {
                let err = error.friendlyMessage
                extractionProgress = "Extraction error: \(err)"
                publishExplorerTask(title: "Extraction Failed", detail: err, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "Extraction Failed", message: err, isSuccess: false)
            }
        }
    }

    // MARK: - ZIP archive

    func extractEntriesToZip(
        folder: URL?,
        zipName: String,
        folderPrefix: String? = nil,
        selectedPaths: Set<String>? = nil
    ) {
        guard let source = activeSectorSource, let inspected = inspectedImage else { return }
        activeExplorerTask?.cancel()
        activeExplorerTask = Task { [weak self] in
            guard let self else { return }
            let taskId = "extract_zip_\(nowMillis())"
            let label = extractionLabel(inspected: inspected, folderPrefix: folderPrefix, selectedPaths: selectedPaths)
            beginBackgroundTask(taskId: taskId, title: "Archiving \(label) to .ZIP", message: "Archiving disc files (0%)...")
            publishExplorerTask(title: "Creating .ZIP Archive", detail: "Preparing \(label)...")

            let destination = OutputLocation.resolve(folder)
            let finalName = FileImportHelper.uniqueCopyFilename(inDirectory: destination, desiredName: zipName)
            let target = destination.appendingPathComponent(finalName)
            do {
                let targetEntries = resolveExtractionTargets(inspected: inspected, folderPrefix: folderPrefix, selectedPaths: selectedPaths)
                if targetEntries.isEmpty {
                    throw DiscForgeError.invalidState("No matching files or folders selected.")
                }
                let fileCountTotal = targetEntries.filter { !$0.isDirectory }.count
                var totalBytesAll = 0
                for e in targetEntries where !e.isDirectory { totalBytesAll += max(e.sizeBytes, 0) }
                let throttle = ProgressThrottle(intervalMs: 60)
                let reader = imageReader

                let out = try FileOutputByteStream(url: target)
                let compressedCount: Int
                do {
                    compressedCount = try await reader.extractEntriesToZipStream(
                        source: source,
                        entries: targetEntries,
                        output: out
                    ) { [weak self] idx, totalFiles, currentName, doneBytes, totalBytes in
                        let pct: Int
                        if totalBytes > 0 {
                            pct = min(max(Int(Double(doneBytes) / Double(totalBytes) * 100.0), 0), 100)
                        } else {
                            pct = min(max(Int(Double(idx) / Double(max(totalFiles, 1)) * 100.0), 0), 100)
                        }
                        if throttle.shouldUpdate(force: idx >= totalFiles) {
                            let detail = "(\(idx)/\(totalFiles)) \(currentName)"
                            Task { @MainActor in
                                guard let self else { return }
                                self.extractionProgress = "Archiving to .ZIP (\(pct)%): \(detail)"
                                self.publishExplorerTask(
                                    title: "Creating .ZIP Archive", detail: detail, percent: pct,
                                    completedItems: idx, totalItems: totalFiles,
                                    bytesProcessed: doneBytes, totalBytes: totalBytes
                                )
                                self.updateBackgroundTaskProgress(taskId: taskId, detail: "(\(pct)%) \(detail)", progressFloat: Float(pct) / 100)
                            }
                        }
                    }
                    try Task.checkCancellation()
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }

                let doneMsg = "Archived \(compressedCount) file(s) into \(finalName) (100%)"
                extractionProgress = doneMsg
                publishExplorerTask(
                    title: "ZIP Archive Completed", detail: doneMsg, percent: 100,
                    completedItems: fileCountTotal, totalItems: fileCountTotal,
                    bytesProcessed: totalBytesAll, totalBytes: totalBytesAll,
                    isRunning: false, isCompleted: true
                )
                finishBackgroundTask(taskId: taskId, title: "ZIP Archive Completed", message: doneMsg, isSuccess: true)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: target)
                let cancelMsg = "ZIP extraction cancelled"
                extractionProgress = cancelMsg
                publishExplorerTask(title: "ZIP Cancelled", detail: cancelMsg, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "ZIP Cancelled", message: cancelMsg, isSuccess: false)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let err = error.friendlyMessage
                extractionProgress = "ZIP error: \(err)"
                publishExplorerTask(title: "ZIP Failed", detail: err, isRunning: false, isError: true)
                finishBackgroundTask(taskId: taskId, title: "ZIP Failed", message: err, isSuccess: false)
            }
        }
    }
}
