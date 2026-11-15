import UIKit

/// A table view whose section headers scroll with their rows instead of
/// sticking to the top of the list. Use it in place of a `.plain`
/// `UITableView` that shows section headers.
///
/// A `.plain` table floats each section's header at the top of the visible
/// area until the next section pushes it away. UIKit has no public switch to
/// turn that off, and the grouped styles, which do not float headers, change
/// how the whole list looks. The table lays out its subviews on every scroll
/// step, so after each layout pass this moves every visible header back to
/// its own place in the content, `rectForHeader(inSection:)`, which is where
/// the table puts a header that is not floating.
///
/// Jumping to a section (the section index, `scrollToRow(at:at:animated:)`)
/// still lands with that section's header at the top: it is laid out at the
/// same place either way.
final class NonFloatingHeaderTableView: UITableView {
    override func layoutSubviews() {
        super.layoutSubviews()
        // `headerView(forSection:)` is nil for a header that is not on
        // screen, so only visible headers are moved.
        for section in 0..<numberOfSections {
            guard let header = headerView(forSection: section) else { continue }
            let natural = rectForHeader(inSection: section)
            if header.frame != natural {
                header.frame = natural
            }
        }
    }
}
