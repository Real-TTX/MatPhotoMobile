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

    @MainActor
    func testSortingAReviewAgainstMatPhoto() async throws {
        let live = try live()
        let api = live.api

        // the folder waits; a review left open by an earlier run goes first
        let waiting = try await api.importWaiting()
        let row = try XCTUnwrap(waiting.first { $0.library == live.library && $0.folder == live.folder }, "\(live.folder) waits")
        if let open = row.review {
            try await api.cancelImport(open)
        }

        let token = try await api.startImport(storage: live.library, path: live.folder, move: true)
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
