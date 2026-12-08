import XCTest
@testable import DiscForge

final class DiscForgeEngineTests: XCTestCase {
    func testAppSettingsCodableRoundTrip() throws {
        let original = AppSettings(
            themeMode: .dark,
            defaultFileSystemPreset: .udfOnly,
            defaultMediaPreset: .dvd9,
            preserveLegacyVcdFiles: false,
            confirmOverwrite: false,
            verifyAfterWrite: true,
            notifyWithDefaultSound: false,
            showBackgroundProgressNotification: true,
            keepAliveForegroundService: false
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)

        XCTAssertEqual(decoded, original)
    }

    func testSectorHexDumpRendersPrintableAsciiAndReplacesControlBytes() {
        let dump = DiscUtilsEngine.formatSectorHexDump(
            data: [0x41, 0x00, 0x7E, 0x7F],
            maxBytes: 4
        )

        XCTAssertTrue(dump.contains("|A.~.|"))
    }

    func testLittleEndianIntegerRoundTrip() {
        var bytes = [UInt8](repeating: 0, count: 8)
        BinaryPrimitives.putU32LE(buf: &bytes, offset: 0, value: 0x12345678)
        BinaryPrimitives.putU16LE(buf: &bytes, offset: 4, value: 0xABCD)

        XCTAssertEqual(BinaryPrimitives.getU32LE(buf: bytes, offset: 0), 0x12345678)
        XCTAssertEqual(bytes[4], 0xCD)
        XCTAssertEqual(bytes[5], 0xAB)
    }

    func testIsoLevelOneFilenameNormalization() {
        let config = FileSystemConfig(
            preset: .iso9660,
            isoLevel: .level1,
            includeJoliet: false
        )

        let normalized = FilenameValidator.normalizeForPrimaryFs(
            name: "hello-world.txt",
            isDir: false,
            fsConfig: config
        )

        XCTAssertEqual(normalized, "HELLO_WO.TXT")
    }

    func testJolietFilenameSanitization() {
        XCTAssertEqual(FilenameValidator.toJolietName(name: "my:file?.txt"), "my_file_.txt")
    }

    func testStandardFloppyImageCapacities() {
        XCTAssertEqual(FloppyPreset.floppy360K.totalBytes, 368_640)
        XCTAssertEqual(FloppyPreset.floppy720K.totalBytes, 737_280)
        XCTAssertEqual(FloppyPreset.floppy120M.totalBytes, 1_228_800)
        XCTAssertEqual(FloppyPreset.floppy144M.totalBytes, 1_474_560)
        XCTAssertEqual(FloppyPreset.floppy168MDmf.totalBytes, 1_720_320)
        XCTAssertEqual(FloppyPreset.floppy288M.totalBytes, 2_949_120)
    }

    func testCustomFloppyGeometryIsClampedToSupportedRange() {
        let geometry = FloppyDiskEngine.geometryFromPreset(
            preset: .custom,
            customTracks: 999,
            customHeads: 3,
            customSpt: 99
        )

        XCTAssertEqual(geometry.tracks, 160)
        XCTAssertEqual(geometry.heads, 2)
        XCTAssertEqual(geometry.sectorsPerTrack, 36)
        XCTAssertEqual(geometry.totalSectors, 11_520)
    }

    func testHexEncodingUsesLowercaseTwoDigitBytes() {
        XCTAssertEqual([UInt8](arrayLiteral: 0x00, 0x0A, 0xAB, 0xFF).toHex(), "000aabff")
    }

    func testUdfRevisionCodesAndDescriptors() {
        XCTAssertEqual(UdfRevision.rev102.code, 0x0102)
        XCTAssertEqual(UdfRevision.rev150.code, 0x0150)
        XCTAssertEqual(UdfRevision.rev200.code, 0x0200)
        XCTAssertEqual(UdfRevision.rev201.code, 0x0201)
        XCTAssertEqual(UdfRevision.rev250.code, 0x0250)
        XCTAssertEqual(UdfRevision.rev260.code, 0x0260)
        XCTAssertEqual(UdfRevision.rev102.nsrDescriptor, "NSR02")
        XCTAssertEqual(UdfRevision.rev260.nsrDescriptor, "NSR03")
    }

    func testFilesystemPresetFlagsForUdfAndJoliet() {
        XCTAssertTrue(FileSystemPreset.udfOnly.hasUdf)
        XCTAssertFalse(FileSystemPreset.udfOnly.hasIso9660)
        XCTAssertTrue(FileSystemPreset.iso9660JolietUdf.hasIso9660)
        XCTAssertTrue(FileSystemPreset.iso9660JolietUdf.hasJoliet)
        XCTAssertTrue(FileSystemPreset.iso9660JolietUdf.hasUdf)
    }

    func testImageConversionExtensions() {
        XCTAssertEqual(DiscConvertFormat.iso.fileExtension, "iso")
        XCTAssertEqual(DiscConvertFormat.binCue.fileExtension, "bin")
        XCTAssertEqual(DiscConvertFormat.mdfMds.fileExtension, "mdf")
        XCTAssertEqual(DiscConvertFormat.imgRaw.fileExtension, "img")
    }
}
