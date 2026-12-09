import Foundation

/// Minimal streaming ZIP writer using STORED entries (no compression). Entry sizes and CRCs must be known
/// before the entry is written, which keeps the output valid for every unzip tool without data descriptors.
/// ZIP64 is not supported; entries and the archive must stay below 4 GiB.
final class ZipStoreWriter {
    private struct CentralRecord {
        var nameBytes: [UInt8]
        var crc: UInt32
        var size: Int
        var localHeaderOffset: Int
        var dosTime: UInt16
        var dosDate: UInt16
    }

    private let output: OutputByteStream
    private var records = [CentralRecord]()
    private var position = 0
    private var finished = false

    init(output: OutputByteStream) {
        self.output = output
    }

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let d = (year << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1)
        let t = ((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2)
        return (UInt16(truncatingIfNeeded: t), UInt16(truncatingIfNeeded: d))
    }

    private static func le16(_ v: Int) -> [UInt8] {
        return [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]
    }

    private static func le32(_ v: Int) -> [UInt8] {
        return [
            UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 24)
        ]
    }

    private func put(_ bytes: [UInt8]) throws {
        try output.write(bytes)
        position += bytes.count
    }

    /// Writes one STORED entry whose content is read from `fileURL`.
    func addEntry(name: String, fileURL: URL, size: Int, crc: UInt32) throws {
        guard size >= 0, size <= 0xFFFF_FFFF - 1_048_576, position <= 0xFFFF_FFFF - 1_048_576 else {
            throw DiscForgeError.invalidArgument("ZIP export is limited to 4 GiB: \(name)")
        }
        let nameBytes = Array(name.utf8)
        let stamp = ZipStoreWriter.dosDateTime(Date())
        let record = CentralRecord(
            nameBytes: nameBytes, crc: crc, size: size,
            localHeaderOffset: position, dosTime: stamp.time, dosDate: stamp.date
        )
        var header = [UInt8]()
        header += ZipStoreWriter.le32(0x0403_4B50)
        header += ZipStoreWriter.le16(20)
        header += ZipStoreWriter.le16(0x0800) // UTF-8 names
        header += ZipStoreWriter.le16(0) // STORED
        header += ZipStoreWriter.le16(Int(stamp.time))
        header += ZipStoreWriter.le16(Int(stamp.date))
        header += ZipStoreWriter.le32(Int(crc))
        header += ZipStoreWriter.le32(size)
        header += ZipStoreWriter.le32(size)
        header += ZipStoreWriter.le16(nameBytes.count)
        header += ZipStoreWriter.le16(0)
        header += nameBytes
        try put(header)

        let input = try FileInputByteStream(url: fileURL)
        defer { input.close() }
        var remaining = size
        while remaining > 0 {
            try Task.checkCancellation()
            let chunk = try input.read(maxLength: min(1_048_576, remaining))
            if chunk.isEmpty { throw DiscForgeError.io("Temporary export file ended early: \(name)") }
            try put(chunk)
            remaining -= chunk.count
        }
        records.append(record)
    }

    /// Writes one STORED entry from memory.
    func addEntry(name: String, data: [UInt8]) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tmp.path, contents: Data(data))
        defer { try? FileManager.default.removeItem(at: tmp) }
        try addEntry(name: name, fileURL: tmp, size: data.count, crc: Crc32.checksum(data))
    }

    func finish() throws {
        guard !finished else { return }
        finished = true
        let centralStart = position
        for r in records {
            var rec = [UInt8]()
            rec += ZipStoreWriter.le32(0x0201_4B50)
            rec += ZipStoreWriter.le16(20)
            rec += ZipStoreWriter.le16(20)
            rec += ZipStoreWriter.le16(0x0800)
            rec += ZipStoreWriter.le16(0)
            rec += ZipStoreWriter.le16(Int(r.dosTime))
            rec += ZipStoreWriter.le16(Int(r.dosDate))
            rec += ZipStoreWriter.le32(Int(r.crc))
            rec += ZipStoreWriter.le32(r.size)
            rec += ZipStoreWriter.le32(r.size)
            rec += ZipStoreWriter.le16(r.nameBytes.count)
            rec += ZipStoreWriter.le16(0)
            rec += ZipStoreWriter.le16(0)
            rec += ZipStoreWriter.le16(0)
            rec += ZipStoreWriter.le16(0)
            rec += ZipStoreWriter.le32(0)
            rec += ZipStoreWriter.le32(r.localHeaderOffset)
            rec += r.nameBytes
            try put(rec)
        }
        let centralSize = position - centralStart
        var end = [UInt8]()
        end += ZipStoreWriter.le32(0x0605_4B50)
        end += ZipStoreWriter.le16(0)
        end += ZipStoreWriter.le16(0)
        end += ZipStoreWriter.le16(records.count)
        end += ZipStoreWriter.le16(records.count)
        end += ZipStoreWriter.le32(centralSize)
        end += ZipStoreWriter.le32(centralStart)
        end += ZipStoreWriter.le16(0)
        try put(end)
        try output.flush()
    }
}
