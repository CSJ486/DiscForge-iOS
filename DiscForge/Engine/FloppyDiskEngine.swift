import Foundation

struct FloppyGeometry: Equatable {
    var tracks: Int
    var heads: Int
    var sectorsPerTrack: Int
    var mediaByte: Int
    var sectorsPerCluster: Int
    var rootDirEntries: Int
    var sectorsPerFat: Int

    var totalSectors: Int { tracks * heads * sectorsPerTrack }
    var totalBytes: Int { totalSectors * 512 }
}

struct FloppyInputFile {
    var name: String
    var source: FileContentSource
}

enum FloppyDiskEngine {

    private static let SECTOR_SIZE = 512

    static func geometryFromPreset(
        preset: FloppyPreset,
        customTracks: Int = 80,
        customHeads: Int = 2,
        customSpt: Int = 18
    ) -> FloppyGeometry {
        if preset != .custom {
            return FloppyGeometry(
                tracks: preset.tracks,
                heads: preset.heads,
                sectorsPerTrack: preset.sectorsPerTrack,
                mediaByte: preset.mediaByte,
                sectorsPerCluster: preset.sectorsPerCluster,
                rootDirEntries: preset.rootDirEntries,
                sectorsPerFat: preset.sectorsPerFat
            )
        }
        let tracks = customTracks.coerceIn(40, 160)
        let heads = customHeads.coerceIn(1, 2)
        let spt = customSpt.coerceIn(8, 36)
        let totalSecs = tracks * heads * spt
        let spc = totalSecs > 3200 ? 2 : 1
        let estClusters = (totalSecs / spc).coerceAtLeast(10)
        let fatBytes = ((estClusters + 2) * 3 + 1) / 2
        let spf = ((fatBytes + SECTOR_SIZE - 1) / SECTOR_SIZE).coerceIn(1, 12)
        return FloppyGeometry(
            tracks: tracks,
            heads: heads,
            sectorsPerTrack: spt,
            mediaByte: 0xF0,
            sectorsPerCluster: spc,
            rootDirEntries: 224,
            sectorsPerFat: spf
        )
    }

    static func buildFloppyImageBytes(
        streamResolver: ContentStreamResolver?,
        geometry: FloppyGeometry,
        volumeLabel: String = "DISCFORGE",
        oemName: String = "MSDOS5.0",
        files: [FloppyInputFile] = [],
        writeBootablePromptStub: Bool = true
    ) async throws -> [UInt8] {
        let out = MemoryOutputStream()
        try await writeFloppyImage(
            streamResolver: streamResolver,
            geometry: geometry,
            volumeLabel: volumeLabel,
            oemName: oemName,
            files: files,
            writeBootablePromptStub: writeBootablePromptStub,
            outputStream: out,
            onProgress: nil
        )
        return out.bytes
    }

    static func writeFloppyImage(
        streamResolver: ContentStreamResolver?,
        geometry: FloppyGeometry,
        volumeLabel: String = "DISCFORGE",
        oemName: String = "MSDOS5.0",
        files: [FloppyInputFile] = [],
        writeBootablePromptStub: Bool = true,
        outputStream: OutputByteStream,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws {
        let totalSectors = geometry.totalSectors
        let totalBytes = geometry.totalBytes
        let cleanLabel = sanitizeFatLabel(volumeLabel)

        let rootDirSectors = ((geometry.rootDirEntries * 32) + SECTOR_SIZE - 1) / SECTOR_SIZE
        let dataStartSector = 1 + (2 * geometry.sectorsPerFat) + rootDirSectors
        let clusterBytes = geometry.sectorsPerCluster * SECTOR_SIZE
        let maxDataClusters = ((totalSectors - dataStartSector) / max(geometry.sectorsPerCluster, 1)).coerceAtLeast(0)

        let fatSizeBytes = geometry.sectorsPerFat * SECTOR_SIZE
        var fatTable = [UInt8](repeating: 0, count: fatSizeBytes)
        setFat12Entry(&fatTable, 0, 0xF00 | (geometry.mediaByte & 0xFF))
        setFat12Entry(&fatTable, 1, 0xFFF)

        var rootDirBytes = [UInt8](repeating: 0, count: rootDirSectors * SECTOR_SIZE)
        var rootSlot = 0
        let stamp = currentDosDateTime()

        if !cleanLabel.isBlank {
            BinaryPrimitives.putAsciiPadded(buf: &rootDirBytes, offset: 0, length: 11, text: cleanLabel, padByte: 0x20)
            rootDirBytes[11] = 0x08
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: 22, value: stamp.time)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: 24, value: stamp.date)
            rootSlot = 1
        }

        var dataRegionBytes = [UInt8](repeating: 0, count: (totalSectors - dataStartSector).coerceAtLeast(0) * SECTOR_SIZE)
        var usedNames = Set<String>()
        var nextCluster = 2

        for file in files {
            try Task.checkCancellation()
            if rootSlot >= geometry.rootDirEntries { break }
            let fileSize = file.source.sizeBytes
            let neededClusters = fileSize <= 0 ? 0 : (fileSize + clusterBytes - 1) / clusterBytes
            if nextCluster - 2 + neededClusters > maxDataClusters {
                throw DiscForgeError.invalidState("Floppy image capacity (\(totalBytes / 1024) KB) exceeded while adding '\(file.name)'.")
            }

            let firstCluster = neededClusters > 0 ? nextCluster : 0
            if neededClusters > 0 {
                guard let resolver = streamResolver else {
                    throw DiscForgeError.invalidState("ContentStreamResolver is required when adding files to floppy.")
                }
                var remaining = fileSize
                var clusterOffsetBytes = (firstCluster - 2) * clusterBytes
                let ins = try resolver.openStream(source: file.source)
                defer { ins.close() }
                while remaining > 0 {
                    try Task.checkCancellation()
                    let toRead = min(4096, remaining)
                    let chunk = try ins.read(maxLength: toRead)
                    let n = chunk.count
                    if n <= 0 { break }
                    if clusterOffsetBytes + n > dataRegionBytes.count {
                        throw DiscForgeError.invalidState("Floppy image capacity exceeded while adding '\(file.name)'.")
                    }
                    dataRegionBytes.copyBytes(from: chunk, sourceOffset: 0, destOffset: clusterOffsetBytes, length: n)
                    clusterOffsetBytes += n
                    remaining -= n
                }
                for c in 0..<neededClusters {
                    let curC = firstCluster + c
                    let nextC = c == neededClusters - 1 ? 0xFFF : curC + 1
                    setFat12Entry(&fatTable, curC, nextC)
                }
                nextCluster += neededClusters
            }

            let dosName83 = toUniqueFat83Name(rawName: file.name, used: &usedNames)
            let entryOff = rootSlot * 32
            rootDirBytes.copyBytes(from: dosName83, sourceOffset: 0, destOffset: entryOff, length: 11)
            let upper = file.name.uppercased()
            let attr: Int
            if upper == "IO.SYS" || upper == "MSDOS.SYS" || upper == "IBMBIO.COM" || upper == "IBMDOS.COM" {
                attr = 0x27
            } else {
                attr = 0x20
            }
            rootDirBytes[entryOff + 11] = UInt8(truncatingIfNeeded: attr)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 14, value: stamp.time)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 16, value: stamp.date)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 18, value: stamp.date)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 22, value: stamp.time)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 24, value: stamp.date)
            BinaryPrimitives.putU16LE(buf: &rootDirBytes, offset: entryOff + 26, value: firstCluster)
            BinaryPrimitives.putU32LE(buf: &rootDirBytes, offset: entryOff + 28, value: fileSize.coerceIn(0, 0xFFFF_FFFF))
            rootSlot += 1
        }

        let bootSector = buildBootSector(
            geometry: geometry,
            volumeLabel: cleanLabel,
            oemName: oemName,
            writeBootablePromptStub: writeBootablePromptStub
        )

        try outputStream.write(bootSector)
        onProgress?(512, totalBytes)
        try outputStream.write(fatTable)
        try outputStream.write(fatTable)
        try outputStream.write(rootDirBytes)

        var writtenData = 0
        let chunk = 16_384
        while writtenData < dataRegionBytes.count {
            try Task.checkCancellation()
            let len = min(chunk, dataRegionBytes.count - writtenData)
            try outputStream.write(dataRegionBytes, offset: writtenData, length: len)
            writtenData += len
            let doneBytes = dataStartSector * SECTOR_SIZE + writtenData
            onProgress?(doneBytes, totalBytes)
        }
        try outputStream.flush()
    }

    private static func buildBootSector(
        geometry: FloppyGeometry,
        volumeLabel: String,
        oemName: String,
        writeBootablePromptStub: Bool
    ) -> [UInt8] {
        var sec = [UInt8](repeating: 0, count: SECTOR_SIZE)
        sec[0] = 0xEB
        sec[1] = 0x3C
        sec[2] = 0x90
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 3, length: 8, text: oemName.isBlank ? "MSDOS5.0" : oemName, padByte: 0x20)

        BinaryPrimitives.putU16LE(buf: &sec, offset: 11, value: SECTOR_SIZE)
        sec[13] = UInt8(truncatingIfNeeded: geometry.sectorsPerCluster)
        BinaryPrimitives.putU16LE(buf: &sec, offset: 14, value: 1)
        sec[16] = 2
        BinaryPrimitives.putU16LE(buf: &sec, offset: 17, value: geometry.rootDirEntries)
        let totalSecs = geometry.totalSectors
        if totalSecs <= 0xFFFF {
            BinaryPrimitives.putU16LE(buf: &sec, offset: 19, value: totalSecs)
            BinaryPrimitives.putU32LE(buf: &sec, offset: 32, value: 0)
        } else {
            BinaryPrimitives.putU16LE(buf: &sec, offset: 19, value: 0)
            BinaryPrimitives.putU32LE(buf: &sec, offset: 32, value: totalSecs)
        }
        sec[21] = UInt8(truncatingIfNeeded: geometry.mediaByte & 0xFF)
        BinaryPrimitives.putU16LE(buf: &sec, offset: 22, value: geometry.sectorsPerFat)
        BinaryPrimitives.putU16LE(buf: &sec, offset: 24, value: geometry.sectorsPerTrack)
        BinaryPrimitives.putU16LE(buf: &sec, offset: 26, value: geometry.heads)
        BinaryPrimitives.putU32LE(buf: &sec, offset: 28, value: 0)

        sec[36] = 0x00
        sec[37] = 0x00
        sec[38] = 0x29
        let serial = (nowMillis() ^ 0x4446_5247) & 0xFFFF_FFFF
        BinaryPrimitives.putU32LE(buf: &sec, offset: 39, value: serial)
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 43, length: 11, text: volumeLabel.isBlank ? "NO NAME" : volumeLabel, padByte: 0x20)
        BinaryPrimitives.putAsciiPadded(buf: &sec, offset: 54, length: 8, text: "FAT12   ", padByte: 0x20)

        if writeBootablePromptStub {
            let msg = "\r\nDiscForge FAT12 Floppy - Non-system disk.\r\nPress any key to reboot...\r\n\u{0000}"
            let msgBytes = Array(msg.utf8)
            let codeStart = 0x3E
            var code: [UInt8] = [
                0xFA,             // cli
                0x31, 0xC0,       // xor ax, ax
                0x8E, 0xD8,       // mov ds, ax
                0xBE,             // mov si, msgOffset
                0x00, 0x00,
                0xFC,             // cld
                0xAC,             // lodsb
                0x08, 0xC0,       // or al, al
                0x74, 0x06,       // jz +6
                0xB4, 0x0E,       // mov ah, 0Eh
                0xCD, 0x10,       // int 10h
                0xEB, 0xF5,       // jmp -11
                0x30, 0xE4,       // xor ah, ah
                0xCD, 0x16,       // int 16h
                0xCD, 0x19        // int 19h
            ]
            let exactMsgAddr = 0x7C00 + codeStart + code.count
            code[6] = UInt8(truncatingIfNeeded: exactMsgAddr & 0xFF)
            code[7] = UInt8(truncatingIfNeeded: (exactMsgAddr >> 8) & 0xFF)
            sec.copyBytes(from: code, sourceOffset: 0, destOffset: codeStart, length: code.count)
            let msgLen = min(msgBytes.count, 510 - (codeStart + code.count))
            if msgLen > 0 {
                sec.copyBytes(from: msgBytes, sourceOffset: 0, destOffset: codeStart + code.count, length: msgLen)
            }
        }

        sec[510] = 0x55
        sec[511] = 0xAA
        return sec
    }

    private static func setFat12Entry(_ fat: inout [UInt8], _ cluster: Int, _ value: Int) {
        let byteOffset = cluster + (cluster >> 1)
        if cluster < 0 || byteOffset + 1 >= fat.count { return }
        let v = value & 0xFFF
        if (cluster & 1) == 0 {
            fat[byteOffset] = UInt8(truncatingIfNeeded: v & 0xFF)
            fat[byteOffset + 1] = UInt8(truncatingIfNeeded: (Int(fat[byteOffset + 1]) & 0xF0) | ((v >> 8) & 0x0F))
        } else {
            fat[byteOffset] = UInt8(truncatingIfNeeded: (Int(fat[byteOffset]) & 0x0F) | ((v & 0x0F) << 4))
            fat[byteOffset + 1] = UInt8(truncatingIfNeeded: (v >> 4) & 0xFF)
        }
    }

    private static func sanitizeFatLabel(_ input: String) -> String {
        var cleaned = ""
        for unit in input.uppercased().utf16 {
            let isUpper = unit >= 0x41 && unit <= 0x5A
            let isDigit = unit >= 0x30 && unit <= 0x39
            if isUpper || isDigit || unit == 0x5F || unit == 0x2D || unit == 0x20, let scalar = Unicode.Scalar(unit) {
                cleaned.unicodeScalars.append(scalar)
            } else {
                cleaned += "_"
            }
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines).take(11)
        return trimmed.isBlank ? "DISCFORGE" : trimmed
    }

    private static func fatSafeChar(_ unit: UInt16) -> Character {
        var u = unit
        if u >= 0x61 && u <= 0x7A { u -= 32 }
        let isUpper = u >= 0x41 && u <= 0x5A
        let isDigit = u >= 0x30 && u <= 0x39
        let isPunct = u == 0x5F || u == 0x2D || u == 0x24 || u == 0x7E || u == 0x21
        if (isUpper || isDigit || isPunct), let scalar = Unicode.Scalar(u) {
            return Character(scalar)
        }
        return "_"
    }

    private static func toUniqueFat83Name(rawName: String, used: inout Set<String>) -> [UInt8] {
        let units = Array(rawName.utf16)
        var dot = -1
        for i in stride(from: units.count - 1, through: 0, by: -1) where units[i] == 0x2E {
            dot = i
            break
        }
        let stemUnits: [UInt16] = dot > 0 ? Array(units[0..<dot]) : units
        let extUnits: [UInt16] = (dot > 0 && dot < units.count - 1) ? Array(units[(dot + 1)...]) : []
        var baseStem = String(stemUnits.map { fatSafeChar($0) }).take(8)
        if baseStem.isEmpty { baseStem = "FILE" }
        let ext = String(extUnits.map { fatSafeChar($0) }).take(3)

        var stem = baseStem
        var idx = 1
        while !used.insert("\(stem).\(ext)").inserted {
            let tag = "~\(idx)"
            stem = baseStem.take((8 - tag.count).coerceAtLeast(1)) + tag
            idx += 1
        }
        var out = [UInt8](repeating: 0x20, count: 11)
        let sb = Array(stem.utf8)
        for i in 0..<min(sb.count, 8) { out[i] = sb[i] }
        let eb = Array(ext.utf8)
        for i in 0..<min(eb.count, 3) { out[8 + i] = eb[i] }
        return out
    }

    private static func currentDosDateTime() -> (time: Int, date: Int) {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = ((comps.year ?? 1980) - 1980).coerceIn(0, 127)
        let month = (comps.month ?? 1).coerceIn(1, 12)
        let day = (comps.day ?? 1).coerceIn(1, 31)
        let hour = (comps.hour ?? 0).coerceIn(0, 23)
        let minute = (comps.minute ?? 0).coerceIn(0, 59)
        let sec = ((comps.second ?? 0) / 2).coerceIn(0, 29)
        let dosTime = (hour << 11) | (minute << 5) | sec
        let dosDate = (year << 9) | (month << 5) | day
        return (dosTime, dosDate)
    }
}
