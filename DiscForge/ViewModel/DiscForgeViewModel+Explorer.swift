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
            stopAudioTrackPreview()
            ScopedAccessRegistry.shared.retain(url)
            do {
                let resolvedName = PickedFileInfo.describe(url).name
                if resolvedName.lowercased().hasSuffix(".cue") {
                    try await openCueSheetInternal(url: url, cueName: resolvedName)
                } else {
                    pendingCueText = nil
                    pendingCueFilename = nil
                    attachedCueBinUrls.removeAll()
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
            sectorMode: sectorMode,
            copyProtectionEnabled: inspected.hasCopyProtection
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
}
