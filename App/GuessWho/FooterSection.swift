import SwiftUI

extension EnvironmentValues {
    /// When true, a `FooterSection` draws its footer as the section's last row
    /// instead of as its footer. Set it on a `List` whose style pins section
    /// footers (`.inset`, `.plain`); see `FooterSection` for why.
    @Entry var sectionFootersAsRows = false
}

/// A list `Section` with a footer that scrolls with the list. Use it in place
/// of `Section { … } footer: { … }` in a list whose style can pin footers.
///
/// By default the footer is the section's footer. In a list that sets
/// `\.sectionFootersAsRows`, the footer is instead the section's last row,
/// drawn where the footer would be, so the list has no footer to pin. A
/// footer that draws nothing (an `if` that is false) adds no row.
///
/// Why: a list style that pins section footers (`.inset`, which the contact
/// card uses on Mac Catalyst) holds a section's footer at the bottom of the
/// pane while the section's rows scroll up behind it, until the end of the
/// section scrolls into view. SwiftUI has no API to stop a `List` from
/// pinning its footers. A row never pins.
struct FooterSection<Content: View, Footer: View>: View {
    @Environment(\.sectionFootersAsRows) private var footersAsRows

    private let content: Content
    private let footer: Footer

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        if footersAsRows {
            Section {
                content
                footer.modifier(SectionFooterRow())
            }
        } else {
            Section {
                content
            } footer: {
                footer
            }
        }
    }
}

/// Places a footer that is drawn as a row on the same pixels the `.inset`
/// list draws the footer: the same text style and position under the
/// section, with no separator and no row background. Measured against the
/// `.inset` list's footer in the iPad idiom, which the Catalyst app uses.
private struct SectionFooterRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            // The list's footer text style, which a row does not get on its
            // own. Footer lines sit closer together than a row's footnote
            // text, hence the tight leading. A footer that sets its own font
            // or color (the "more…" link) keeps it.
            .font(.footnote.leading(.tight))
            .foregroundStyle(.secondary)
            // The list's minimum row height (52 points in the iPad idiom) is
            // taller than a one-line footer (42). Keep the text at the top of
            // the row, where the footer draws it, so the extra 10 points
            // land below the text rather than above it.
            .frame(maxHeight: .infinity, alignment: .top)
            // The footer's own top and bottom margins. The default leading
            // and trailing row insets already line the text up with the
            // footer's.
            .listRowInsets(.top, 8)
            .listRowInsets(.bottom, 6)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
