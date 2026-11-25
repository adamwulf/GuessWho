import UIKit

/// The leading and trailing row margin of a list table on Mac Catalyst: the
/// system minimum margin there, and the trailing margin UIKit already gives
/// these tables.
private let catalystListRowMargin: CGFloat = 16

extension UIViewController {
    /// Gives a list table the same row margin on both sides. Call from
    /// `viewDidLoad` in a controller that pins `tableView` to
    /// `view.safeAreaLayoutGuide`.
    ///
    /// On Mac Catalyst in macOS 27, a split view column's root view extends
    /// under the sidebar, and its safe area covers the sidebar's width. The
    /// table is pinned to that safe area, so it starts at the sidebar's edge and
    /// its own `safeAreaInsets` is zero. UIKit still works the sidebar into the
    /// table's leading layout margin, which row cells, section headers and
    /// separators all follow:
    ///
    /// - macOS 27.2 beta: UIKit added the root view's safe-area inset to the
    ///   table's leading margin (a 220pt sidebar gave a 228pt margin), and the
    ///   margin stayed that large after the sidebar collapsed. Rows shrank to
    ///   their icon at the trailing edge, with no visible text. Keeping the safe
    ///   area out of the root view's margins fixed that.
    /// - macOS 27.3 beta (26C5047e): the table's leading margin is 0 and its
    ///   trailing margin is 16, whether or not the root view's margins include
    ///   the safe area, and even when the table sits in a container view pinned
    ///   to the safe area.
    ///   Row content and section headers start flush against the column's
    ///   leading edge, outside the inset selection background.
    ///
    /// So on Catalyst the table's own margins are set to 16pt on both sides. A
    /// table keeps margins set this way: in a macOS 27.3 beta repro they stayed
    /// 16pt with the sidebar shown, hidden, and shown again, and after a window
    /// resize. The root view still keeps the safe area out of its margins, for
    /// the 27.2 case. Its own margins do not need the safe area: the table is
    /// pinned to the safe-area guide, and each empty-state view is centered on
    /// it. With the sidebar shown, though, the root view's leading margin sits
    /// under the sidebar, so pin a new subview to `view.safeAreaLayoutGuide`,
    /// not to `view.layoutMarginsGuide`.
    ///
    /// iPhone and iPad keep the system margins, which differ by device.
    func applyListRowMargins(to tableView: UITableView) {
        view.insetsLayoutMarginsFromSafeArea = false
        #if targetEnvironment(macCatalyst)
        var margins = tableView.directionalLayoutMargins
        margins.leading = catalystListRowMargin
        margins.trailing = catalystListRowMargin
        tableView.directionalLayoutMargins = margins
        #endif
    }
}
