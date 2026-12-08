import Foundation

/// Stable sort using a Kotlin-style comparator result (negative / zero / positive).
private func treeStableSort<T>(_ items: [T], ascending: Bool, compare: (T, T) -> Int) -> [T] {
    let decorated = items.enumerated().map { (index: $0.offset, element: $0.element) }
    let sorted = decorated.sorted { lhs, rhs in
        let c = compare(lhs.element, rhs.element)
        if c != 0 { return ascending ? c < 0 : c > 0 }
        return lhs.index < rhs.index
    }
    return sorted.map { $0.element }
}

enum DiscTreeManager {

    static func findFolder(root: DiscFolder, folderId: String) -> DiscFolder? {
        if root.id == folderId { return root }
        for child in root.children {
            if let sub = child.asFolder {
                if let found = findFolder(root: sub, folderId: folderId) {
                    return found
                }
            }
        }
        return nil
    }

    static func getBreadcrumbs(root: DiscFolder, targetFolderId: String) -> [DiscFolder] {
        func search(_ cur: DiscFolder, _ path: [DiscFolder]) -> [DiscFolder]? {
            let nextPath = path + [cur]
            if cur.id == targetFolderId { return nextPath }
            for child in cur.children {
                if let sub = child.asFolder {
                    if let found = search(sub, nextPath) {
                        return found
                    }
                }
            }
            return nil
        }
        return search(root, []) ?? [root]
    }

    static func getAllFolders(root: DiscFolder) -> [(first: DiscFolder, second: String)] {
        var result = [(first: DiscFolder, second: String)]()
        func walk(_ folder: DiscFolder, _ path: String) {
            result.append((first: folder, second: path))
            for child in folder.children {
                if let sub = child.asFolder {
                    let childPath = path == "/" ? "/\(sub.name)" : "\(path)/\(sub.name)"
                    walk(sub, childPath)
                }
            }
        }
        walk(root, "/")
        return result
    }

    static func addEntriesToFolder(
        root: DiscFolder,
        targetFolderId: String,
        newEntries: [DiscEntry],
        conflictAction: FileConflictAction = .overwrite,
        perEntryActions: [String: FileConflictAction] = [:]
    ) -> DiscFolder {
        if root.id == targetFolderId {
            let updated = newEntries.map { $0.withParentId(targetFolderId) }
            var copy = root
            copy.children = mergeWithConflictResolution(
                existing: root.children,
                incoming: updated,
                defaultAction: conflictAction,
                perEntryActions: perEntryActions
            )
            return copy
        }
        var copy = root
        copy.children = root.children.map { child -> DiscEntry in
            if let sub = child.asFolder {
                return .folder(addEntriesToFolder(
                    root: sub,
                    targetFolderId: targetFolderId,
                    newEntries: newEntries,
                    conflictAction: conflictAction,
                    perEntryActions: perEntryActions
                ))
            }
            return child
        }
        return copy
    }

    static func findConflictingNames(
        root: DiscFolder,
        targetFolderId: String,
        incoming: [DiscEntry]
    ) -> [String] {
        guard let folder = findFolder(root: root, folderId: targetFolderId) else { return [] }
        var seenNames = Set(folder.children.map { $0.name.lowercased() })
        var conflicts = [String]()
        for item in incoming {
            let key = item.name.lowercased()
            if !seenNames.insert(key).inserted {
                conflicts.append(item.name)
            }
        }
        return conflicts
    }

    static func findEntryInFolderByName(root: DiscFolder, folderId: String, name: String) -> DiscEntry? {
        guard let folder = findFolder(root: root, folderId: folderId) else { return nil }
        return folder.children.first { $0.name.equalsIgnoreCase(name) }
    }

    static func makeUniqueCopyName(
        existingNamesLower: Set<String>,
        desiredName: String,
        isDirectory: Bool
    ) -> String {
        if !existingNamesLower.contains(desiredName.lowercased()) { return desiredName }
        let stem: String
        let dotExt: String
        if !isDirectory && desiredName.contains(".") && !desiredName.hasPrefix(".") {
            stem = desiredName.substringBeforeLast(".")
            dotExt = "." + desiredName.substringAfterLast(".")
        } else {
            stem = desiredName
            dotExt = ""
        }
        var counter = 1
        while true {
            let candidate = "\(stem) (\(counter))\(dotExt)"
            if !existingNamesLower.contains(candidate.lowercased()) { return candidate }
            counter += 1
        }
    }

    static func createSubfolder(root: DiscFolder, parentId: String, name: String) -> DiscFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = trimmed.isEmpty ? "New Folder" : trimmed
        let newFolder = DiscFolder(
            id: "dir_\(UUID().uuidString)",
            name: cleanName,
            parentId: parentId
        )
        return addEntriesToFolder(root: root, targetFolderId: parentId, newEntries: [.folder(newFolder)])
    }

    static func removeEntry(root: DiscFolder, entryId: String) -> DiscFolder {
        var copy = root
        copy.children = root.children
            .filter { $0.id != entryId }
            .map { child -> DiscEntry in
                if let sub = child.asFolder {
                    return .folder(removeEntry(root: sub, entryId: entryId))
                }
                return child
            }
        return copy
    }

    static func renameEntry(root: DiscFolder, entryId: String, newName: String) -> DiscFolder {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return root }
        var copy = root
        copy.children = root.children.map { child -> DiscEntry in
            switch child {
            case .file(var file):
                if file.id == entryId {
                    file.name = clean
                    file.fileExtension = clean.substringAfterLast(".", missingDelimiterValue: "").uppercased()
                    return .file(file)
                }
                return child
            case .folder(var folder):
                if folder.id == entryId {
                    folder.name = clean
                    return .folder(folder)
                }
                return .folder(renameEntry(root: folder, entryId: entryId, newName: clean))
            }
        }
        return copy
    }

    static func moveEntry(root: DiscFolder, entryId: String, destinationFolderId: String) -> DiscFolder {
        if entryId == root.id || entryId == destinationFolderId { return root }
        guard let entry = findEntry(root: root, entryId: entryId) else { return root }
        if let folder = entry.asFolder, isDescendant(folder: folder, candidateId: destinationFolderId) {
            return root // Cannot move folder into itself/descendant
        }
        let withoutEntry = removeEntry(root: root, entryId: entryId)
        return addEntriesToFolder(root: withoutEntry, targetFolderId: destinationFolderId, newEntries: [entry])
    }

    static func moveEntryOrder(root: DiscFolder, parentFolderId: String, entryId: String, delta: Int) -> DiscFolder {
        if delta == 0 { return root }
        if root.id == parentFolderId {
            var list = root.children
            guard let idx = list.firstIndex(where: { $0.id == entryId }) else { return root }
            let upper = (list.count - 1).coerceAtLeast(0)
            let targetIdx = (idx + delta).coerceIn(0, upper)
            if idx != targetIdx {
                let item = list.remove(at: idx)
                list.insert(item, at: targetIdx)
                var copy = root
                copy.children = list
                return copy
            }
            return root
        }
        var copy = root
        copy.children = root.children.map { child -> DiscEntry in
            if let sub = child.asFolder {
                return .folder(moveEntryOrder(root: sub, parentFolderId: parentFolderId, entryId: entryId, delta: delta))
            }
            return child
        }
        return copy
    }

    static func searchEntries(root: DiscFolder, query: String) -> [(first: DiscEntry, second: String)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return [] }
        var matches = [(first: DiscEntry, second: String)]()
        func walk(_ folder: DiscFolder, _ path: String) {
            for child in folder.children {
                let childPath = path == "/" ? "/\(child.name)" : "\(path)/\(child.name)"
                if child.name.lowercased().contains(q) {
                    matches.append((first: child, second: childPath))
                }
                if let sub = child.asFolder {
                    walk(sub, childPath)
                }
            }
        }
        walk(root, "/")
        return matches
    }

    static func sortEntries(entries: [DiscEntry], sortField: DiscSortField, ascending: Bool) -> [DiscEntry] {
        let folders = entries.compactMap { $0.asFolder }
        let files = entries.compactMap { $0.asFile }

        let sortedFolders: [DiscFolder]
        switch sortField {
        case .name, .type:
            sortedFolders = treeStableSort(folders, ascending: ascending) {
                $0.name.lowercased().utf16CompareTo($1.name.lowercased())
            }
        case .size:
            let sizes = Dictionary(folders.map { ($0.id, computeFolderSize(folder: $0)) }, uniquingKeysWith: { first, _ in first })
            sortedFolders = treeStableSort(folders, ascending: ascending) {
                let a = sizes[$0.id] ?? 0
                let b = sizes[$1.id] ?? 0
                return a < b ? -1 : (a > b ? 1 : 0)
            }
        }

        let sortedFiles: [DiscFile]
        switch sortField {
        case .name:
            sortedFiles = treeStableSort(files, ascending: ascending) {
                $0.name.lowercased().utf16CompareTo($1.name.lowercased())
            }
        case .size:
            sortedFiles = treeStableSort(files, ascending: ascending) {
                let a = $0.source.sizeBytes
                let b = $1.source.sizeBytes
                return a < b ? -1 : (a > b ? 1 : 0)
            }
        case .type:
            sortedFiles = treeStableSort(files, ascending: ascending) {
                $0.fileExtension.utf16CompareTo($1.fileExtension)
            }
        }
        return sortedFolders.map { DiscEntry.folder($0) } + sortedFiles.map { DiscEntry.file($0) }
    }

    static func computeFolderSize(folder: DiscFolder) -> Int {
        var total = 0
        for child in folder.children {
            switch child {
            case .file(let file): total += file.source.sizeBytes
            case .folder(let sub): total += computeFolderSize(folder: sub)
            }
        }
        return total
    }

    private static func findEntry(root: DiscFolder, entryId: String) -> DiscEntry? {
        for child in root.children {
            if child.id == entryId { return child }
            if let sub = child.asFolder {
                if let found = findEntry(root: sub, entryId: entryId) {
                    return found
                }
            }
        }
        return nil
    }

    private static func isDescendant(folder: DiscFolder, candidateId: String) -> Bool {
        if folder.id == candidateId { return true }
        return folder.children.contains { child in
            if let sub = child.asFolder {
                return isDescendant(folder: sub, candidateId: candidateId)
            }
            return false
        }
    }

    private static func mergeWithConflictResolution(
        existing: [DiscEntry],
        incoming: [DiscEntry],
        defaultAction: FileConflictAction,
        perEntryActions: [String: FileConflictAction]
    ) -> [DiscEntry] {
        var result = existing
        for item in incoming {
            if let idx = result.firstIndex(where: { $0.name.equalsIgnoreCase(item.name) }) {
                let action = perEntryActions[item.name] ?? perEntryActions[item.name.lowercased()] ?? defaultAction
                switch action {
                case .overwrite:
                    result[idx] = item
                case .copy:
                    let existingNames = Set(result.map { $0.name.lowercased() })
                    let uniqueName = makeUniqueCopyName(
                        existingNamesLower: existingNames,
                        desiredName: item.name,
                        isDirectory: item.isFolder
                    )
                    switch item {
                    case .file(var file):
                        file.name = uniqueName
                        file.fileExtension = uniqueName.substringAfterLast(".", missingDelimiterValue: "").uppercased()
                        result.append(.file(file))
                    case .folder(var folder):
                        folder.name = uniqueName
                        result.append(.folder(folder))
                    }
                case .cancel:
                    // Keep existing entry unchanged
                    break
                }
            } else {
                result.append(item)
            }
        }
        return result
    }
}
