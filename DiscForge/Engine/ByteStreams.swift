import Foundation

// MARK: - Stream protocols (replacement for java.io.InputStream / OutputStream)

protocol InputByteStream: AnyObject {
    /// Reads up to `maxLength` bytes. An empty array means end of stream.
    func read(maxLength: Int) throws -> [UInt8]
    func close()
}

extension InputByteStream {
    /// Reads until `count` bytes were collected or the stream ended (Kotlin `readNBytes`).
    func readFully(count: Int) throws -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(max(0, min(count, 1 << 20)))
        while out.count < count {
            let chunk = try read(maxLength: count - out.count)
            if chunk.isEmpty { break }
            out.append(contentsOf: chunk)
        }
        return out
    }

    /// Reads the remainder of the stream (Kotlin `readBytes`).
    func readAll() throws -> [UInt8] {
        var out = [UInt8]()
        while true {
            let chunk = try read(maxLength: 64 * 1024)
            if chunk.isEmpty { break }
            out.append(contentsOf: chunk)
        }
        return out
    }

    /// Skips up to `count` bytes and returns how many were really skipped.
    func skipBytes(count: Int) throws -> Int {
        var skipped = 0
        while skipped < count {
            let chunk = try read(maxLength: min(64 * 1024, count - skipped))
            if chunk.isEmpty { break }
            skipped += chunk.count
        }
        return skipped
    }
}

protocol OutputByteStream: AnyObject {
    func write(_ bytes: [UInt8]) throws
    /// Writes `length` bytes of `bytes` starting at `offset`.
    func write(_ bytes: [UInt8], offset: Int, length: Int) throws
    func flush() throws
    func close() throws
}

// MARK: - In-memory streams

final class MemoryInputStream: InputByteStream {
    private let bytes: [UInt8]
    private var position = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    func read(maxLength: Int) throws -> [UInt8] {
        if position >= bytes.count || maxLength <= 0 { return [] }
        let end = min(bytes.count, position + maxLength)
        let chunk = Array(bytes[position..<end])
        position = end
        return chunk
    }

    func close() {}
}

final class MemoryOutputStream: OutputByteStream {
    private(set) var bytes = [UInt8]()

    init() {}

    func write(_ bytes: [UInt8]) throws {
        self.bytes.append(contentsOf: bytes)
    }

    func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
        if length <= 0 { return }
        self.bytes.append(contentsOf: bytes[offset..<(offset + length)])
    }

    func flush() throws {}
    func close() throws {}
}

// MARK: - File streams

final class FileInputByteStream: InputByteStream {
    private var handle: FileHandle?
    private var scopedURL: URL?

    /// Opens `url` for reading. Security-scoped access is started for the lifetime of the stream
    /// when the URL requires it (document picker URLs).
    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            self.handle = try FileHandle(forReadingFrom: url)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DiscForgeError.io("Source file missing or unreadable: \(url.lastPathComponent)")
        }
        self.scopedURL = scoped ? url : nil
    }

    func read(maxLength: Int) throws -> [UInt8] {
        guard let handle = handle, maxLength > 0 else { return [] }
        do {
            guard let data = try handle.read(upToCount: maxLength) else { return [] }
            return [UInt8](data)
        } catch {
            throw DiscForgeError.io("Read failed: \(error.friendlyMessage)")
        }
    }

    func close() {
        if let handle = handle {
            try? handle.close()
        }
        handle = nil
        if let url = scopedURL {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURL = nil
    }

    deinit {
        close()
    }
}

final class FileOutputByteStream: OutputByteStream {
    private var handle: FileHandle?
    private var scopedURL: URL?

    /// Creates (or truncates) the file at `url` and opens it for writing.
    /// Security-scoped access is started for the lifetime of the stream when required.
    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            if !fm.createFile(atPath: url.path, contents: nil) {
                if scoped { url.stopAccessingSecurityScopedResource() }
                throw DiscForgeError.io("Unable to create destination file: \(url.lastPathComponent)")
            }
        }
        do {
            let fh = try FileHandle(forWritingTo: url)
            try fh.truncate(atOffset: 0)
            self.handle = fh
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw DiscForgeError.io("Unable to open destination file: \(url.lastPathComponent)")
        }
        self.scopedURL = scoped ? url : nil
    }

    func write(_ bytes: [UInt8]) throws {
        guard let handle = handle else { throw DiscForgeError.io("Output stream is closed") }
        if bytes.isEmpty { return }
        do {
            try handle.write(contentsOf: Data(bytes))
        } catch {
            throw DiscForgeError.io("Write failed: \(error.friendlyMessage)")
        }
    }

    func write(_ bytes: [UInt8], offset: Int, length: Int) throws {
        if length <= 0 { return }
        if offset == 0 && length == bytes.count {
            try write(bytes)
        } else {
            try write(Array(bytes[offset..<(offset + length)]))
        }
    }

    func flush() throws {
        guard let handle = handle else { return }
        do {
            try handle.synchronize()
        } catch {
            // Some file providers do not support fsync; data was already handed to the OS.
        }
    }

    func close() throws {
        if let handle = handle {
            try? handle.close()
        }
        handle = nil
        if let url = scopedURL {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURL = nil
    }

    deinit {
        try? close()
    }
}

// MARK: - Security scoped access

/// Keeps security-scoped access open for URLs returned by the document picker so that
/// `FileContentSource.externalFile` entries can be read later (during image creation).
final class ScopedAccessRegistry: @unchecked Sendable {
    static let shared = ScopedAccessRegistry()

    private let lock = NSLock()
    private var retained: [String: URL] = [:]

    private init() {}

    /// Starts and retains access to `url` (and everything below it when it is a folder).
    func retain(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        let key = url.absoluteString
        if retained[key] != nil { return }
        if url.startAccessingSecurityScopedResource() {
            retained[key] = url
        }
    }

    func releaseAll() {
        lock.lock()
        defer { lock.unlock() }
        for (_, url) in retained {
            url.stopAccessingSecurityScopedResource()
        }
        retained.removeAll()
    }
}

/// Runs `body` with security-scoped access to `url` (used for export destinations).
func withSecurityScopedAccess<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
    return try body()
}

// MARK: - Display name / size lookup for picked files

enum PickedFileInfo {
    /// Display name and byte size of a file URL (size -> 0 when unknown).
    static func describe(_ url: URL) -> (name: String, size: Int) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let name = url.lastPathComponent.isEmpty ? "imported_file" : url.lastPathComponent
        var size = 0
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let fileSize = values.fileSize {
            size = fileSize
        }
        return (name, size)
    }
}
