import Foundation
import MatKit
import XCTest
@testable import MatPhoto

/// A server for the tests: answers per "METHOD path" (below the base of the API) or by a `handler` of the test, and keeps every request. A route can be held:
/// its answers are made when the request comes, and stay on their way until the test lets them go.
final class StubServer: URLProtocol {
    struct Request {
        let route: String
        let query: [String: String]
        let headers: [String: String]
        let json: [String: Any]?
    }

    struct Answer {
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = Data()
        /// No answer at all: the connection broke.
        var failure: URLError.Code?

        static func lost(_ code: URLError.Code = .networkConnectionLost) -> Answer {
            Answer(failure: code)
        }

        static func json(_ object: Any, status: Int = 200) -> Answer {
            Answer(status: status, body: try! JSONSerialization.data(withJSONObject: object))
        }

        static func text(_ text: String, status: Int = 200) -> Answer {
            Answer(status: status, body: Data(text.utf8))
        }

        static func refused(_ status: Int, _ message: String = "") -> Answer {
            json(["message": message], status: status)
        }
    }

    private struct State {
        var answers: [String: String] = [:]
        var refusals: [String: (Int, String)] = [:]
        var handler: ((Request) -> Answer?)?
        var requests: [Request] = []
        var cancelled = 0
        var holds: ((String) -> Bool)?
        var held: [StubServer] = []
    }

    // (the requests come on a thread of the loading system)
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var state = State()

    static var answers: [String: String] {
        get { lock.withLock { state.answers } }
        set { lock.withLock { state.answers = newValue } }
    }

    static var refusals: [String: (Int, String)] {
        get { lock.withLock { state.refusals } }
        set { lock.withLock { state.refusals = newValue } }
    }

    /// Asked for what is not refused before `answers`; nil: they answer.
    static var handler: ((Request) -> Answer?)? {
        get { lock.withLock { state.handler } }
        set { lock.withLock { state.handler = newValue } }
    }

    static var requests: [Request] {
        get { lock.withLock { state.requests } }
        set { lock.withLock { state.requests = newValue } }
    }

    /// How many requests the app gave up before they were answered.
    static var cancelled: Int { lock.withLock { state.cancelled } }

    /// A session that reaches this server only.
    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return URLSession(configuration: configuration)
    }

    static var api: PhotoAPI {
        PhotoAPI(client: MatClient(baseURL: URL(string: "https://photo.test/api/apps/v1")!, token: "x", session: session))
    }

    static func reset() {
        lock.withLock { state = State() }
    }

    static func asked(_ route: String) -> [Request] {
        requests.filter { $0.route == route }
    }

    /// The answers of these routes stay on their way until `release`.
    static func hold(_ route: @escaping (String) -> Bool) {
        lock.withLock { state.holds = route }
    }

    static func hold(_ route: String) {
        hold { $0 == route }
    }

    static func release() {
        let waiting = lock.withLock {
            state.holds = nil
            defer { state.held = [] }
            return state.held
        }
        waiting.forEach { $0.send() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var answer = Answer()
    private var isDone = false
    private var thread: Thread?
    private var modes: [String] = []

    override func startLoading() {
        let path = request.url?.path.replacingOccurrences(of: "/api/apps/v1/", with: "") ?? ""
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let asked = Request(route: "\(request.httpMethod ?? "GET") \(path)", query: Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 },
                            headers: request.allHTTPHeaderFields ?? [:],
                            json: body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        thread = Thread.current
        modes = [RunLoop.current.currentMode ?? .default].map(\.rawValue)
        let goes = Self.lock.withLock {
            Self.state.requests.append(asked)
            if let refusal = Self.state.refusals[asked.route] {
                answer = .text(refusal.1, status: refusal.0)
            } else {
                answer = Self.state.handler?(asked) ?? Self.state.answers[asked.route].map { .text($0) } ?? Answer(status: 404)
            }

            guard Self.state.holds?(asked.route) == true else { return true }
            Self.state.held.append(self)
            return false
        }

        if goes {
            deliver()
        }
    }

    override func stopLoading() {
        Self.lock.withLock {
            if !isDone {
                isDone = true
                Self.state.cancelled += 1
            }
        }
    }

    /// (the loading system wants to hear of an answer where it asked for it)
    private func send() {
        guard let thread else { return }
        perform(#selector(deliver), on: thread, with: nil, waitUntilDone: false, modes: modes)
    }

    @objc private func deliver() {
        guard Self.lock.withLock({ defer { isDone = true }; return !isDone }) else { return }
        if let failure = answer.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }

        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

extension XCTestCase {
    /// Waits until something is so (a request came, a file is there), at most a few seconds.
    @MainActor
    func eventually(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
                    _ condition: @MainActor () async -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTFail("never: \(what)", file: file, line: line)
    }

    /// A folder of its own, gone after the test.
    func scratchFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
