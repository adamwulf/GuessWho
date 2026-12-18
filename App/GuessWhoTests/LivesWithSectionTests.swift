import GuessWhoSync
import SwiftUI
import UIKit
import XCTest
@testable import GuessWho

@MainActor
final class LivesWithSectionTests: XCTestCase {
    func testTitleAndOneRowPerOtherContact() async throws {
        let home = LabeledPostalAddress(label: "home", value: PostalAddress(street: "12 Main St"))
        let residents = ["Ada", "Ben", "Cal"].map { name in
            Contact(givenName: name, postalAddresses: [home], urlAddresses: [
                LabeledValue(label: "GuessWho", value: "guesswho://contact/\(UUID())")
            ])
        }
        let counts = try await rowCounts(residents)
        XCTAssertEqual(counts, [1, 3])
    }

    func testNoAddressLeavesOnlyTheCardHeader() async throws {
        let counts = try await rowCounts([Contact(givenName: "Ada")])
        XCTAssertEqual(counts, [1])
    }

    /// Render with the card's title-as-row style so an empty title is caught too.
    private func rowCounts(_ contacts: [Contact]) async throws -> [Int] {
        let repository = ContactsRepository(
            contacts: StaleSearchContactStore(contacts: contacts), notificationCenter: NotificationCenter()
        )
        await repository.reload()
        let subject = try XCTUnwrap(contacts.last)
        let card = UIHostingController(rootView: List {
            Section { Text("Card") }
            ContactDetailView.LivesWithSection(contact: subject)
        }
        .environment(\.sectionTitlesAsRows, true)
        .environment(repository)
        .environment(ContactPhotoLoader(repository: repository)))
        let window = try HostedWindow(root: card)
        defer { window.tearDown() }
        let list = try XCTUnwrap(window.collectionViews(in: card.view).first)
        return (0..<list.numberOfSections).map { list.numberOfItems(inSection: $0) }
    }
}
