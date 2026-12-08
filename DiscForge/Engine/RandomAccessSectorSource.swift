import Foundation

/// Port of the Kotlin `RandomAccessSectorSource` / `ChannelSectorSource` pair.
/// `readSector` returns 2048 logical bytes regardless of whether the image is a raw 2352 B/sector image.
protocol RandomAccessSectorSource: AnyObject {
    var totalRawBytes: Int { get }
    var logicalSectorSize: Int { get }
    var isRaw2352: Bool { get }
    func readSector(lba: Int) throws -> [UInt8]
    /// Reads up to `length` bytes into `buffer[0...]`, starting `offsetInExtent` bytes after `lba`.
    /// Returns the number of bytes read, or -1 at end of image.
    func readBytesAtLba(lba: Int, offsetInExtent: Int, buffer: inout [UInt8], length: Int) throws -> Int
    /// Reads up to `length` bytes of the underlying file into `dest[destOff...]`. Returns -1 at end of file.
    func readRawBytesAt(fileOffset: Int, dest: inout [UInt8], destOff: Int, length: Int) throws -> Int
    func close()
}

/// File-backed sector source with a small LRU block cache (Android: FileChannel based).
final class FileSectorSource: RandomAccessSectorSource {

    let totalRawBytes: Int
    let logicalSectorSize: Int = BinaryPrimitives.SECTOR_SIZE
    let isRaw2352: Bool

    private let rawMode2Offset: Int
    private let handle: FileHandle
    private let scopedURL: URL?
    private let lock = NSLock()
    private let blockSize = 65_536
    private let maxCachedBlocks = 24
    private var blockCache: [Int: [UInt8]] = [:]
    private var blockOrder: [Int] = []
    private var closed = false

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        let fh: FileHandle
        do {
            fh = try FileHandle(forReadingFrom: url)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DiscForgeError.io("Cannot open image file: \(url.lastPathComponent)")
        }

        var size = 0
        var raw = false
        var mode2Offset = 0
        do {
            let endOffset = try fh.seekToEnd()
            size = Int(endOffset)
            if size >= 2352 {
                try fh.seek(toOffset: 0)
                let probeData = try fh.read(upToCount: 24) ?? Data()
                let probe = [UInt8](probeData)
                if probe.count >= 16 {
                    var syncMatch = probe[0] == 0x00 && probe[11] == 0x00
                    if syncMatch {
                        for i in 1...10 where probe[i] != 0xFF {
                            syncMatch = false
                        }
                    }
                    raw = syncMatch
                    mode2Offset = (syncMatch && probe[15] == 0x02) ? 24 : 16
                }
            }
        } catch {
            try? fh.close()
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DiscForgeError.io("Cannot read image file: \(url.lastPathComponent)")
        }

        self.handle = fh
        self.scopedURL = scoped ? url : nil
        self.totalRawBytes = size
        self.isRaw2352 = raw
        self.rawMode2Offset = raw ? mode2Offset : 0
    }

    convenience init(path: String) throws {
        try self.init(url: URL(fileURLWithPath: path))
    }

    private func touch(_ blockIdx: Int) {
        if let idx = blockOrder.firstIndex(of: blockIdx) {
            blockOrder.remove(at: idx)
        }
        blockOrder.append(blockIdx)
    }

    private func store(_ blockIdx: Int, _ block: [UInt8]) {
        blockCache[blockIdx] = block
        touch(blockIdx)
        while blockOrder.count > maxCachedBlocks {
            let eldest = blockOrder.removeFirst()
            blockCache.removeValue(forKey: eldest)
        }
    }

    private func readRawAt(filePos: Int, dest: inout [UInt8], destOff: Int, length: Int) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw DiscForgeError.io("Image source is closed") }
        if filePos < 0 || filePos >= totalRawBytes { return -1 }
        var remaining = min(length, totalRawBytes - filePos)
        var curPos = filePos
        var outOff = destOff
        var totalRead = 0
        while remaining > 0 {
            let blockIdx = curPos / blockSize
            let inBlockOff = curPos % blockSize
            var block: [UInt8]
            if let cached = blockCache[blockIdx] {
                block = cached
                touch(blockIdx)
            } else {
                let blockStart = blockIdx * blockSize
                let toLoad = min(blockSize, totalRawBytes - blockStart)
                try handle.seek(toOffset: UInt64(blockStart))
                block = [UInt8]()
                block.reserveCapacity(toLoad)
                while block.count < toLoad {
                    guard let chunk = try handle.read(upToCount: toLoad - block.count), !chunk.isEmpty else { break }
                    block.append(contentsOf: chunk)
                }
                store(blockIdx, block)
            }
            if inBlockOff >= block.count { break }
            let copyLen = min(remaining, block.count - inBlockOff)
            dest.replaceSubrange(outOff..<(outOff + copyLen), with: block[inBlockOff..<(inBlockOff + copyLen)])
            curPos += copyLen
            outOff += copyLen
            remaining -= copyLen
            totalRead += copyLen
        }
        return totalRead == 0 ? -1 : totalRead
    }

    func readSector(lba: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: BinaryPrimitives.SECTOR_SIZE)
        let filePos = isRaw2352
            ? lba * 2352 + rawMode2Offset
            : lba * BinaryPrimitives.SECTOR_SIZE
        if filePos < 0 || filePos >= totalRawBytes {
            throw DiscForgeError.io("Sector \(lba) out of image bounds")
        }
        _ = try readRawAt(filePos: filePos, dest: &buf, destOff: 0, length: BinaryPrimitives.SECTOR_SIZE)
        return buf
    }

    func readBytesAtLba(lba: Int, offsetInExtent: Int, buffer: inout [UInt8], length: Int) throws -> Int {
        let sectorOffset = offsetInExtent / BinaryPrimitives.SECTOR_SIZE
        let byteInSector = offsetInExtent % BinaryPrimitives.SECTOR_SIZE
        let currentLba = lba + sectorOffset
        if !isRaw2352 {
            let filePos = currentLba * BinaryPrimitives.SECTOR_SIZE + byteInSector
            return try readRawAt(filePos: filePos, dest: &buffer, destOff: 0, length: length)
        } else {
            let sector = try readSector(lba: currentLba)
            let copyLen = min(length, BinaryPrimitives.SECTOR_SIZE - byteInSector)
            if copyLen > 0 {
                buffer.copyBytes(from: sector, sourceOffset: byteInSector, destOffset: 0, length: copyLen)
            }
            return copyLen
        }
    }

    func readRawBytesAt(fileOffset: Int, dest: inout [UInt8], destOff: Int, length: Int) throws -> Int {
        return try readRawAt(filePos: fileOffset, dest: &dest, destOff: destOff, length: length)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if closed { return }
        closed = true
        blockCache.removeAll()
        blockOrder.removeAll()
        try? handle.close()
        if let url = scopedURL {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        if !closed {
            try? handle.close()
            if let url = scopedURL {
                url.stopAccessingSecurityScopedResource()
            }
        }
    }
}

/// Sequential stream over the bytes of an extent inside a disc image (Kotlin `IsoImageReader.openExtentStream`).
/// Closing the stream closes the underlying sector source.
final class ExtentInputStream: InputByteStream {
    private let source: RandomAccessSectorSource
    private let extentLba: Int
    private let sizeBytes: Int
    private var offset = 0

    init(source: RandomAccessSectorSource, extentLba: Int, sizeBytes: Int) {
        self.source = source
        self.extentLba = extentLba
        self.sizeBytes = sizeBytes
    }

    func read(maxLength: Int) throws -> [UInt8] {
        if offset >= sizeBytes || maxLength <= 0 { return [] }
        let toRead = min(maxLength, sizeBytes - offset)
        var buf = [UInt8](repeating: 0, count: toRead)
        let n = try source.readBytesAtLba(lba: extentLba, offsetInExtent: offset, buffer: &buf, length: toRead)
        if n <= 0 { return [] }
        offset += n
        if n < toRead { buf.removeLast(toRead - n) }
        return buf
    }

    func close() {
        source.close()
    }
}
