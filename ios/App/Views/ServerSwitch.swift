import SwiftUI

/// A switch whose state the server has: it shows what the person chose at once and is locked until the server answered. One it did not take goes back, and the page
/// says why.
@MainActor
@Observable
final class ServerSwitch {
    /// What the person chose, until the state known is it.
    private var wanted: Bool?
    private(set) var isAsking = false

    func shown(_ known: Bool) -> Bool {
        wanted ?? known
    }

    /// `ask` answers whether the server took it.
    func set(_ on: Bool, ask: () async -> Bool) async {
        guard !isAsking else { return }
        wanted = on
        isAsking = true
        let taken = await ask()
        isAsking = false
        if !taken { wanted = nil }
    }

    /// The state of the server is read anew: that counts from now on, also when it was changed elsewhere.
    func heard() {
        if !isAsking { wanted = nil }
    }
}

struct ServerToggle: View {
    let title: Text
    let isOn: Bool
    /// Answers whether the server took it.
    let set: @MainActor (Bool) async -> Bool
    @State private var state = ServerSwitch()

    var body: some View {
        Toggle(isOn: Binding(get: { state.shown(isOn) }, set: { on in Task { await state.set(on, ask: { await set(on) }) } })) {
            HStack(spacing: 8) {
                title
                if state.isAsking { ProgressView() }
            }
        }
        .disabled(state.isAsking)
        .onChange(of: isOn) { state.heard() }
    }
}
