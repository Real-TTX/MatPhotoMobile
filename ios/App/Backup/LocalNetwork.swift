import Foundation
import Network

/// Whether iOS lets the app into the local network (Settings › Privacy & Security › Local Network). A NAS behind an IP address, or a name the router knows,
/// is then just "not reachable": why, only the way of a connection of our own says.
enum LocalNetwork {
    /// The connection says at once what is wrong with its way; an address nobody answers at takes longer, and iOS did let the app out then.
    private static let patience: TimeInterval = 3

    /// What a failed connection to a NAS means for the person.
    static func problem(_ error: Error, at address: (host: String, port: Int)) async -> NASError {
        let problem = NASError.from(error)
        guard problem.kind == .unreachable, problem.message == nil else { return problem }
        return NASError.from(problem, localNetworkDenied: await isDenied(host: address.host, port: address.port))
    }

    static func isDenied(host: String, port: Int) async -> Bool {
        guard !host.isEmpty, let port = UInt16(exactly: port).flatMap(NWEndpoint.Port.init(rawValue:)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        defer { connection.cancel() }
        let answers = AsyncStream<Bool> { answers in
            let queue = DispatchQueue(label: "info.schmoldt.matphoto.localnetwork", qos: .utility)
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .setup, .preparing:
                    break
                default:
                    answers.yield(connection?.currentPath?.unsatisfiedReason == .localNetworkDenied)
                    answers.finish()
                }
            }

            queue.asyncAfter(deadline: .now() + patience) { answers.finish() }
            connection.start(queue: queue)
        }

        return await answers.first { _ in true } ?? false
    }
}
