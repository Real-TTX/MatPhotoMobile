import SwiftUI

/// The bar of the iPad's page as high as it looks. Beside the sidebar every page shares one bar: coming from Photos with its large title, a page with
/// a small one kept the old height, and what lay in the 52 points below the buttons – "Sort into albums", "Connect again", the first row – could not be tapped.
struct BarHeight: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { Page() }
    func updateUIViewController(_ page: UIViewController, context: Context) {}

    private final class Page: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pages = navigationController, pages.topViewController?.navigationItem.largeTitleDisplayMode == .never else { return }
            pages.navigationBar.sizeToFit()
            pages.view.setNeedsLayout()
        }
    }
}
