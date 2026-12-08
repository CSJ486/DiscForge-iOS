import Foundation

/// Port of `ContentStreamResolver.kt`. Opens a sequential byte stream for any `FileContentSource`.
final class ContentStreamResolver {

    init() {}

    func openStream(source: FileContentSource) throws -> InputByteStream {
        switch source {
        case .inMemoryBytes(let bytes):
            return MemoryInputStream(bytes: bytes)

        case .localFile(let path, _):
            if !FileManager.default.isReadableFile(atPath: path) {
                throw DiscForgeError.io("Source file missing or unreadable: \(path)")
            }
            return try FileInputByteStream(url: URL(fileURLWithPath: path))

        case .externalFile(let url, _, _):
            return try FileInputByteStream(url: url)

        case .assetZipEntry(let zipAssetPath, let entryPath, _):
            let archive = try ContentStreamResolver.loadBundledResource(zipAssetPath)
            let data = try ZipArchiveReader.readEntry(named: entryPath, from: archive)
            return MemoryInputStream(bytes: data)

        case .isoExtentSlice(let url, let extentLba, let sizeBytes, _):
            let sectorSource = try FileSectorSource(url: url)
            return ExtentInputStream(source: sectorSource, extentLba: extentLba, sizeBytes: sizeBytes)

        case .localIsoExtentSlice(let filePath, let extentLba, let sizeBytes):
            let sectorSource = try FileSectorSource(path: filePath)
            return ExtentInputStream(source: sectorSource, extentLba: extentLba, sizeBytes: sizeBytes)
        }
    }

    /// Loads a file from the app bundle. `resourcePath` may contain a folder prefix
    /// (for example "templates/vcd_template.zip"); only the last component is used because
    /// the bundled resource is flattened into the app bundle root.
    static func loadBundledResource(_ resourcePath: String) throws -> [UInt8] {
        let fileName = resourcePath.substringAfterLast("/")
        let base = fileName.substringBeforeLast(".")
        let ext = fileName.substringAfterLast(".", missingDelimiterValue: "")
        guard let url = Bundle.main.url(forResource: base, withExtension: ext.isEmpty ? nil : ext) else {
            throw DiscForgeError.io("Bundled resource not found: \(resourcePath)")
        }
        do {
            return [UInt8](try Data(contentsOf: url))
        } catch {
            throw DiscForgeError.io("Unable to read bundled resource: \(resourcePath)")
        }
    }
}
