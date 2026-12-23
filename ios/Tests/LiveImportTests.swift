import MatKit
import UIKit
import XCTest
@testable import MatPhoto

/// Sorting an import against a real MatPhoto – the throwaway test stack, never a MatPhoto with real photos: `MATPHOTO_SERVER` + `MATPHOTO_TOKEN` and
/// `MATPHOTO_IMPORT_FOLDER`, a folder below the import folder of the library `MATPHOTO_IMPORT_LIBRARY` (default 1) with two albums or more (copies of
/// MatPhoto's samples, made unique), the library's rules rejecting screenshots (skipped without the three). The review's own code against MatPhoto's
/// answers: a file skipped, moved, a new album of it, merged, a refusal, the preview, every album skipped with a photo imported and one rejected out of
/// it while a screenshot its rule rejected waits, the start, the result, the folder waiting again. It imports one or two photos into `Import-Tests`
/// of that library; the other files wait in the folder for the next run.
final class LiveImportTests: XCTestCase {
    private struct Live {
        let api: PhotoAPI
        let library: String
        let folder: String
    }

    private func live() throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["MATPHOTO_SERVER"], !text.isEmpty, let server = MatServer.normalize(text),
              let token = environment["MATPHOTO_TOKEN"], !token.isEmpty,
              let folder = environment["MATPHOTO_IMPORT_FOLDER"], !folder.isEmpty else {
            throw XCTSkip("no test MatPhoto with a folder to import (MATPHOTO_SERVER, MATPHOTO_TOKEN, MATPHOTO_IMPORT_FOLDER)")
        }

        let library = environment["MATPHOTO_IMPORT_LIBRARY"].flatMap { $0.isEmpty ? nil : $0 } ?? "1"
        return Live(api: PhotoAPI(client: MatClient(baseURL: Account.apiBase(server), token: token)), library: library, folder: folder)
    }

    /// Reads the review until MatPhoto is done with what it works on (the analysis, the run).
    @MainActor
    private func settle(_ review: ImportReview, timeout: TimeInterval = 120) async throws {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            await review.refresh()
            if let run = review.run, !run.isWorking { return }
            try await Task.sleep(for: .seconds(1.5))
        } while Date() < end
        XCTFail("MatPhoto did not finish: \(review.run?.state ?? "nothing read")")
    }

    /// A review of the folder of its own: one left open by an earlier run goes first.
    @MainActor
    private func open(_ live: Live) async throws -> String {
        let waiting = try await live.api.importWaiting()
        let row = try XCTUnwrap(waiting.first { $0.library == live.library && $0.folder == live.folder }, "\(live.folder) waits")
        if let open = row.review {
            try await live.api.cancelImport(open)
        }

        return try await live.api.startImport(storage: live.library, path: live.folder, move: true)
    }

    /// Two devices with the same review open: what the second one decided was made on a review that is no more. MatPhoto refuses it, the person sees what the
    /// first one made of it, and nothing is imported that nobody has seen. An album that is there already is named by its place, as the picker does it.
    @MainActor
    func testTwoDevicesSortOneReviewIntoAnAlbumThatIsThere() async throws {
        let live = try live()
        let api = live.api
        let token = try await open(live)
        let one = ImportReview(token: token, api: api), two = ImportReview(token: token, api: api)
        try await settle(one)
        await two.refresh()
        try XCTSkipIf(one.run?.takesAnyAlbum != true, "an older MatPhoto: no versions of a review")
        XCTAssertGreaterThanOrEqual(one.groups.count, 2, "the folder needs two albums")

        // the first one skips an album, the second one knows nothing of it
        let (a, b) = (one.groups[0].id, one.groups[1].id)
        one.setAction("skip", of: a)
        let saved = await one.flush()
        XCTAssertTrue(saved)
        two.setAction("skip", of: b)
        let refused = await two.flush()
        XCTAssertFalse(refused, "made on a review that is no more")
        XCTAssertEqual(ImportUnsaved.shared.notice?.message, ImportReview.changedElsewhere)
        ImportUnsaved.shared.notice = nil
        XCTAssertEqual(two.group(a)?.action, "skip", "what the first one decided")
        XCTAssertNotEqual(two.group(b)?.action, "skip", "never half of each")

        // "Import" on the first one, whose review is not the one of now: it imports nothing and shows it
        two.setAction("skip", of: b)
        let again = await two.flush()
        XCTAssertTrue(again, "with the review of now it goes")
        one.start()
        while one.busy { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertEqual(one.run?.state, "review", "nothing is imported that the person has not seen")
        XCTAssertEqual(one.group(b)?.action, "skip")
        ImportUnsaved.shared.notice = nil

        // one photo into an album that is there, everything else waits
        let album = "iOS-Test \(UUID().uuidString.prefix(8))"
        try await api.createAlbum(live.library, path: album)
        for group in one.groups { one.setAction("skip", of: group.id) }
        let file = try XCTUnwrap(one.groups.flatMap(\.items).first { $0.rule == nil }?.id)
        let moved = await one.move([file], to: nil, name: "Live-Test")
        XCTAssertTrue(moved)
        let own = try XCTUnwrap(one.entry(file)?.group.id)
        one.setAction("import", of: own)
        await one.setAlbum(path: album, among: [AlbumEntry(library: live.library, path: album, photoCount: 0)], of: own)
        XCTAssertEqual(one.group(own)?.existingAlbum?.path, album)
        one.start()
        while one.busy { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertNil(ImportUnsaved.shared.notice?.message)
        try await settle(one)
        XCTAssertEqual(one.run?.state, "done", one.run?.message ?? "")
        XCTAssertEqual(one.run?.albums?.map(\.path), [album], "into the album that was there, by no other name")
        XCTAssertGreaterThan(one.run?.stillWaiting ?? 0, 0)
        try await api.trashAlbum(live.library, path: album)
    }

    @MainActor
    func testSortingAReviewAgainstMatPhoto() async throws {
        let live = try live()
        let api = live.api
        // the folder waits; a review left open by an earlier run goes first
        let token = try await open(live)
        let review = ImportReview(token: token, api: api)
        try await settle(review)
        let run = try XCTUnwrap(review.run)
        XCTAssertEqual(run.state, "review")
        XCTAssertEqual(run.inbox, true)
        XCTAssertEqual(run.canSkip, true)
        XCTAssertTrue(review.canSort)
        XCTAssertTrue(run.groups.allSatisfy { group in group.items.allSatisfy { $0.hasThumb != nil } }, "every file says whether it has a thumbnail")
        let total = review.groups.reduce(0) { $0 + $1.items.count }
        let unreadable = run.unreadable?.count ?? 0

        // two albums of photos (no rule names them): A the larger one with three or more
        let albums = review.groups.filter { group in group.items.contains { $0.rule == nil } }.sorted { $0.items.count > $1.items.count }
        XCTAssertGreaterThanOrEqual(albums.count, 2, "the folder needs two albums")
        let a = albums[0]
        let b = albums[1]
        XCTAssertGreaterThanOrEqual(a.items.count, 4)
        let files = a.items.filter { $0.rule == nil }.map(\.id)
        let (skipped, moved, alone, imported) = (files[0], files[1], files[2], files[3])

        // the preview of the viewer
        let (data, response) = try await URLSession.shared.data(for: api.importPreview(token, skipped))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertNotNil(UIImage(data: data))

        // a file skipped: saved, MatPhoto answers its fate
        review.apply(.skip, to: [skipped])
        let saved = await review.flush()
        XCTAssertTrue(saved)
        XCTAssertFalse(review.edited)
        XCTAssertEqual(review.entry(skipped)?.item.fate, "skip")

        // moved into B; a new album of one file, right after its album; merged into B
        let intoB = await review.move([moved], to: b.id)
        XCTAssertTrue(intoB)
        XCTAssertEqual(review.entry(moved)?.group.id, b.id)
        let newAlbum = await review.move([alone], to: nil, name: "Live-Test")
        XCTAssertTrue(newAlbum)
        let fresh = try XCTUnwrap(review.groups.first { $0.name == "Live-Test" })
        XCTAssertEqual(review.groups.firstIndex { $0.id == fresh.id }, review.groups.firstIndex { $0.id == a.id }.map { $0 + 1 }, "right after the album of the file")
        XCTAssertEqual(fresh.items.map(\.id), [alone])
        let merged = await review.merge(fresh.id, into: b.id)
        XCTAssertTrue(merged)
        XCTAssertNil(review.group(fresh.id))
        XCTAssertEqual(review.entry(alone)?.group.id, b.id)
        XCTAssertEqual(review.entry(skipped)?.item.fate, "skip", "a moved review keeps the fate of a file")

        // a refusal says MatPhoto's words and changes nothing
        let itself = await review.merge(b.id, into: b.id)
        XCTAssertFalse(itself)
        XCTAssertFalse((review.failure ?? "").isEmpty)
        review.failure = nil
        XCTAssertNotNil(review.group(b.id))

        // every album skipped: a photo imported out of its album is imported; a screenshot its rule rejected waits with its album, one the person
        // rejects is imported (rejected)
        for group in review.groups {
            review.setAction("skip", of: group.id)
        }
        review.apply(.include, to: [imported])
        let ruled = review.groups.flatMap { group in group.items.filter(\.ruleGave).map { (item: $0, group: group.id) } }
        let rejected = ruled.count > 1 ? ruled[1].item.id : nil
        if let rejected {
            review.apply(.reject, to: [rejected])
        }
        review.setTargetFolder("Import-Tests")
        XCTAssertTrue(review.canStart, "an import folder starts with every album skipped")
        let decided = await review.flush()
        XCTAssertTrue(decided)
        // what MatPhoto saved, as the review shows it
        let (importedFile, importedGroup) = try XCTUnwrap(review.entry(imported))
        XCTAssertFalse(importedGroup.include)
        XCTAssertEqual(importedGroup.fate(of: importedFile), "import")
        if let first = ruled.first, let entry = review.entry(first.item.id) {
            XCTAssertEqual(entry.group.fate(of: entry.item), "skip", "a fate its rule gave waits with the album")
        }
        if let rejected, let entry = review.entry(rejected) {
            XCTAssertEqual(entry.item.rule?.dismissed, true)
            XCTAssertEqual(entry.group.fate(of: entry.item), "reject")
        }

        review.start()
        while review.busy {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertNil(review.failure)
        try await settle(review)
        let done = try XCTUnwrap(review.run)
        XCTAssertEqual(done.state, "done", done.message ?? "")
        let expected = rejected == nil ? 1 : 2
        XCTAssertEqual(done.imported, expected)
        XCTAssertEqual(done.rejected ?? 0, expected - 1)
        XCTAssertEqual(done.stillWaiting, total - expected + unreadable)

        // the folder waits again with what was not imported, no review open
        let waitingAfter = try await api.importWaiting()
        let after = try XCTUnwrap(waitingAfter.first { $0.library == live.library && $0.folder == live.folder })
        XCTAssertEqual(after.count, total - expected + unreadable)
        XCTAssertNil(after.review)
    }
}
