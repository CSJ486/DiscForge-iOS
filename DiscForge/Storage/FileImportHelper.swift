import Foundation

/// Replacement for the Android SAF helper: works with security-scoped file/folder URLs.
enum FileImportHelper {

    /// Builds a `DiscFile` for a picked file URL and keeps access to it alive for the session.
    static func resolveFile(url: URL, parentId: String) -> DiscFile {
        ScopedAccessRegistry.shared.retain(url)
        let info = PickedFileInfo.describe(url)
        return DiscFile(
            id: "file_\(UUID().uuidString)",
            name: info.name,
            parentId: parentId,
            source: .externalFile(url: url, sizeBytes: info.size, displayName: info.name)
        )
    }

    /// Recursively imports a picked folder (and keeps access to the whole tree alive).
    static func importFolderTree(url: URL, targetParentId: String) async throws -> DiscFolder {
        ScopedAccessRegistry.shared.retain(url)
        let rootName = url.lastPathComponent.isEmpty ? "ImportedFolder" : url.lastPathComponent
        return try readDirectory(url: url, name: rootName, parentId: targetParentId)
    }

    private static func readDirectory(url: URL, name: String, parentId: String) throws -> DiscFolder {
        try Task.checkCancellation()
        let folderId = "dir_\(UUID().uuidString)"
        var entries = [DiscEntry]()
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .nameKey]
        let children = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        let sortedChildren = children.sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        for child in sortedChildren {
            try Task.checkCancellation()
            let values = try? child.resourceValues(forKeys: Set(keys))
            let childName = child.lastPathComponent.isEmpty ? "untitled" : child.lastPathComponent
            if values?.isDirectory == true {
                entries.append(.folder(try readDirectory(url: child, name: childName, parentId: folderId)))
            } else {
                let size = max(values?.fileSize ?? 0, 0)
                entries.append(
                    .file(
                        DiscFile(
                            id: "file_\(UUID().uuidString)",
                            name: childName,
                            parentId: folderId,
                            source: .externalFile(url: child, sizeBytes: size, displayName: childName)
                        )
                    )
                )
            }
        }
        return DiscFolder(id: folderId, name: name, parentId: parentId, children: entries)
    }

    /// Returns `desiredName` or "stem (n).ext" when a file with that name (case-insensitive) already exists.
    static func uniqueCopyFilename(inDirectory dir: URL, desiredName: String) -> String {
        let existing = Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).map { $0.lowercased() }
        )
        if !existing.contains(desiredName.lowercased()) { return desiredName }
        let hasExt = desiredName.contains(".") && !desiredName.hasPrefix(".")
        let stem = hasExt ? desiredName.substringBeforeLast(".") : desiredName
        let dotExt = hasExt ? "." + desiredName.substringAfterLast(".") : ""
        var counter = 1
        while true {
            let candidate = "\(stem) (\(counter))\(dotExt)"
            if !existing.contains(candidate.lowercased()) { return candidate }
            counter += 1
        }
    }
}
