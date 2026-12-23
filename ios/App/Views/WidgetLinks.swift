import SwiftUI
import UIKit

/// The links of the widgets. A widget may be tapped while something is open over the pages, and that has to go first: nothing closed by itself for the backup,
/// which stayed hidden below it, and a photo opened while a sheet with a photo of its own was still going could not be closed any more.
extension View {
    /// Closes what is open over this page when a widget was tapped. (A message waits for its answer, and the link for that.)
    func closesForLinks(_ close: @escaping () -> Void) -> some View {
        modifier(ClosesForLinks(close: close))
    }

    /// A page with changes nobody saved yet: no pull at its sheet closes it, a tap on its tab does not lead back past it (the tabs are hidden meanwhile), the
    /// sidebar asks first (`PageLeaving`), and the link of a widget waits until it was left.
    func keepsChanges(_ changed: Bool) -> some View {
        modifier(KeepsChanges(changed: changed))
    }

    /// Follows the link of a widget once nothing is open over the pages any more. `find` goes where it leads; what it answers opens over them.
    func followsLinks<Item>(_ opened: Binding<Item?>, find: @escaping @MainActor (WidgetLink) async -> Item?) -> some View {
        closesForLinks { opened.wrappedValue = nil }
            .modifier(FollowsLinks(opened: opened, find: find))
    }
}

private struct ClosesForLinks: ViewModifier {
    @Environment(AppModel.self) private var model: AppModel?
    let close: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: model?.nextLink) { _, link in
            if link != nil { close() }
        }
    }
}

private struct KeepsChanges: ViewModifier {
    @Environment(AppModel.self) private var model: AppModel?
    @State private var id = UUID()
    /// Whether the page is on the screen: the rules stay below the page of one of them, which keeps the changes then.
    @State private var shown = false
    let changed: Bool

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(changed)
            .toolbar(changed ? .hidden : .automatic, for: .tabBar)
            .onAppear {
                shown = true
                model?.keep(id, changed)
            }
            .onChange(of: changed) { _, changed in
                if shown { model?.keep(id, changed) }
            }
            .onDisappear {
                shown = false
                model?.keep(id, false)
            }
    }
}

private struct FollowsLinks<Item>: ViewModifier {
    @Environment(AppModel.self) private var model: AppModel?
    @Binding var opened: Item?
    let find: @MainActor (WidgetLink) async -> Item?
    @State private var following: Task<Void, Never>?

    func body(content: Content) -> some View {
        content.onChange(of: model?.nextLink, initial: true) { _, link in
            following?.cancel()
            following = link.map { link in Task { @MainActor in await follow(link) } }
        }
    }

    private func follow(_ link: WidgetLink) async {
        await Self.everythingClosed()
        guard !Task.isCancelled else { return }
        let item = await find(link)
        // (the photo came with a sync: something else may be open by now)
        await Self.everythingClosed()
        guard !Task.isCancelled else { return }
        // (not before: the pages close for a link that is there)
        model?.link = nil
        opened = item
    }

    /// Closing takes a moment, and a message waits for its answer.
    private static func everythingClosed() async {
        while !Task.isCancelled && isSomethingOpen {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A sheet, a cover or a message over the pages, also one that is just closing. (UIKit presents the field of a search as well, but within its page.)
    private static var isSomethingOpen: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}
