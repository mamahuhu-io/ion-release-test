import Foundation
import Testing
@testable import Ghostty

private actor DropBrowserService: SFTPBrowserService {
    func realPath(_ path: SFTPPath) async throws -> SFTPPath { path }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] { [] }
    func close() async {}
}

@MainActor
struct SFTPDroppedUploadTests {
    private let factory = SFTPTestSessionFactory()
    private func temporary() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/ion-drop-test-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<5000 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }
    private func prepared(_ urls: [URL]) throws -> SFTPDroppedUpload {
        try .prepare(urls, session: factory.ready(alias: "drop"), directory: SFTPPath("/target"), access: SFTPDropAccess(urls))
    }
    private func browser(_ queue: SFTPTransferQueue) async throws -> SFTPBrowserModel {
        let model = SFTPBrowserModel(session: factory.ready(alias: "drop"), queue: queue, connect: { _ in DropBrowserService() })
        model.resumeBrowsing(); model.navigate(text: "/one")
        try await waitFor { !model.isLoading && model.path?.displayName == "/one" }
        return model
    }

    @Test func nativeFileURLPayloadRejectsMixedTextWebRemoteAndPromiseItems() {
        let urls = [URL(fileURLWithPath: "/tmp/中文 folder/one file.txt"), URL(fileURLWithPath: "/tmp/second.txt")]
        #expect(SFTPDropPasteboard.supportsFileURLs(urls.map(\.absoluteString)))
        // A non-file pasteboard item has no public.file-url representation; never accept only its file subset.
        for payload: [String?] in [[urls[0].absoluteString, nil], ["https://example.com/"],
                                  ["file://remote-host/a"], [nil], [], Array(repeating: urls[0].absoluteString, count: 10001)] {
            #expect(!SFTPDropPasteboard.supportsFileURLs(payload))
        }
    }

    @Test func mergesDuplicateAndNestedSourcesWithoutLosingUnicodeOrSpaces() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("中文 folder"), file = folder.appendingPathComponent("child.txt")
        let other = root.appendingPathComponent("separate file.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("child".utf8).write(to: file); try Data("other".utf8).write(to: other)
        let intent = try prepared([file, folder, other, folder])
        #expect(Set(intent.sources) == Set([folder, other]))
        #expect(intent.fileCount == 1 && intent.folderCount == 1 && intent.mergedCount == 2)
    }

    @Test func rejectsConflictingTopLevelNamesAsOneSelection() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
        let lhs = a.appendingPathComponent("Style.css"), rhs = b.appendingPathComponent("style.css")
        try Data().write(to: lhs); try Data().write(to: rhs)
        #expect(throws: (any Error).self) { try prepared([lhs, rhs]) }
    }

    @Test func rejectsWebRemoteFileURLsMissingFilesAndExcessItems() throws {
        for urls in [[URL(string: "https://example.com/a")!], [URL(string: "file://remote-host/tmp/a")!], [],
                     Array(repeating: URL(fileURLWithPath: "/tmp/a"), count: 10001)] {
            #expect(throws: (any Error).self) { try SFTPDroppedUpload.validateURLs(urls) }
        }
        #expect(throws: (any Error).self) { try prepared([URL(fileURLWithPath: "/tmp/ion-no-such-file-" + UUID().uuidString)]) }
    }

    @Test func symbolicLinksAreReportedAndNeverUsedToMergeTheirTargets() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real.txt"), link = root.appendingPathComponent("link")
        try Data("hello".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let intent = try prepared([real, link])
        #expect(intent.fileCount == 1 && intent.linkCount == 1 && intent.sources.count == 2)
        #expect(throws: (any Error).self) { try prepared([link]) }
    }

    @Test func confirmationCapturesDestinationAndMixedSourcesCreateOneBatch() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("中文 folder"), file = root.appendingPathComponent("file with spaces.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("child".utf8).write(to: folder.appendingPathComponent("child.txt")); try Data("file".utf8).write(to: file)
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        await service.configure(directories: ["/one", "/two"])
        let model = try await browser(queue)
        #expect(model.receiveDroppedURLs([folder, file]))
        try await waitFor { model.pendingDroppedUpload != nil }
        #expect(queue.batches.isEmpty && queue.jobs.isEmpty)
        #expect(await service.writes.isEmpty)
        let id = model.pendingDroppedUpload!.id
        model.navigate(text: "/two")
        try await waitFor { !model.isLoading }
        #expect(model.pendingDroppedUpload?.directory.displayName == "/one")
        model.confirmDroppedUpload(id)
        try await waitFor { queue.batches.first?.scanState.isActive == false && !queue.jobs.contains { $0.state.isActive } }
        #expect(queue.batches.count == 1 && queue.batches[0].destinationDirectory == "/one")
        #expect(await service.files["/one/中文 folder/child.txt"] == Data("child".utf8))
        #expect(await service.files["/one/file with spaces.txt"] == Data("file".utf8))
        #expect(await service.files["/two/file with spaces.txt"] == nil)
        model.shutdown()
    }

    @Test func nativeDropTargetIsCapturedBeforeResolvingPasteboardURLs() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        let queue = SFTPTransferQueue(), model = try await browser(queue)
        let directory = try #require(model.path), session = model.session
        model.navigate(text: "/two")
        try await waitFor { !model.isLoading }
        #expect(model.receiveDroppedURLs([file], directory: directory, session: session))
        try await waitFor { model.pendingDroppedUpload != nil }
        #expect(model.pendingDroppedUpload?.directory.displayName == "/one")
        model.cancelDroppedUpload()
        model.update(session: factory.ready(alias: "another-session"))
        #expect(!model.receiveDroppedURLs([file], directory: directory, session: session))
        #expect(queue.batches.isEmpty)
        model.shutdown()
    }

    @Test func cancelConfirmationReleasesSourcesAndCreatesNoTasks() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        let queue = SFTPTransferQueue(), model = try await browser(queue)
        #expect(model.receiveDroppedURLs([file]))
        try await waitFor { model.pendingDroppedUpload != nil }
        weak var access = model.pendingDroppedUpload?.access
        #expect(access != nil)
        model.cancelDroppedUpload()
        try await waitFor { access == nil }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        model.shutdown()
    }

    @Test func disconnectAndSessionReplacementInvalidatePendingConfirmation() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        for replace in [false, true] {
            let queue = SFTPTransferQueue(), model = try await browser(queue)
            #expect(model.receiveDroppedURLs([file]))
            try await waitFor { model.pendingDroppedUpload != nil }
            let id = model.pendingDroppedUpload!.id
            var session = replace ? factory.ready(alias: "same-host-new-session") : model.session
            if !replace { session.state = .disconnected }
            model.update(session: session); model.confirmDroppedUpload(id)
            #expect(model.pendingDroppedUpload == nil && queue.batches.isEmpty && queue.jobs.isEmpty)
            model.shutdown()
        }
    }

    @Test func hidingPanelCancelsPreparationAndOldResultCannotReappear() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        let queue = SFTPTransferQueue(), model = try await browser(queue)
        #expect(model.receiveDroppedURLs([file]))
        model.suspendBrowsing()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(!model.isPreparingDroppedUpload && model.pendingDroppedUpload == nil)
        #expect(!model.receiveDroppedURLs([file]) && queue.batches.isEmpty)
    }

    @Test func sourcesStayHeldWhileWaitingForOverwriteAndReleaseOnCancellation() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data("local".utf8).write(to: file)
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        await service.configure(directories: ["/one"], files: ["/one/file": Data("remote".utf8)])
        let model = try await browser(queue)
        #expect(model.receiveDroppedURLs([file]))
        try await waitFor { model.pendingDroppedUpload != nil }
        weak var access = model.pendingDroppedUpload?.access
        model.confirmDroppedUpload(model.pendingDroppedUpload!.id)
        try await waitFor { queue.jobs.first?.state == .awaitingOverwrite && queue.batches.first?.scanState == .complete }
        #expect(access != nil)
        #expect(await service.writes.isEmpty)
        queue.cancelBatch(queue.batches[0].id)
        try await waitFor { access == nil }
        #expect(await service.files["/one/file"] == Data("remote".utf8))
        model.shutdown()
    }

    @Test func fullScanSlotsRejectDropBeforeConfirmationAndCanRecover() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        let queue = SFTPTransferQueue(), model = try await browser(queue)
        let ids = try (0..<2).map { _ in
            try queue.beginScan(session: model.session, direction: .upload, sources: [], destination: "/busy") { _ in
                try await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        #expect(model.receiveDroppedURLs([file]))
        try await waitFor { !model.isPreparingDroppedUpload }
        #expect(model.pendingDroppedUpload == nil && model.operationError != nil)
        #expect(queue.batches.count == 2 && queue.jobs.isEmpty)
        ids.forEach { queue.cancelBatch($0) }
        try await waitFor { !queue.batches.contains { $0.scanState.isActive } }
        #expect(model.receiveDroppedURLs([file]))
        try await waitFor { model.pendingDroppedUpload != nil }
        model.cancelDroppedUpload(); model.shutdown()
    }

    @Test func fileRemovedAfterConfirmationIsReportedAsFailure() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file"); try Data().write(to: file)
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let model = try await browser(queue)
        #expect(model.receiveDroppedURLs([file]))
        try await waitFor { model.pendingDroppedUpload != nil }
        let id = model.pendingDroppedUpload!.id
        try FileManager.default.removeItem(at: file)
        model.confirmDroppedUpload(id)
        try await waitFor { queue.batches.first?.scanState == .failed }
        #expect(await service.writes.isEmpty)
        #expect(!queue.jobs.contains { $0.state == .completed })
        model.shutdown()
    }
}
