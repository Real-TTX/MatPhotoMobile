import MatKit
import SwiftUI
import UIKit

// The bars of the pages. Since iOS 26 their buttons are glass that floats over the rows: scrolled, a field or a switch lay right under "Cancel" and "Save"
// (user 26.12.2026: "teilweise sind die buttons in der ios app übereinander"). Compiled into the share extension as well (project.yml).
extension View {
    /// The bar of a form, a sheet or a page with a small title, on the ground of that page.
    func solidBar(_ ground: Color = Color(.systemGroupedBackground)) -> some View {
        toolbarBackground(ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }

    /// The buttons at the bottom (what is done with the photos chosen) in a bar of their own, where the page ends: those of a `.bottomBar` floated between the marks of
    /// the tiles, and on the iPad that one takes no ground.
    func bottomButtons(_ shown: Bool, _ ground: Color = Color(.systemGroupedBackground), @ViewBuilder _ buttons: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if shown {
                HStack(spacing: 0, content: buttons)
                    .buttonStyle(BottomButtonStyle())
                    .menuStyle(.button)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(alignment: .top) { Divider() }
                    .background(ground)
                    // (as those of iOS's bars: their size stays)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
    }

    /// The same for a page with a large title (`PageBar`).
    func pageBar(_ ground: Color = Color(.systemGroupedBackground), title: NavigationBarItem.TitleDisplayMode = .automatic) -> some View {
        modifier(PageBar(ground: ground, title: title))
    }

    /// The search field of a page: always there below its title on the phone – iOS hides it until the page is drawn down –, in the bar on a wide screen.
    func pageSearch(_ text: Binding<String>, prompt: Text, largeTitle: Bool = false) -> some View { modifier(PageSearch(text: text, prompt: prompt, largeTitle: largeTitle)) }
}

/// On the phone a ground that is always there would cover the large title: iOS's own edge there, a hard one – what scrolls ends at the bar. On a wide screen, and while
/// photos are chosen, the title is in the bar, so the bar has its ground.
private struct PageBar: ViewModifier {
    let ground: Color
    let title: NavigationBarItem.TitleDisplayMode
    @WideLayout private var wide

    // one view for both: another one would begin the page anew when the window changes
    func body(content: Content) -> some View {
        let small = wide || title == .inline
        let content = content.navigationBarTitleDisplayMode(small ? .inline : title)
        if #available(iOS 26.0, *) {
            content
                .scrollEdgeEffectStyle(small ? .automatic : .hard, for: .top)
                .toolbarBackground(small ? ground : .clear, for: .navigationBar)
                .toolbarBackground(small ? .visible : .automatic, for: .navigationBar)
        } else {
            content
        }
    }
}

private struct BottomButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.title3)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.5 : 1)
    }
}

private struct PageSearch: ViewModifier {
    let text: Binding<String>
    let prompt: Text
    let largeTitle: Bool
    @WideLayout private var wide

    func body(content: Content) -> some View {
        content
            .searchable(text: text, placement: wide ? .automatic : .navigationBarDrawer(displayMode: .always), prompt: prompt)
            .background { if largeTitle && !wide { LargeTitle().frame(width: 0, height: 0) } }
    }
}

/// A field that is always there starts the page with its large title small (iOS 27.2): the bar is told to take the height it needs, once.
struct LargeTitle: UIViewControllerRepresentable {
    final class Page: UIViewController {
        private var done = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            grow()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            grow()
            done = true
        }

        private func grow() {
            if !done { navigationController?.navigationBar.sizeToFit() }
        }
    }

    func makeUIViewController(context: Context) -> Page { Page() }
    func updateUIViewController(_ page: Page, context: Context) {}
}
