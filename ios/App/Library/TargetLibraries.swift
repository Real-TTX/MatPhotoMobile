import Foundation
import MatKit
import Observation

/// The libraries of each MatPhoto this iPhone may back up into, as the pages of the targets ask for them. A MatPhoto that has not answered yet, or did not
/// answer at all, is not one without a library.
@MainActor
@Observable
final class TargetLibraries {
    enum State: Equatable {
        case loading
        /// Why they could not be read, and whether only a new sign-in helps.
        case failed(String, signedOut: Bool)
        case there([Library])
    }

    private var states: [String: State] = [:]

    /// `api`: how to ask a MatPhoto; nil when the iPhone has no key for it any more.
    @ObservationIgnored private let api: (Connection) -> PhotoAPI?

    init(api: @escaping (Connection) -> PhotoAPI? = { Connections.account($0)?.api }) {
        self.api = api
    }

    func state(of connection: String) -> State {
        states[connection] ?? .loading
    }

    /// Those read so far.
    func libraries(of connection: String) -> [Library] {
        if case .there(let libraries) = state(of: connection) { return libraries }
        return []
    }

    /// Asks every one of these that has not answered yet, all at a time: one out of reach takes a minute to say nothing.
    func load(_ connections: [Connection]) async {
        await withTaskGroup(of: Void.self) { group in
            for connection in connections {
                if case .there = state(of: connection.id) { continue }
                group.addTask { await self.load(connection) }
            }
        }
    }

    private func load(_ connection: Connection) async {
        states[connection.id] = .loading
        guard let api = api(connection) else {
            states[connection.id] = .failed(BackupStop.signedOut.reason, signedOut: true)
            return
        }

        do {
            states[connection.id] = .there(try await api.libraries())
        } catch {
            // (the page went, or asks again because there is another MatPhoto: it is still loading)
            guard let text = ErrorText.of(error) else { return }
            states[connection.id] = .failed(text, signedOut: MatProblem(error) == .signedOut)
        }
    }
}
