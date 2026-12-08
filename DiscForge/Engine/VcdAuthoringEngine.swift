import Foundation

enum VcdAuthoringEngine {

    static let VCD_TEMPLATE_ZIP = "templates/vcd_template.zip"
    private static let LEGACY_ROOT_FILES_UPPER: Set<String> = ["AUTORUN.INF", "VCD_PLAY.EXE", "DESKTOP.INI"]

    static func loadVcdTemplateTree(
        volumeLabel: String,
        preserveLegacyAutorunFiles: Bool
    ) throws -> DiscFolder {
        let zipBytes = try ContentStreamResolver.loadBundledResource(VCD_TEMPLATE_ZIP)
        return try loadVcdTemplateFromZipBytes(
            zipBytes: zipBytes,
            volumeLabel: volumeLabel,
            preserveLegacyAutorunFiles: preserveLegacyAutorunFiles
        )
    }

    private struct RawZipEntry {
        let path: String
        let isDirectory: Bool
        let bytes: [UInt8]
    }

    static func loadVcdTemplateFromZipBytes(
        zipBytes: [UInt8],
        volumeLabel: String,
        preserveLegacyAutorunFiles: Bool
    ) throws -> DiscFolder {
        var rawEntries = [RawZipEntry]()

        for entry in try ZipArchiveReader.readEntries(from: zipBytes) {
            let normalized = entry.name
                .replacingOccurrences(of: "\\", with: "/")
                .removePrefix("./")
                .trimmingCharacters(inString: "/")
            let isDir = entry.isDirectory || entry.name.hasSuffix("/") || entry.name.hasSuffix("\\")
            let topSegment = normalized.substringBefore("/")
            let leafName = normalized.substringAfterLast("/")
            let isJunk = normalized.isEmpty ||
                topSegment.equalsIgnoreCase("__MACOSX") ||
                leafName.equalsIgnoreCase(".DS_Store") ||
                leafName.equalsIgnoreCase("Thumbs.db")

            if !isJunk {
                rawEntries.append(RawZipEntry(path: normalized, isDirectory: isDir, bytes: isDir ? [] : entry.data))
            }
        }

        // If the user zipped a wrapper folder (e.g. "MyVcdTemplate/VCD/INFO.VCD"), strip that single prefix
        let hasDirectVcd = rawEntries.contains { $0.path.substringBefore("/").equalsIgnoreCase("VCD") }
        var topSegments = [String]()
        for raw in rawEntries {
            let top = raw.path.substringBefore("/")
            if !topSegments.contains(top) { topSegments.append(top) }
        }
        var wrapperPrefix = ""
        if !hasDirectVcd && topSegments.count == 1, let candidate = topSegments.first {
            let nestedHasVcd = rawEntries.contains { raw in
                raw.path.lowercased().hasPrefix((candidate + "/").lowercased()) &&
                    raw.path.substringAfter("/").substringBefore("/").equalsIgnoreCase("VCD")
            }
            if nestedHasVcd { wrapperPrefix = candidate + "/" }
        }

        let rootId = "root"
        var folderMap: [String: DiscFolder] = [:]
        var folderOrder = [String]()
        var childrenByParent: [String: [DiscEntry]] = [:]
        var seenFiles = Set<String>()
        childrenByParent[""] = []

        func ensureFolder(_ path: String) -> String {
            let clean = path.trimmingCharacters(inString: "/")
            if clean.isEmpty { return "" }
            if folderMap[clean] != nil { return clean }
            let parentPath = clean.substringBeforeLast("/", missingDelimiterValue: "")
            if !parentPath.isEmpty { _ = ensureFolder(parentPath) }
            let name = clean.substringAfterLast("/")
            let id = "vcd_dir_\(clean)"
            folderMap[clean] = DiscFolder(
                id: id,
                name: name,
                parentId: parentPath.isEmpty ? rootId : "vcd_dir_\(parentPath)"
            )
            folderOrder.append(clean)
            if childrenByParent[clean] == nil { childrenByParent[clean] = [] }
            return clean
        }

        var wrapperDirName = wrapperPrefix
        while wrapperDirName.hasSuffix("/") { wrapperDirName.removeLast() }

        for raw in rawEntries {
            if !wrapperDirName.isEmpty && raw.path.equalsIgnoreCase(wrapperDirName) {
                continue
            }
            var entryName = raw.path
            if !wrapperPrefix.isEmpty && raw.path.lowercased().hasPrefix(wrapperPrefix.lowercased()) {
                let units = Array(raw.path.utf16)
                let skip = wrapperPrefix.utf16.count
                let rest = skip < units.count ? String(decoding: units[skip...], as: UTF16.self) : ""
                entryName = rest.trimmingCharacters(inString: "/")
            }
            if entryName.isEmpty { continue }

            if raw.isDirectory {
                _ = ensureFolder(entryName)
            } else {
                let isLegacy = LEGACY_ROOT_FILES_UPPER.contains(entryName.uppercased())
                if !isLegacy || preserveLegacyAutorunFiles {
                    let dedupKey = entryName.lowercased()
                    if !seenFiles.insert(dedupKey).inserted { continue }

                    let parentPath = entryName.substringBeforeLast("/", missingDelimiterValue: "")
                    if !parentPath.isEmpty { _ = ensureFolder(parentPath) }
                    let fileName = entryName.substringAfterLast("/")
                    let finalBytes: [UInt8]
                    if entryName.equalsIgnoreCase("VCD/INFO.VCD") {
                        finalBytes = buildInfoVcd(volumeLabel: volumeLabel, trackCount: 0)
                    } else if entryName.equalsIgnoreCase("VCD/ENTRIES.VCD") {
                        finalBytes = buildEntriesVcd(tracks: [])
                    } else {
                        finalBytes = raw.bytes
                    }
                    let parentId = parentPath.isEmpty ? rootId : "vcd_dir_\(parentPath)"
                    let file = DiscFile(
                        id: "vcd_file_\(UUID().uuidString)",
                        name: fileName,
                        parentId: parentId,
                        source: .inMemoryBytes(bytes: finalBytes),
                        isTemplateLegacyFile: isLegacy
                    )
                    childrenByParent[parentPath, default: []].append(.file(file))
                }
            }
        }

        func assemble(_ path: String) -> DiscFolder {
            var folder: DiscFolder
            if path.isEmpty {
                folder = DiscFolder(id: rootId, name: "ROOT", parentId: nil)
            } else if let existing = folderMap[path] {
                folder = existing
            } else {
                folder = DiscFolder(id: "vcd_dir_\(path)", name: path.substringAfterLast("/"), parentId: rootId)
            }
            let subFolderPaths = folderOrder.filter { $0.substringBeforeLast("/", missingDelimiterValue: "") == path }
            let subFolders: [DiscEntry] = subFolderPaths.map { DiscEntry.folder(assemble($0)) }
            let files = childrenByParent[path] ?? []
            folder.children = subFolders + files
            return folder
        }

        return regenerateVcdControlFiles(root: assemble(""), volumeLabel: volumeLabel)
    }

    static func regenerateVcdControlFiles(
        root: DiscFolder,
        volumeLabel: String
    ) -> DiscFolder {
        var videoTracks = [DiscFile]()
        let mpegAvFolder = root.children
            .compactMap { $0.asFolder }
            .first { $0.name.equalsIgnoreCase("MPEGAV") }
        if let mpegAvFolder = mpegAvFolder {
            videoTracks = mpegAvFolder.children
                .compactMap { $0.asFile }
                .filter { DiscFormatRules.isRecognizedVcdMedia(ext: $0.fileExtension) }
        }

        let newInfo = buildInfoVcd(volumeLabel: volumeLabel, trackCount: videoTracks.count)
        let newEntries = buildEntriesVcd(tracks: videoTracks)

        var result = root
        result.children = root.children.map { child -> DiscEntry in
            guard case .folder(var vcdFolder) = child, vcdFolder.name.equalsIgnoreCase("VCD") else {
                return child
            }
            vcdFolder.children = vcdFolder.children.map { vcdItem -> DiscEntry in
                guard case .file(var vcdFile) = vcdItem else { return vcdItem }
                if vcdFile.name.equalsIgnoreCase("INFO.VCD") {
                    vcdFile.source = .inMemoryBytes(bytes: newInfo)
                    return .file(vcdFile)
                } else if vcdFile.name.equalsIgnoreCase("ENTRIES.VCD") {
                    vcdFile.source = .inMemoryBytes(bytes: newEntries)
                    return .file(vcdFile)
                }
                return vcdItem
            }
            return .folder(vcdFolder)
        }
        return result
    }

    static func evaluateVcdCompliance(
        root: DiscFolder,
        fsConfig: FileSystemConfig
    ) -> String {
        var videoCount = 0
        let mpegAv = root.children
            .compactMap { $0.asFolder }
            .first { $0.name.equalsIgnoreCase("MPEGAV") }
        if let mpegAv = mpegAv {
            videoCount = mpegAv.children
                .compactMap { $0.asFile }
                .filter { DiscFormatRules.isRecognizedVcdMedia(ext: $0.fileExtension) }
                .count
        }

        if videoCount == 0 {
            return "VCD 2.0 Folder-Layout Template (MPEGAV/ is empty; supported: .mpg, .mpeg, .dat, .avi, .m2v)"
        } else if fsConfig.outputFormat != .binCue {
            return "VCD Layout + Control Metadata (\(videoCount) track(s)), exported as Mode 1 ISO. Select BIN/CUE Mode 2 XA for hardware VCD players."
        } else {
            return "VCD 2.0 BIN/CUE Mode 2/XA Structure (\(videoCount) video track(s) indexed in ENTRIES.VCD & INFO.VCD)"
        }
    }

    private static func buildInfoVcd(volumeLabel: String, trackCount: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 2048)
        let sig = BinaryPrimitives.encodeAscii("VIDEO_CD")
        buf.copyBytes(from: sig, sourceOffset: 0, destOffset: 0, length: sig.count)
        buf[8] = 2 // VCD 2.0
        buf[9] = 0
        let upper = volumeLabel.uppercased()
        let clipped = String(decoding: Array(upper.utf16.prefix(16)), as: UTF16.self)
        let label = BinaryPrimitives.encodeAscii(clipped.padEnd(16, " "))
        let labelLen = min(label.count, 16)
        buf.copyBytes(from: label, sourceOffset: 0, destOffset: 10, length: labelLen)
        // Disc count = 1, disc seq = 1
        buf[26] = 1; buf[27] = 0
        buf[28] = 1; buf[29] = 0
        // Status flags & track count hint
        buf[30] = UInt8(truncatingIfNeeded: trackCount.coerceAtMost(99))
        return buf
    }

    private static func buildEntriesVcd(tracks: [DiscFile]) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 2048)
        let sig = BinaryPrimitives.encodeAscii("ENTRYVCD")
        buf.copyBytes(from: sig, sourceOffset: 0, destOffset: 0, length: sig.count)
        buf[8] = 2
        buf[9] = 0
        let count = tracks.count.coerceAtMost(500)
        buf[10] = UInt8(truncatingIfNeeded: count & 0xFF)
        buf[11] = UInt8(truncatingIfNeeded: (count >> 8) & 0xFF)
        var currentSector = 450 // Standard lead-in + track 1 ISO offset
        for i in 0..<count {
            let offset = 12 + i * 4
            buf[offset] = UInt8(truncatingIfNeeded: i + 2) // Track number (Track 2+)
            let minutes = (currentSector / 75) / 60
            let seconds = (currentSector / 75) % 60
            let frames = currentSector % 75
            buf[offset + 1] = BinaryPrimitives.intToBcd(value: minutes)
            buf[offset + 2] = BinaryPrimitives.intToBcd(value: seconds)
            buf[offset + 3] = BinaryPrimitives.intToBcd(value: frames)
            let trackSectors = ((tracks[i].source.sizeBytes + 2323) / 2324).coerceAtLeast(150)
            currentSector += trackSectors
        }
        return buf
    }
}
