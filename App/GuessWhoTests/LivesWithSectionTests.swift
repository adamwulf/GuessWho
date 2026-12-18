import GuessWhoSync
import SwiftUI
import Testing
import UIKit
@testable import GuessWho

@MainActor
@Suite("Contact card Lives with section", .serialized)
struct LivesWithSectionTests {
    @Test
    func titleAndOneRowPerOtherContact() async throws {
        let home = LabeledPostalAddress(label: "home", value: PostalAddress(street: "12 Main St"))
        let residents = ["Ada", "Ben", "Cal"].map { name in
            Contact(givenName: name, postalAddresses: [home], urlAddresses: [
                LabeledValue(label: "GuessWho", value: "guesswho://contact/\(UUID())")
            ])
        }
        #expect(try await rowCounts(residents) == [1, 3])
    }

    @Test
    func noAddressLeavesOnlyTheCardHeader() async throws {
        #expect(try await rowCounts([Contact(givenName: "Ada")]) == [1])
    }

    /// Render with the card's title-as-row style so an empty title is caught too.
    private func rowCounts(_ contacts: [Contact]) async throws -> [Int] {
        let repository = ContactsRepository(
            contacts: StaleSearchContactStore(contacts: contacts), notificationCenter: NotificationCenter()
        )
        await repository.reload()
        let subject = try #require(contacts.last)
        let card = UIHostingController(rootView: List {
            Section { Text("Card") }
            ContactDetailView.LivesWithSection(contactID: subject.contactID)
        }
        .environment(\.sectionTitlesAsRows, true)
        .environment(repository)
        .environment(ContactPhotoLoader(repository: repository)))
        let window = try HostedWindow(root: card)
        defer { window.tearDown() }
        let list = try #require(window.collectionViews(in: card.view).first)
        return (0..<list.numberOfSections).map { list.numberOfItems(inSection: $0) }
    }
}
