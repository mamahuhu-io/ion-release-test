import Foundation
import Testing
@testable import Ghostty

struct SFTPProtocolTests {
    @Test func encodesBigEndianValuesWithoutLosingLargeOffsets() throws {
        var writer = SFTPWriter()
        writer.uint32(0x12345678)
        writer.uint64(0x123456789abcdef0)
        #expect(Array(writer.data.prefix(4)) == [0x12, 0x34, 0x56, 0x78])
        var reader = SFTPReader(writer.data)
        #expect(try reader.uint32() == 0x12345678)
        #expect(try reader.uint64() == 0x123456789abcdef0)
        try reader.finish()
    }

    @Test func refusesTruncatedAndOversizedStrings() {
        for bytes: [UInt8] in [[0, 0, 0], [0, 0, 0, 4, 1], [255, 255, 255, 255]] {
            var reader = SFTPReader(Data(bytes))
            #expect(throws: SFTPError.self) { try reader.string() }
        }
    }

    @Test func refusesTrailingBytesAndUnknownAttributeFlags() {
        var reader = SFTPReader(Data([0x40, 0, 0, 0]))
        #expect(throws: SFTPError.self) { try reader.attributes() }
        #expect(throws: SFTPError.self) { try SFTPReader(Data([1])).finish() }
    }

    @Test func readsDataSlicesWithNonzeroIndices() throws {
        let data = Data([9, 0, 0, 0, 1, 42]).dropFirst()
        var reader = SFTPReader(data)
        #expect(try reader.string() == Data([42]))
        try reader.finish()
    }

    @Test func preservesRawNamesAndRejectsTraversalComponents() throws {
        let raw = Data([0xff, 0xfe, 32, 39])
        let path = try SFTPPath(bytes: raw)
        #expect(path.bytes == raw)
        #expect(path.utf8String == nil)
        #expect(try SFTPPath("/home").appending(component: raw).bytes == Data("/home/".utf8) + raw)
        for name in ["../other", "..", ".", "a/b", "a\0b"] {
            #expect(throws: SFTPError.self) { try SFTPPath("/").appending(component: Data(name.utf8)) }
        }
        #expect(throws: SFTPError.self) { try SFTPPath("") }
    }

    @Test func roundTripsAttributesAnd64BitFileSizes() throws {
        let attrs = SFTPAttributes(size: 6 * 1024 * 1024 * 1024, owner: SFTPOwner(uid: 501, gid: 20),
                                   permissions: 0o040755, times: SFTPTimes(access: 10, modification: UInt32.max))
        var writer = SFTPWriter()
        writer.attributes(attrs)
        var reader = SFTPReader(writer.data)
        #expect(try reader.attributes() == attrs)
        #expect(attrs.isDirectory)
        #expect(!attrs.isRegularFile)
        #expect(attrs.modificationDate?.timeIntervalSince1970 == Double(UInt32.max))
    }

    @Test func directoryEntriesUseAttributesAndOriginalNames() throws {
        var writer = SFTPWriter()
        writer.uint32(1)
        writer.string(Data([0xff]))
        writer.string("a misleading human readable name")
        writer.attributes(SFTPAttributes(size: 9, permissions: 0o100600))
        let entries = try SFTPPacket(type: SFTPProtocol.name, payload: writer.data).entries()
        #expect(entries.first?.filename == Data([0xff]))
        #expect(entries.first?.attributes.size == 9)
        #expect(entries.first?.attributes.isRegularFile == true)
    }

    @Test func rejectsDirectoryCountsBeforeAllocatingEntries() {
        var writer = SFTPWriter()
        writer.uint32(UInt32.max)
        #expect(throws: SFTPError.self) { try SFTPPacket(type: SFTPProtocol.name, payload: writer.data).entries() }
    }

    @Test func distinguishesEOFAndPermissionErrors() {
        for code: UInt32 in [1, 3, 4] {
            var writer = SFTPWriter()
            writer.uint32(code)
            writer.string("test error")
            writer.string("")
            do {
                try SFTPPacket(type: SFTPProtocol.status, payload: writer.data).checkedStatus()
                Issue.record("Expected server error")
            } catch let error as SFTPError {
                #expect(error.isEndOfFile == (code == 1))
            } catch { Issue.record("Unexpected error") }
        }
    }

    @Test func boundsPacketsAndPlacesTemporaryUploadBesideTarget() throws {
        #expect(throws: SFTPError.self) {
            try SFTPPacket(type: 1, payload: Data(count: SFTPProtocol.maximumPacket)).encoded()
        }
        let target = try SFTPPath("/dir/a file")
        let temporary = try target.temporarySibling()
        #expect(temporary.displayName.hasPrefix("/dir/.ion-upload-"))
        #expect(temporary.displayName.hasSuffix(".part"))
        #expect(temporary != (try target.temporarySibling()))
    }
}
