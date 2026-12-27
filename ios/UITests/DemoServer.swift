import Foundation
import Network
import UIKit

/// A MatPhoto with an invented library, inside the runner of the UI tests: pages can be looked at without a server (`LayoutTests`). It answers what the app asks
/// (`/api/apps/v1`, the shapes of `PhotoAPI`), draws its pictures itself and keeps changes only as long as the test runs. It listens on this simulator alone.
final class DemoServer: @unchecked Sendable {
    /// The libraries by their ids: the second one with a name that is too long for any bar.
    var names = ["a": "Familie", "b": "Archiv"]

    private let lock = NSLock()
    private let pictures = NSCache<NSString, NSData>()
    private var listener: NWListener?
    private var media: [String: [String: Any]] = [:]
    private var order: [String] = []
    private var changed: [String: Int] = [:]
    private var deleted: [String: (library: String, revision: Int)] = [:]
    private var revision = 1
    private var trash: [[String: Any]] = []
    private var lists: [[String: Any]] = []
    private var review: [String: Any] = [:]
    private var rules: [[String: Any]] = []

    init() {
        fill()
    }

    /// Starts to listen; answers the address for `MATPHOTO_SERVER`.
    func start() -> String {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return "http://127.0.0.1:9" }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: DispatchQueue(label: "demo-connection", target: .global()))
            self?.read(connection, Data())
        }
        listener.start(queue: DispatchQueue(label: "demo-server"))
        _ = ready.wait(timeout: .now() + 5)
        self.listener = listener
        return "http://127.0.0.1:\(listener.port?.rawValue ?? 9)"
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: HTTP

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self else { return connection.cancel() }
            var all = before
            all.append(data ?? Data())
            if let head = all.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: all[..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let length = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if all.count - head.upperBound >= length {
                    let request = lines[0].components(separatedBy: " ")
                    let body = (try? JSONSerialization.jsonObject(with: all[head.upperBound...])) as? [String: Any] ?? [:]
                    let answer = self.answer(request[0], request.count > 1 ? request[1] : "/", body)
                    return self.send(answer, over: connection)
                }
            }

            if ended || error != nil { connection.cancel() } else { self.read(connection, all) }
        }
    }

    private struct Answer {
        var status = 200
        var type = "application/json"
        var data = Data("{}".utf8)

        static let missing = Answer(status: 404)

        init(status: Int = 200) { self.status = status }

        init(_ json: Any) { data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data() }

        init(picture: Data) {
            data = picture
            type = "image/jpeg"
        }
    }

    private func send(_ answer: Answer, over connection: NWConnection) {
        let head = "HTTP/1.1 \(answer.status) OK\r\nContent-Type: \(answer.type)\r\nContent-Length: \(answer.data.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + answer.data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: the answers

    private func answer(_ method: String, _ address: String, _ body: [String: Any]) -> Answer {
        guard let parts = URLComponents(string: address), parts.path.hasPrefix("/api/apps/v1/") else { return .missing }
        let path = parts.path.dropFirst("/api/apps/v1/".count).split(separator: "/").map(String.init)
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        switch path.first {
        case "libraries" where path.count == 1: return Answer(["a", "b"].map(library))
        case "libraries": return ofLibrary(method, path[1], Array(path.dropFirst(2)), query, body)
        case "explore" where path.count == 1: return Answer(explore())
        case "explore": return Answer(refs(of: query["scope"] ?? ""))
        case "people" where path.count == 1: return Answer(people(hidden: query["hidden"] == "true"))
        case "people" where path.last == "media": return Answer(refs(of: "person"))
        case "people": return Answer(people(hidden: true).first { $0["id"] as? String == path[1] } ?? [:])
        case "faces" where path.last == "picture": return Answer(picture: face(path[1]))
        case "import": return ofImport(method, Array(path.dropFirst()), body)
        case "backup": return ofBackup(path.last ?? "", body)
        default: return .missing
        }
    }

    private func library(_ id: String) -> [String: Any] {
        ["id": id, "name": names[id] ?? id, "photoCount": items(id).count, "canWrite": true, "canDevelop": true, "rejectedTrashDays": id == "a" ? 30 : 0,
         "albumDateFormat": "yyyy.MM.dd"]
    }

    private func items(_ library: String) -> [[String: Any]] {
        lock.withLock { order.compactMap { media[$0] } }.filter { ($0["id"] as? String)?.hasPrefix(library) == true }
    }

    private func ofLibrary(_ method: String, _ library: String, _ path: [String], _ query: [String: String], _ body: [String: Any]) -> Answer {
        let ids = body["ids"] as? [String] ?? []
        switch (path.first, path.count) {
        case ("albums", 1) where method == "GET":
            let paths = Dictionary(grouping: items(library)) { $0["albumPath"] as? String ?? "" }
            return Answer(paths.map { ["path": $0.key, "photoCount": $0.value.count] as [String: Any] })
        case ("albums", _), ("collections", 2): return Answer([:] as [String: Any])
        case ("collections", _): return Answer(library == "a" ? lists : [])
        case ("changes", _):
            let since = Int(query["since"] ?? "") ?? 0
            let fresh = items(library).filter { (changed[$0["id"] as? String ?? ""] ?? 0) > since }
            let gone = lock.withLock { deleted.filter { $0.value.library == library && $0.value.revision > since }.map(\.key) }
            return Answer(["items": fresh, "deleted": gone, "albums": [String](), "revision": revision, "collectionsChanged": false])
        case ("inbox-rules", _):
            if let sent = body["rules"] as? [[String: Any]] { lock.withLock { rules = sent } }
            return Answer(["rules": rules, "custom": true, "canChange": true, "imageModel": ["enabled": true, "available": true, "done": 96, "total": 164]])
        case ("trash", 1): return Answer(library == "a" ? trash : [])
        case ("trash", _):
            let back = ids.compactMap { id in lock.withLock { deleted.removeValue(forKey: id) == nil ? nil : media[id] } }
            lock.withLock { trash.removeAll { path.last == "empty" || ids.contains($0["id"] as? String ?? "") } }
            return Answer(back)
        case ("media", 1): return Answer(["items": items(library), "next": NSNull(), "revision": revision])
        case ("media", 2) where path[1] == "move": return Answer(ids.map { change($0) { $0["albumPath"] = body["albumPath"] } })
        case ("media", 2) where path[1] == "trash":
            for id in ids {
                lock.withLock {
                    guard let gone = media[id] else { return }
                    revision += 1
                    deleted[id] = (library, revision)
                    order.removeAll { $0 == id }
                    trash.insert(Self.trashed(gone), at: 0)
                }
            }
            return Answer([:] as [String: Any])
        case ("media", 2): return lock.withLock { media[path[1]] }.map { Answer($0) } ?? .missing
        case ("media", _): return ofPhoto(path[1], path[2], method, body)
        default: return .missing
        }
    }

    private func ofPhoto(_ id: String, _ part: String, _ method: String, _ body: [String: Any]) -> Answer {
        guard let photo = lock.withLock({ media[id] }) else { return .missing }
        switch part {
        case "thumb": return Answer(picture: picture(id, photo, edge: 320))
        case "preview", "original", "draft": return Answer(picture: picture(id, photo, edge: 1200))
        case "marks": return Answer(change(id) { $0["marks"] = body })
        case "favorite": return Answer(change(id) { $0["favorite"] = body["favorite"] })
        case "people":
            guard Self.number(id) % 2 == 0 else { return Answer([[String: Any]]()) }
            return Answer([["faceId": "f1", "personId": "p1", "name": "Anna Beispiel", "x": 0.3, "y": 0.3, "width": 0.1, "height": 0.1],
                           ["faceId": "f2", "personId": "p9", "x": 0.6, "y": 0.3, "width": 0.1, "height": 0.1]])
        case "develop" where method == "PUT": return Answer(change(id) { $0["pictureVersion"] = UUID().uuidString })
        case "develop":
            let looks: [(String, String, [String: Any])] = [
                ("auto", "Auto", ["enhance": 60]), ("crisp", "Crisp", ["enhance": 80, "dehaze": 15]), ("dramatic-sky", "Sky", ["sky": 80, "dehaze": 20]),
                ("golden-hour", "Golden hour", ["goldenHour": 70]), ("clear-view", "Clear view", ["dehaze": 45]), ("cinema", "Cinema", ["vignette": -35]),
                ("bw-classic", "Classic", ["blackWhite": true]),
            ]
            return Answer(["develop": ["enhance": 35, "exposure": 0.2], "looks": looks.map { ["key": $0.0, "name": $0.1, "develop": $0.2] as [String: Any] }] as [String: Any])
        default: return .missing
        }
    }

    private func change(_ id: String, _ work: (inout [String: Any]) -> Void) -> [String: Any] {
        lock.withLock {
            guard var photo = media[id] else { return [:] }
            work(&photo)
            media[id] = photo
            revision += 1
            changed[id] = revision
            return photo
        }
    }

    // MARK: explore and people

    private static let places = ["Riva del Garda", "Rothenburg ob der Tauber", "Hamburg", "Norderney", "Wernigerode", "Limone sul Garda", "Warnemünde", "Dresden", "Goslar",
                                 "Malcesine", "Bad Schandau", "Berlin", "Kühlungsborn", "Verona"]
    private static let persons: [String?] = ["Anna Beispiel", "Maximilian Mustermann-Beispiel", "Oma Hilde", "Jonas", "Katharina", "Emil", "Lotte", "Opa Karl", nil, "Paula", nil,
                                             "Mia", "Tante Gisela", "Ben"]

    private func explore() -> [String: Any] {
        func card(_ scope: String, _ title: String, _ subtitle: String?, _ icon: String, _ index: Int) -> [String: Any] {
            var card: [String: Any] = ["scope": scope, "title": title, "count": 12 + index * 7, "icon": icon, "cover": ["library": "a", "id": "a\(3 + index * 9)"]]
            card["subtitle"] = subtitle
            return card
        }
        return [
            "places": Self.places.enumerated().map { card("place:\($0)", $1, $0 % 2 == 0 ? "Italien" : "Deutschland", "map-pin", $0) },
            "countries": ["Deutschland", "Italien", "Österreich"].enumerated().map { card("country:\($0)", $1, nil, "globe", $0) },
            "types": [("videos", "Videos", "video"), ("screenshots", "Bildschirmfotos", "screenshot"), ("selfies", "Selfies", "selfie"), ("panoramas", "Panoramen", "panorama")]
                .enumerated().map { card("type:\($1.0)", $1.1, nil, $1.2, $0) },
            "cameras": ["iPhone 17 Pro", "Canon EOS R6 Mark II", "DJI Mini 4 Pro"].enumerated().map { card("camera:\($0)", $1, nil, "camera", $0) },
            "years": ["2026", "2025", "2009"].enumerated().map { card("year:\($1)", $1, nil, "calendar", $0) },
            "people": people(hidden: false),
        ]
    }

    private func people(hidden: Bool) -> [[String: Any]] {
        let all = Self.persons.enumerated().map { index, name -> [String: Any] in
            var person: [String: Any] = ["id": "p\(index + 1)", "photoCount": 140 - index * 9, "coverFaceId": "f\(index + 1)", "hidden": index == 12]
            person["name"] = name
            return person
        }
        return hidden ? all : all.filter { $0["hidden"] as? Bool == false }
    }

    private func refs(of scope: String) -> [[String: String]] {
        items("a").enumerated().filter { $0.offset % 3 == 0 }.map { ["library": "a", "id": $0.element["id"] as? String ?? ""] }
    }

    // MARK: the backup and the import

    private func ofBackup(_ page: String, _ body: [String: Any]) -> Answer {
        switch page {
        case "device":
            return Answer(["id": "7", "name": "iPhone von Anna", "library": "a", "folder": "Imports/Backup Anna iPhone", "autoSort": body["autoSort"] as? Bool ?? false,
                           "counts": ["backedUp": 12480, "waiting": 1240, "imported": 11240], "lastBackup": "2026-12-26T08:15:00Z"] as [String: Any])
        case "known":
            // (everything is there already: nothing is uploaded)
            return Answer((body["items"] as? [[String: Any]] ?? []).map { $0.merging(["state": "imported"]) { first, _ in first } })
        case "files": return Answer(["state": "there"])
        case "sort": return Answer(["token": "r1", "reopened": true] as [String: Any])
        default: return .missing
        }
    }

    private func ofImport(_ method: String, _ path: [String], _ body: [String: Any]) -> Answer {
        switch (path.first, path.count) {
        case (nil, _): return Answer(["token": "r1"])
        case ("sources", 1):
            return Answer(["sources": [["id": "a", "name": names["a"] ?? "", "canMove": true], ["id": "b", "name": names["b"] ?? "", "canMove": true]],
                           "targets": [["id": "a", "name": names["a"] ?? ""], ["id": "b", "name": names["b"] ?? ""]]])
        case ("sources", _): return Answer(["DCIM", "Kamera", "Scanner", "WhatsApp Bilder"].map { ["name": $0, "path": $0] })
        case ("history", _):
            func row(_ token: String, _ source: String, _ state: String, _ total: Int, _ failed: Int) -> [String: Any] {
                ["token": token, "source": source, "state": state, "total": total, "imported": state == "done" ? total - 4 : 0, "skipped": state == "done" ? 4 : 0, "failed": failed,
                 "createDate": "2026-12-20T18:30:00Z"]
            }
            return Answer([row("r1", "Backup Anna iPhone", "review", 38, 0), row("r2", "Kamera", "importing", 240, 0), row("r3", "Scans Oma", "done", 86, 2),
                           row("r3", "Hochzeit", "cancelled", 412, 0)])
        case ("waiting", _):
            func year(_ year: Int, _ count: Int, _ review: String?) -> [String: Any] {
                ["year": year, "count": count, "review": review ?? NSNull(), "held": review == nil ? 0 : 38]
            }
            return Answer([
                ["library": "a", "libraryName": names["a"] ?? "", "path": "Imports/Backup Anna iPhone", "name": "iPhone von Anna", "kind": "device", "device": "7",
                 "deviceName": "iPhone von Anna", "count": 1240, "review": "r1", "held": 38, "periods": [year(2026, 640, "r1"), year(2025, 410, nil), year(2024, 190, nil)],
                 "autoSort": false],
                ["library": "a", "libraryName": names["a"] ?? "", "path": "Imports/Web", "name": "Hochgeladen am 20. Dezember 2026", "kind": "web", "count": 24],
                ["library": "b", "libraryName": names["b"] ?? "", "path": "Imports/Scanner", "name": "Scanner", "kind": "other", "count": 112],
            ])
        case (let token?, 1): return Answer(run(token))
        case (_, 2) where path[1] == "cancel": return Answer([:] as [String: Any])
        case (_, 2): return Answer(changeReview(path[1], body))
        case (_, 4): return Answer(picture: picture("import-" + path[2], [:], edge: path[3] == "thumb" ? 320 : 1200))
        default: return .missing
        }
    }

    private func run(_ token: String) -> [String: Any] {
        if token == "r1" { return lock.withLock { review } }
        let done = token == "r3"
        return ["token": token, "state": done ? "done" : "importing", "source": ["storage": "a", "name": "Kamera", "path": "Kamera", "move": true], "total": done ? 86 : 240,
                "done": done ? 86 : 96, "imported": done ? 80 : 94, "skipped": done ? 4 : 2, "failed": done ? 2 : 0, "target": ["library": "a", "folder": ""], "groups": [Any](),
                "waiting": done ? 6 : 0, "inbox": true, "canSkip": true,
                "albums": [["library": "a", "path": Self.albums[2].0, "name": "2026.09.05 Hochzeit von Katharina und Maximilian", "count": 52, "cover": "i1"],
                           ["library": "a", "path": Self.albums[3].0, "name": "2026.07.12 Gardasee", "count": 28, "cover": "i5"]],
                "failures": [["id": "x1", "fileName": "IMG_0815.HEIC", "error": "Die Datei ist beschädigt."], ["id": "x2", "fileName": "IMG_0816.HEIC", "error": "Kein Platz."]]]
    }

    private func changeReview(_ what: String, _ body: [String: Any]) -> [String: Any] {
        lock.withLock {
            var groups = review["groups"] as? [[String: Any]] ?? []
            for sent in body["groups"] as? [[String: Any]] ?? [] {
                guard let index = groups.firstIndex(where: { $0["id"] as? String == sent["id"] as? String }) else { continue }
                for key in ["name", "include", "fate"] where sent[key] != nil { groups[index][key] = sent[key] }
            }
            review["groups"] = groups
            review["version"] = UUID().uuidString
            return review
        }
    }

    // MARK: the invented library

    private static let albums: [(String, String, Int)] = [
        ("2026/2026.12.24 Heiligabend", "2026-12-24", 14),
        ("2026/2026.11.14 Laternenumzug", "2026-11-14", 9),
        ("2026/2026.09.05 Hochzeit von Katharina und Maximilian in Rothenburg ob der Tauber", "2026-09-05", 22),
        ("2026/2026.07.12 Gardasee", "2026-07-12", 36),
        ("2025/2025.10.03 Herbst im Harz", "2025-10-03", 16),
        ("2025/2025.08.09 Ostsee", "2025-08-09", 20),
        ("Fotobuch", "2026-07-20", 6),
        ("Garten", "2026-05-01", 12),
        ("Haus und Umbau", "2026-03-08", 8),
        ("Schule", "2026-02-02", 5),
        ("WhatsApp Bilder", "2026-01-11", 7),
    ]

    private func fill() {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        var number = 0
        func add(_ library: String, _ album: String, _ day: String, _ count: Int) {
            for index in 0..<count {
                number += 1
                let id = "\(library)\(number)"
                let date = format.string(from: (format.date(from: day) ?? Date()).addingTimeInterval(Double(index / 7) * 86_400))
                let upright = number % 4 == 1, isVideo = number % 17 == 5
                var photo: [String: Any] = [
                    "id": id, "albumPath": album, "fileName": isVideo ? "IMG_\(4000 + number).MOV" : "IMG_\(4000 + number).HEIC", "kind": isVideo ? "video" : "photo",
                    "size": 3_400_000 + number * 1000, "takenDate": "\(date)T\(String(format: "%02d:%02d", 9 + index % 9, (index * 7) % 60)):00",
                    "width": upright ? 3024 : 4032, "height": upright ? 4032 : 3024, "cameraMake": "Apple", "cameraModel": "iPhone 17 Pro",
                    "lensModel": "iPhone 17 Pro back triple camera 6.86mm f/1.78", "fNumber": 1.78, "exposureTime": 0.004, "iso": 80, "focalLength": 6.86,
                    "latitude": 45.88, "longitude": 10.84, "pictureVersion": "1", "favorite": number % 11 == 3,
                    "marks": ["rating": number % 5, "flag": number % 23 == 7 ? "reject" : "none", "label": "none", "keywords": ["Familie", "Urlaub"]],
                ]
                if isVideo { photo["durationMs"] = 34_000 }
                media[id] = photo
                order.append(id)
            }
        }
        for album in Self.albums { add("a", album.0, album.1, album.2) }
        add("b", "2009.07.20 Norderney", "2009-07-20", 18)
        add("b", "Scans von Oma und Opa", "1974-06-02", 8)

        lists = ["Fotobuch Gardasee", "Geburtstag Oma Hilde", "Bilder für den Kalender 2027 von Tante Gisela und Onkel Heinz", "Rahmen im Flur", "Weihnachtskarte"].enumerated().map {
            ["id": "l\($0)", "name": $1, "mediaIds": (1...(4 + $0 * 5)).map { "a\($0 * 3)" }]
        }
        lists.append(["id": "l9", "name": "Vier Sterne", "mediaIds": [String](), "smartFilter": ["minRating": 4]])
        trash = order.suffix(12).compactMap { media[$0] }.map(Self.trashed)
        rules = [["name": "", "enabled": true, "when": ["kinds": ["screenshots"]], "then": "suggest"],
                 ["name": "Belege und Quittungen", "enabled": true, "when": ["contents": ["Beleg", "Quittung"], "similar": "normal"], "then": "reject"],
                 ["name": "WhatsApp", "enabled": false, "when": ["sources": ["WhatsApp"], "from": "2026-01-01"], "then": "discard"]]

        func item(_ id: Int, _ date: String, _ more: [String: Any] = [:]) -> [String: Any] {
            ["id": "i\(id)", "fileName": "IMG_\(7000 + id).HEIC", "kind": "photo", "takenDate": "\(date)T1\(id % 9):20:00", "city": "Riva del Garda", "hasThumb": true].merging(more) { $1 }
        }
        let rule: [String: Any] = ["rule": ["reason": "Bildschirmfoto", "then": "suggest", "dismissed": false]]
        let groups: [(String, String, String, Bool, [[String: Any]])] = [
            ("g1", "2026.12.05 Weihnachtsmarkt in Rothenburg ob der Tauber mit Katharina und Maximilian", "2026-12-05", true, (1...14).map { item($0, "2026-12-05", $0 % 6 == 5 ? rule : [:]) }),
            ("g2", "2026.11.14 Laternenumzug", "2026-11-14", true, (15...21).map { item($0, "2026-11-14") }),
            ("g3", "2026.10.03 Harz", "2026-10-03", false, (22...31).map { item($0, "2026-10-03") }),
            ("g4", "2026.09.12", "2026-09-12", true, (32...38).map { item($0, "2026-09-12", $0 == 33 ? rule : [:]) }),
        ]
        review = ["token": "r1", "state": "review", "source": ["storage": "a", "name": "Familie", "path": "Imports/Backup Anna iPhone", "move": true], "total": 38, "done": 38,
                  "imported": 0, "skipped": 0, "failed": 0, "target": ["library": "a", "folder": "2026", "yearFolders": true], "cleanup": ["i5", "i11", "i33"], "inbox": true,
                  "canSkip": true, "version": "1", "waiting": 0,
                  "groups": groups.enumerated().map { index, group in
                      ["id": group.0, "position": index, "name": group.1, "startDate": group.2, "endDate": group.2, "place": "Riva del Garda", "reason": "time", "include": group.3,
                       "itemCount": group.4.count, "items": group.4, "fate": "import",
                       "existingAlbum": index == 1 ? ["id": "c1", "library": "a", "path": Self.albums[1].0] : NSNull()] as [String: Any]
                  },
                  "albumChoices": [["id": "c1", "library": "a", "path": Self.albums[1].0, "name": "2026.11.14 Laternenumzug", "startDate": "2026-11-14"],
                                   ["id": "c2", "library": "a", "path": Self.albums[2].0, "name": "2026.09.05 Hochzeit von Katharina und Maximilian in Rothenburg ob der Tauber",
                                    "startDate": "2026-09-05", "recent": true]],
                  "duplicates": [item(40, "2026-11-14", ["duplicate": true])], "unreadable": [["id": "i41", "fileName": "IMG_7041.HEIC", "error": "Die Datei ist beschädigt."]]]
    }

    private static func trashed(_ photo: [String: Any]) -> [String: Any] {
        let name = photo["fileName"] as? String ?? ""
        return ["id": photo["id"] ?? "", "originalPath": "\(photo["albumPath"] ?? "")/\(name)", "fileName": name, "size": photo["size"] ?? 0, "deletedDate": "2026-12-22T17:05:00Z",
                "kind": photo["kind"] ?? "photo"]
    }

    // MARK: pictures

    private static func number(_ id: String) -> Int {
        Int(id.drop { !$0.isNumber }) ?? 0
    }

    /// A landscape in the colours of its number: a sky, the sun, hills.
    private func picture(_ id: String, _ photo: [String: Any], edge: CGFloat) -> Data {
        let key = "\(id)-\(edge)" as NSString
        if let kept = pictures.object(forKey: key) { return kept as Data }
        let width = CGFloat(photo["width"] as? Int ?? 4), height = CGFloat(photo["height"] as? Int ?? 3)
        let size = CGSize(width: edge * min(1, width / height), height: edge * min(1, height / width))
        let seed = Self.number(id), hue = CGFloat((seed * 37) % 100) / 100
        let data = Self.draw(size) { context in
            Self.fill(context, size, UIColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1), UIColor(hue: hue, saturation: 0.12, brightness: 1, alpha: 1))
            UIColor(white: 1, alpha: 0.85).setFill()
            context.fillEllipse(in: CGRect(x: size.width * CGFloat(seed % 7 + 1) / 9, y: size.height * 0.16, width: size.width * 0.12, height: size.width * 0.12))
            for hill in 0..<3 {
                let y = size.height * (0.5 + CGFloat(hill) * 0.14)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: y))
                path.addCurve(to: CGPoint(x: size.width, y: y + size.height * 0.06), controlPoint1: CGPoint(x: size.width * 0.3, y: y - size.height * CGFloat((seed + hill) % 5) * 0.07),
                              controlPoint2: CGPoint(x: size.width * 0.7, y: y + size.height * 0.14))
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                UIColor(hue: (hue + 0.35).truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 0.62 - CGFloat(hill) * 0.14, alpha: 1).setFill()
                path.fill()
            }
        }
        pictures.setObject(data as NSData, forKey: key)
        return data
    }

    private func face(_ id: String) -> Data {
        let size = CGSize(width: 200, height: 200), hue = CGFloat((Self.number(id) * 29) % 100) / 100
        return Self.draw(size) { context in
            Self.fill(context, size, UIColor(hue: hue, saturation: 0.3, brightness: 0.9, alpha: 1), UIColor(hue: hue, saturation: 0.4, brightness: 0.7, alpha: 1))
            UIColor(red: 0.93, green: 0.77, blue: 0.66, alpha: 1).setFill()
            context.fillEllipse(in: CGRect(x: 55, y: 40, width: 90, height: 110))
            UIColor(hue: hue, saturation: 0.6, brightness: 0.45, alpha: 1).setFill()
            context.fillEllipse(in: CGRect(x: 20, y: 150, width: 160, height: 120))
        }
    }

    private static func draw(_ size: CGSize, _ work: (CGContext) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { work($0.cgContext) }
    }

    private static func fill(_ context: CGContext, _ size: CGSize, _ top: UIColor, _ bottom: UIColor) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
    }
}
