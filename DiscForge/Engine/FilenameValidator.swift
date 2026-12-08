import Foundation

enum FilenameValidator {

    static func validateTree(root: DiscFolder, fsConfig: FileSystemConfig) -> [FilenameValidationIssue] {
        var issues = [FilenameValidationIssue]()

        func visitFolder(_ folder: DiscFolder, _ depth: Int) {
            var normalizedNames: [String: Int] = [:]

            if fsConfig.usesIso9660 && fsConfig.isoLevel == .level1 && depth > 8 {
                issues.append(
                    FilenameValidationIssue(
                        entryId: folder.id,
                        originalName: folder.name,
                        suggestedName: folder.name,
                        reason: "Directory depth \(depth) exceeds ISO 9660 Level 1 limit (8 levels).",
                        severity: .warning
                    )
                )
            }

            for child in folder.children {
                let isDir = child.isFolder
                let normalized = normalizeForPrimaryFs(name: child.name, isDir: isDir, fsConfig: fsConfig)

                // Check 4GB file limit on ISO9660 Level 1/2 without UDF
                if let file = child.asFile,
                   !fsConfig.usesUdf,
                   fsConfig.usesIso9660,
                   !fsConfig.isoLevel.allowsMultiExtent,
                   file.source.sizeBytes >= 0xFFFFFFFF {
                    issues.append(
                        FilenameValidationIssue(
                            entryId: child.id,
                            originalName: child.name,
                            suggestedName: child.name,
                            reason: "File exceeds 4 GiB limit for ISO 9660 \(fsConfig.isoLevel.label). Switch to Level 3 or UDF.",
                            severity: .error
                        )
                    )
                }

                if fsConfig.usesIso9660 && !fsConfig.usesJoliet && !fsConfig.usesUdf && !fsConfig.includeRockRidge {
                    if normalized != child.name {
                        issues.append(
                            FilenameValidationIssue(
                                entryId: child.id,
                                originalName: child.name,
                                suggestedName: normalized,
                                reason: "Filename will be converted to '\(normalized)' for strict \(fsConfig.isoLevel.label).",
                                severity: .warning
                            )
                        )
                    }
                } else if fsConfig.usesJoliet && child.name.utf16.count > 64 {
                    let shortened = truncatePreservingExt(name: child.name, maxLen: 64)
                    issues.append(
                        FilenameValidationIssue(
                            entryId: child.id,
                            originalName: child.name,
                            suggestedName: shortened,
                            reason: "Filename exceeds Joliet 64-character limit and will be truncated.",
                            severity: .warning
                        )
                    )
                }

                if child.name.contains("/") || child.name.contains("\\") || child.name.contains("\u{0}") {
                    issues.append(
                        FilenameValidationIssue(
                            entryId: child.id,
                            originalName: child.name,
                            suggestedName: child.name
                                .replacingOccurrences(of: "/", with: "_")
                                .replacingOccurrences(of: "\\", with: "_"),
                            reason: "Filename contains illegal path separator characters.",
                            severity: .error
                        )
                    )
                }

                let key = normalized.uppercased()
                let count = (normalizedNames[key] ?? 0) + 1
                normalizedNames[key] = count
                if count > 1 {
                    issues.append(
                        FilenameValidationIssue(
                            entryId: child.id,
                            originalName: child.name,
                            suggestedName: "\(normalized)_\(count)",
                            reason: "Name collision detected in '\(folder.name)' after filesystem normalization.",
                            severity: .error
                        )
                    )
                }

                if let sub = child.asFolder {
                    visitFolder(sub, depth + 1)
                }
            }
        }

        visitFolder(root, 1)
        return issues
    }

    static func normalizeForPrimaryFs(name: String, isDir: Bool, fsConfig: FileSystemConfig) -> String {
        if !fsConfig.usesIso9660 {
            return takeUnits(name, 255)
        }
        switch fsConfig.isoLevel {
        case .level1:
            return toIsoLevel1Name(name: name, isDir: isDir)
        case .level2, .level3:
            return toIsoLevel2Name(name: name, isDir: isDir)
        }
    }

    static func toIsoLevel1Name(name: String, isDir: Bool) -> String {
        if isDir {
            return ifEmpty(takeUnits(cleanIsoChars(name), 8), "DIR")
        }
        let units = Array(name.utf16)
        let dotIdx = lastDotIndex(units)
        if dotIdx > 0 && dotIdx < units.count - 1 {
            let base = ifEmpty(takeUnits(cleanIsoChars(substringUnits(units, 0, dotIdx)), 8), "FILE")
            let ext = takeUnits(cleanIsoChars(substringUnits(units, dotIdx + 1, units.count)), 3)
            return ext.isEmpty ? base : "\(base).\(ext)"
        } else {
            return ifEmpty(takeUnits(cleanIsoChars(name), 8), "FILE")
        }
    }

    static func toIsoLevel2Name(name: String, isDir: Bool) -> String {
        if isDir {
            return ifEmpty(takeUnits(cleanIsoChars(name), 31), "DIR")
        }
        let units = Array(name.utf16)
        let dotIdx = lastDotIndex(units)
        if dotIdx > 0 && dotIdx < units.count - 1 {
            let ext = takeUnits(cleanIsoChars(substringUnits(units, dotIdx + 1, units.count)), 8)
            let maxBase = (30 - ext.utf16.count).coerceAtLeast(1)
            let base = ifEmpty(takeUnits(cleanIsoChars(substringUnits(units, 0, dotIdx)), maxBase), "FILE")
            return "\(base).\(ext)"
        } else {
            return ifEmpty(takeUnits(cleanIsoChars(name), 31), "FILE")
        }
    }

    static func toJolietName(name: String) -> String {
        var sanitized = [UInt16]()
        for unit in name.utf16 {
            switch unit {
            case 0x2A, 0x2F, 0x3A, 0x3B, 0x3F, 0x5C: // * / : ; ? \
                sanitized.append(0x5F)
            default:
                sanitized.append(unit)
            }
        }
        let text = String(decoding: sanitized, as: UTF16.self)
        return ifEmpty(truncatePreservingExt(name: text, maxLen: 64), "ITEM")
    }

    private static func truncatePreservingExt(name: String, maxLen: Int) -> String {
        let units = Array(name.utf16)
        if units.count <= maxLen { return name }
        let dotIdx = lastDotIndex(units)
        if dotIdx > 0 && units.count - dotIdx <= 10 {
            let ext = substringUnits(units, dotIdx, units.count)
            let baseLen = (maxLen - (units.count - dotIdx)).coerceAtLeast(1)
            return substringUnits(units, 0, baseLen) + ext
        } else {
            return takeUnits(name, maxLen)
        }
    }

    // MARK: - UTF-16 helpers (Kotlin String indices are UTF-16 based)

    /// Upper-cases and replaces every UTF-16 unit that is not A-Z, 0-9 or '_' with '_'.
    private static func cleanIsoChars(_ text: String) -> String {
        var out = [UInt16]()
        for unit in text.uppercased().utf16 {
            let isUpper = unit >= 0x41 && unit <= 0x5A
            let isDigit = unit >= 0x30 && unit <= 0x39
            if isUpper || isDigit || unit == 0x5F {
                out.append(unit)
            } else {
                out.append(0x5F)
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static func lastDotIndex(_ units: [UInt16]) -> Int {
        var i = units.count - 1
        while i >= 0 {
            if units[i] == 0x2E { return i }
            i -= 1
        }
        return -1
    }

    private static func substringUnits(_ units: [UInt16], _ from: Int, _ to: Int) -> String {
        if from >= to { return "" }
        return String(decoding: units[from..<to], as: UTF16.self)
    }

    private static func takeUnits(_ text: String, _ n: Int) -> String {
        let units = Array(text.utf16)
        if units.count <= n { return text }
        return substringUnits(units, 0, max(n, 0))
    }

    private static func ifEmpty(_ text: String, _ defaultValue: String) -> String {
        return text.isEmpty ? defaultValue : text
    }
}
