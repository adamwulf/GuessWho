#if targetEnvironment(simulator)
import Contacts
import Foundation
import GuessWhoLogging
import GuessWhoSync
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Simulator-only support for the startup benchmark in
/// `docs/research/startup-contacts-load.md`. The whole file is compiled only
/// for the iOS Simulator (`targetEnvironment(simulator)`), so no device or
/// Mac Catalyst build — Debug or Release — contains any of it.
///
/// Two launch arguments:
///
/// * `--bench-seed-contacts <count> --bench-seed-udid <udid>` writes `count`
///   synthetic contacts (names, several fields, Contacts notes, and photos on
///   about two thirds of them) into THIS simulator's Contacts database, adds
///   GuessWho notes, links, and favorites to a share of them, then exits. It
///   refuses to run unless the simulator's own UDID equals `udid` and its
///   device name starts with `GuessWho-StartupBench`, so it can only ever
///   touch a dedicated benchmark simulator.
/// * `--startup-bench` opens the iPhone shell on the People tab (or the tab
///   `--bench-tab favorites|people|organizations` names) and, once that list
///   first shows its rows, measures how long the visible rows' thumbnails
///   take, then the per-photo cost of thumbnail and full-size loads. Results
///   are `app.startup-bench` log lines.
enum StartupBenchmark {
    static let deviceNamePrefix = "GuessWho-StartupBench"
    private static let log = GuessWhoLog.logger("app.startup-bench")

    static var isStartupBenchRun: Bool {
        ProcessInfo.processInfo.arguments.contains("--startup-bench")
    }

    /// The list a `--startup-bench` run opens on and measures:
    /// `--bench-tab favorites|people|organizations`, People when absent.
    static var launchTab: SidebarTab {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--bench-tab"), index + 1 < arguments.count else {
            return .people
        }
        switch arguments[index + 1] {
        case "favorites": return .favorites
        case "organizations": return .organizations
        default: return .people
        }
    }

    /// Whether this run measures `tab`'s list.
    static func isMeasuring(_ tab: SidebarTab) -> Bool {
        isStartupBenchRun && launchTab == tab
    }

    /// `--bench-no-list-cache`: this benchmark launch runs without the contact
    /// list cache (no proof, no cached paint, no snapshot write), so one build
    /// measures the launch with and without it. The files on disk are left as
    /// they are for the next launch.
    static var disablesContactListCache: Bool {
        isStartupBenchRun && ProcessInfo.processInfo.arguments.contains("--bench-no-list-cache")
    }

    struct SeedRequest {
        let count: Int
        let udid: String
    }

    /// The seed request on the command line, or nil when none was given.
    static var seedRequest: SeedRequest? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let countIndex = arguments.firstIndex(of: "--bench-seed-contacts"),
              countIndex + 1 < arguments.count,
              let count = Int(arguments[countIndex + 1]), count > 0,
              let udidIndex = arguments.firstIndex(of: "--bench-seed-udid"),
              udidIndex + 1 < arguments.count else { return nil }
        return SeedRequest(count: count, udid: arguments[udidIndex + 1])
    }

    // MARK: - Seeding

    /// Seed this simulator, then exit the process. Every guard failure logs
    /// and exits without writing anything.
    @MainActor
    static func seedAndExit(_ request: SeedRequest, repository: ContactsRepository) async {
        let environment = ProcessInfo.processInfo.environment
        let simulatorUDID = environment["SIMULATOR_UDID"] ?? ""
        let simulatorName = environment["SIMULATOR_DEVICE_NAME"] ?? ""
        log.notice("bench seed requested", [
            "count": request.count,
            "requestedUDID": request.udid,
            "simulatorUDID": simulatorUDID,
            "simulatorName": simulatorName,
        ])
        guard !simulatorUDID.isEmpty, simulatorUDID == request.udid,
              simulatorName.hasPrefix(deviceNamePrefix) else {
            log.error("bench seed refused: not the benchmark simulator", [
                "simulatorUDID": simulatorUDID,
                "simulatorName": simulatorName,
            ])
            exit(2)
        }
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            log.error("bench seed refused: Contacts access not granted")
            exit(3)
        }

        let started = DispatchTime.now().uptimeNanoseconds
        let stats: SeedStats
        do {
            stats = try await Task.detached(priority: .userInitiated) {
                try writeContacts(count: request.count)
            }.value
        } catch {
            log.error("bench seed failed writing contacts", error.logContext())
            exit(4)
        }
        log.notice("bench seed contacts written", [
            "contacts": stats.contacts,
            "organizations": stats.organizations,
            "withPhoto": stats.withPhoto,
            "jpeg": stats.jpeg,
            "heic": stats.heic,
            "largePhotos": stats.large,
            "photoBytes": stats.photoBytes,
            "withNote": stats.withNote,
            "durationMs": LoadTiming.milliseconds(since: started),
        ])

        await seedGuessWhoData(repository: repository)
        log.notice("bench seed finished", ["durationMs": LoadTiming.milliseconds(since: started)])
        exit(0)
    }

    struct SeedStats: Sendable {
        var contacts = 0
        var organizations = 0
        var withPhoto = 0
        var jpeg = 0
        var heic = 0
        var large = 0
        var photoBytes = 0
        var withNote = 0
    }

    /// Writes the synthetic contacts in batches. Deterministic: the same
    /// count always produces the same people, fields, and photos.
    nonisolated private static func writeContacts(count: Int) throws -> SeedStats {
        let store = CNContactStore()
        var rng = SplitMix64(seed: 0x6E57_600D_5EED)
        var stats = SeedStats()
        var request = CNSaveRequest()
        var pending = 0
        for index in 0..<count {
            let contact = makeContact(index: index, rng: &rng, stats: &stats)
            request.add(contact, toContainerWithIdentifier: nil)
            pending += 1
            if pending == 50 {
                try store.execute(request)
                request = CNSaveRequest()
                pending = 0
            }
        }
        if pending > 0 { try store.execute(request) }
        return stats
    }

    nonisolated private static func makeContact(
        index: Int,
        rng: inout SplitMix64,
        stats: inout SeedStats
    ) -> CNMutableContact {
        let contact = CNMutableContact()
        stats.contacts += 1
        let isOrganization = rng.chance(0.08)
        let company = Names.companies[rng.index(Names.companies.count)]
        if isOrganization {
            stats.organizations += 1
            contact.contactType = .organization
            contact.organizationName = "\(company) \(Names.companySuffixes[rng.index(Names.companySuffixes.count)])"
        } else {
            contact.givenName = Names.given[rng.index(Names.given.count)]
            contact.familyName = Names.family[rng.index(Names.family.count)]
            if rng.chance(0.2) { contact.middleName = Names.given[rng.index(Names.given.count)] }
            if rng.chance(0.08) { contact.nickname = String(contact.givenName.prefix(3)) }
            if rng.chance(0.03) { contact.namePrefix = "Dr." }
            if rng.chance(0.02) { contact.nameSuffix = "Jr." }
            if rng.chance(0.6) { contact.jobTitle = Names.titles[rng.index(Names.titles.count)] }
            if rng.chance(0.7) { contact.organizationName = company }
            if rng.chance(0.3) { contact.departmentName = Names.departments[rng.index(Names.departments.count)] }
        }
        let handle = "\(contact.givenName.lowercased()).\(contact.familyName.lowercased()).\(index)"
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let domain = "\(company.lowercased().replacingOccurrences(of: " ", with: "")).example.com"

        if rng.chance(0.9) {
            contact.phoneNumbers = (0..<(1 + rng.index(3))).map { n in
                let label = [CNLabelPhoneNumberMobile, CNLabelWork, CNLabelHome][n % 3]
                let number = String(format: "+1 (555) %03d-%04d", rng.index(1000), rng.index(10000))
                return CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: number))
            }
        }
        if rng.chance(0.85) {
            contact.emailAddresses = (0..<(1 + rng.index(3))).map { n in
                let label = [CNLabelWork, CNLabelHome, CNLabelOther][n % 3]
                return CNLabeledValue(label: label, value: "\(handle)\(n == 0 ? "" : "\(n)")@\(domain)" as NSString)
            }
        }
        if rng.chance(0.4) {
            contact.postalAddresses = (0..<(1 + rng.index(2))).map { n in
                let address = CNMutablePostalAddress()
                address.street = "\(100 + rng.index(9900)) \(Names.streets[rng.index(Names.streets.count)])"
                address.city = Names.cities[rng.index(Names.cities.count)]
                address.state = "TX"
                address.postalCode = String(format: "%05d", 70000 + rng.index(9999))
                address.country = "United States"
                address.isoCountryCode = "us"
                return CNLabeledValue(label: n == 0 ? CNLabelWork : CNLabelHome, value: address)
            }
        }
        if rng.chance(0.3) {
            var urls = [CNLabeledValue(label: CNLabelURLAddressHomePage, value: "https://\(domain)/\(handle)" as NSString)]
            if rng.chance(0.5) {
                urls.append(CNLabeledValue(label: "LinkedIn", value: "https://www.linkedin.com/in/\(handle)" as NSString))
            }
            contact.urlAddresses = urls
        }
        if rng.chance(0.3) {
            contact.birthday = DateComponents(year: 1950 + rng.index(55), month: 1 + rng.index(12), day: 1 + rng.index(28))
        }
        if rng.chance(0.1) {
            let date = DateComponents(year: 2000 + rng.index(25), month: 1 + rng.index(12), day: 1 + rng.index(28))
            contact.dates = [CNLabeledValue(label: CNLabelDateAnniversary, value: date as NSDateComponents)]
        }
        if rng.chance(0.2) {
            let profile = CNSocialProfile(urlString: "https://social.example.com/\(handle)", username: handle,
                                          userIdentifier: nil, service: CNSocialProfileServiceTwitter)
            contact.socialProfiles = [CNLabeledValue(label: nil, value: profile)]
        }
        if rng.chance(0.1) {
            let im = CNInstantMessageAddress(username: handle, service: CNInstantMessageServiceJabber)
            contact.instantMessageAddresses = [CNLabeledValue(label: CNLabelHome, value: im)]
        }
        if rng.chance(0.1) {
            let relation = CNContactRelation(name: Names.given[rng.index(Names.given.count)])
            contact.contactRelations = [CNLabeledValue(label: CNLabelContactRelationSpouse, value: relation)]
        }
        if rng.chance(0.4) {
            stats.withNote += 1
            let sentences = 1 + rng.index(rng.chance(0.1) ? 40 : 6)
            contact.note = (0..<sentences).map { _ in Names.noteSentences[rng.index(Names.noteSentences.count)] }
                .joined(separator: " ")
        }
        if rng.chance(0.65) {
            let initials = String(contact.givenName.prefix(1) + contact.familyName.prefix(1))
            let photo = makePhoto(initials: initials.isEmpty ? String(contact.organizationName.prefix(2)) : initials,
                                  rng: &rng)
            contact.imageData = photo.data
            stats.withPhoto += 1
            stats.photoBytes += photo.data.count
            if photo.isHEIC { stats.heic += 1 } else { stats.jpeg += 1 }
            if photo.isLarge { stats.large += 1 }
        }
        return contact
    }

    /// A gradient (or solid) square with initials. Mostly small JPEGs, some
    /// medium, a few large; about one in seven is HEIC when the simulator can
    /// encode it (falls back to JPEG otherwise).
    nonisolated private static func makePhoto(
        initials: String,
        rng: inout SplitMix64
    ) -> (data: Data, isHEIC: Bool, isLarge: Bool) {
        let roll = rng.unit()
        let side: CGFloat
        if roll < 0.70 {
            side = CGFloat(200 + rng.index(200))
        } else if roll < 0.95 {
            side = CGFloat(600 + rng.index(600))
        } else {
            side = CGFloat(2000 + rng.index(1000))
        }
        let hue = CGFloat(rng.unit())
        let solid = rng.chance(0.25)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { context in
            let top = UIColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1)
            let bottom = UIColor(hue: fmod(hue + 0.15, 1), saturation: 0.8, brightness: 0.6, alpha: 1)
            if solid {
                top.setFill()
                context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            } else if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                                colors: [top.cgColor, bottom.cgColor] as CFArray,
                                                locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero,
                                                     end: CGPoint(x: side, y: side), options: [])
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: side * 0.4, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
            let text = initials as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
        }
        let isLarge = side >= 2000
        if rng.chance(0.15), let cgImage = image.cgImage, let heic = encodeHEIC(cgImage) {
            return (heic, true, isLarge)
        }
        return (image.jpegData(compressionQuality: 0.82) ?? Data(), false, isLarge)
    }

    nonisolated private static func encodeHEIC(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// GuessWho's own data on a share of the contacts, written through the
    /// same repository methods the UI uses: notes on 15%, a link on 5%, a
    /// favorite star on 1%, and a viewed stamp on 20%. Each of these gives
    /// the contact its GuessWho identity, as using the app does.
    @MainActor
    private static func seedGuessWhoData(repository: ContactsRepository) async {
        let started = DispatchTime.now().uptimeNanoseconds
        await repository.reload()
        var rng = SplitMix64(seed: 0x51DE_CA12)
        let people = repository.contacts
            .filter { $0.contactType == .person }
            .sorted { $0.displayName < $1.displayName }
        var notes = 0, links = 0, favorites = 0, viewed = 0, failures = 0
        for (index, contact) in people.enumerated() {
            do {
                if rng.chance(0.15) {
                    for n in 0..<(1 + rng.index(3)) {
                        _ = try await repository.addNote(
                            for: contact.contactID,
                            body: Names.noteSentences[rng.index(Names.noteSentences.count)],
                            createdAt: Date(timeIntervalSinceNow: -Double(n * 86_400 + index))
                        )
                        notes += 1
                    }
                }
                if rng.chance(0.05), people.count > 1 {
                    let other = people[(index + 1 + rng.index(people.count - 1)) % people.count]
                    _ = try await repository.addLink(from: contact.contactID, to: other.contactID, note: "")
                    links += 1
                }
                if rng.chance(0.01) {
                    _ = try await repository.toggleFavorite(contact.contactID)
                    favorites += 1
                }
                if rng.chance(0.2) {
                    try await repository.stampViewed(contact.contactID)
                    viewed += 1
                }
            } catch {
                failures += 1
                log.error("bench seed GuessWho data write failed", error.logContext())
            }
        }
        log.notice("bench seed GuessWho data written", [
            "notes": notes, "links": links, "favorites": favorites, "viewed": viewed,
            "failures": failures, "durationMs": LoadTiming.milliseconds(since: started),
        ])
    }

    // MARK: - Photo measurements (`--startup-bench`)

    /// Once the People list first shows rows: how long until every visible
    /// row's thumbnail is loaded (through the same loader the cells use, so
    /// in-flight cell loads are shared, not repeated), then the per-photo
    /// cost of a thumbnail and a full-size load for up to ten contacts with
    /// photos, each read straight from the repository (no cache).
    @MainActor
    static func measurePhotos(
        visibleIDs: [ContactID],
        photoLoader: ContactPhotoLoader,
        repository: ContactsRepository
    ) {
        // Painted from the launch cache: the cells read their seed photos
        // synchronously while being configured for this very frame, so the
        // photos on screen now are the seeds in memory, counted right here.
        // The live ones are measured once the full fetch lands (below).
        let paintedFromCache = repository.isShowingProvisionalContacts
        if paintedFromCache {
            let seeded = visibleIDs.filter { photoLoader.seedThumbnail(for: $0) != nil }.count
            let withPhotoFlag = visibleIDs.filter { repository.listContact(id: $0)?.imageDataAvailable == true }.count
            log.info("bench visible thumbnails ready", [
                "list": "\(launchTab)",
                "visibleRows": visibleIDs.count,
                "withPhoto": seeded,
                "rowsFlaggedWithPhoto": withPhotoFlag,
                "fromCache": true,
                "durationMs": 0,
                "sinceProcessStartMs": StartupMilestone.millisecondsSinceProcessStart(),
            ])
        }
        Task { @MainActor in
            if !paintedFromCache {
                let started = DispatchTime.now().uptimeNanoseconds
                var loaded = 0
                // All loads start at once, as the cells' own loads do.
                let loads = visibleIDs.map { id in
                    Task { @MainActor in await photoLoader.image(for: id, kind: .thumbnail) != nil }
                }
                for load in loads {
                    if await load.value { loaded += 1 }
                }
                log.info("bench visible thumbnails ready", [
                    "list": "\(launchTab)",
                    "visibleRows": visibleIDs.count,
                    "withPhoto": loaded,
                    "fromCache": false,
                    "durationMs": LoadTiming.milliseconds(since: started),
                    "sinceProcessStartMs": StartupMilestone.millisecondsSinceProcessStart(),
                ])
            }
            if paintedFromCache {
                await repository.waitUntilInitialLoadCompletes()
                var live = 0
                let liveLoads = visibleIDs.map { id in
                    Task { @MainActor in await photoLoader.image(for: id, kind: .thumbnail) != nil }
                }
                for load in liveLoads {
                    if await load.value { live += 1 }
                }
                log.info("bench visible thumbnails verified", [
                    "list": "\(launchTab)",
                    "visibleRows": visibleIDs.count,
                    "withPhoto": live,
                    "sinceProcessStartMs": StartupMilestone.millisecondsSinceProcessStart(),
                ])
            }

            let sample = repository.contacts.filter(\.imageDataAvailable).prefix(10).map(\.contactID)
            for kind in [ContactPhotoKind.thumbnail, .fullSize] {
                var fetchMs: [Double] = [], decodeMs: [Double] = [], bytes: [Int] = []
                for id in sample {
                    let fetchStarted = DispatchTime.now().uptimeNanoseconds
                    guard let photo = try? await repository.contactPhotoData(for: id, kind: kind) else { continue }
                    fetchMs.append(LoadTiming.milliseconds(since: fetchStarted))
                    bytes.append(photo.data.count)
                    let decodeStarted = DispatchTime.now().uptimeNanoseconds
                    _ = await Task.detached(priority: .userInitiated) {
                        photo.displayImage(maxDimension: kind == .thumbnail ? 256 : nil)
                    }.value
                    decodeMs.append(LoadTiming.milliseconds(since: decodeStarted))
                }
                log.info("bench photo load", [
                    "kind": kind == .thumbnail ? "thumbnail" : "fullSize",
                    "photos": fetchMs.count,
                    "medianFetchMs": median(fetchMs),
                    "maxFetchMs": fetchMs.max() ?? 0,
                    "medianDecodeMs": median(decodeMs),
                    "maxDecodeMs": decodeMs.max() ?? 0,
                    "medianBytes": median(bytes.map(Double.init)),
                    "maxBytes": bytes.max() ?? 0,
                ])
            }
            if isFetchExperimentRun {
                await runFetchExperiments()
            }
            if isHistoryExperimentRun { await runHistoryExperiments() }
            finish("complete")
        }
    }

    /// Ends a `--startup-bench` run so each run is one blocking
    /// `simctl launch --console-pty`. A second of grace lets the log
    /// destinations drain first.
    @MainActor
    static func finish(_ outcome: String) {
        log.notice("bench run finished", ["outcome": outcome])
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            exit(0)
        }
    }

    /// Ends a run that never reached the People list (a launch failure, a
    /// permission prompt), so a scripted run can't hang.
    @MainActor
    static func armTimeout() {
        guard isStartupBenchRun else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(isFetchExperimentRun || isHistoryExperimentRun ? 120 : 45))
            finish("timeout")
        }
    }

    // MARK: - Fetch experiments (`--bench-fetch-experiments`)

    static var isFetchExperimentRun: Bool {
        ProcessInfo.processInfo.arguments.contains("--bench-fetch-experiments")
    }

    /// Times alternative ways to read the same address book, to see what a
    /// full fetch's time is made of: identifiers only, the list's keys only,
    /// every key the app fetches, every key but the note, and every key read in
    /// parallel slices. Read-only; each variant runs three times and logs its
    /// median. Runs after the launch work so it doesn't disturb it.
    static func runFetchExperiments() async {
        await Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .seconds(2))
            let store = CNContactStore()
            // A copy of `CNContactStoreAdapter.keys` (package-internal).
            let fullKeys: [CNKeyDescriptor] = [
                CNContactTypeKey, CNContactNamePrefixKey, CNContactGivenNameKey, CNContactMiddleNameKey,
                CNContactFamilyNameKey, CNContactPreviousFamilyNameKey, CNContactNameSuffixKey,
                CNContactNicknameKey, CNContactPhoneticGivenNameKey, CNContactPhoneticMiddleNameKey,
                CNContactPhoneticFamilyNameKey, CNContactJobTitleKey, CNContactDepartmentNameKey,
                CNContactOrganizationNameKey, CNContactPhoneticOrganizationNameKey, CNContactNoteKey,
                CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactPostalAddressesKey,
                CNContactUrlAddressesKey, CNContactBirthdayKey, CNContactNonGregorianBirthdayKey,
                CNContactDatesKey, CNContactSocialProfilesKey, CNContactInstantMessageAddressesKey,
                CNContactRelationsKey, CNContactImageDataAvailableKey,
            ].map { $0 as CNKeyDescriptor }
            let listKeys: [CNKeyDescriptor] = [
                CNContactTypeKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey,
                CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey,
                CNContactUrlAddressesKey, CNContactImageDataAvailableKey,
            ].map { $0 as CNKeyDescriptor }
            let withoutNote = fullKeys.filter { ($0 as? String) != CNContactNoteKey }

            func enumerate(_ keys: [CNKeyDescriptor]) -> Int {
                var count = 0
                let request = CNContactFetchRequest(keysToFetch: keys)
                try? store.enumerateContacts(with: request) { _, _ in count += 1 }
                return count
            }
            func identifiers() -> [String] {
                var ids: [String] = []
                let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor])
                try? store.enumerateContacts(with: request) { contact, _ in ids.append(contact.identifier) }
                return ids
            }
            func parallel(_ keys: [CNKeyDescriptor], slices: Int) -> Int {
                let ids = identifiers()
                let size = max(1, (ids.count + slices - 1) / slices)
                let chunks = stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
                // CNContactStore is documented thread-safe and the key
                // descriptors are immutable, but neither is marked Sendable.
                nonisolated(unsafe) let sharedStore = store
                nonisolated(unsafe) let sharedKeys = keys
                let total = LockedCount()
                DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
                    let predicate = CNContact.predicateForContacts(withIdentifiers: chunks[index])
                    let found = (try? sharedStore.unifiedContacts(matching: predicate, keysToFetch: sharedKeys).count) ?? 0
                    total.add(found)
                }
                return total.value
            }
            // Photo paths: ten contacts that have photos, read one at a time
            // (what each list row does today) and as one batch.
            let photoIDs: [String] = {
                var ids: [String] = []
                let request = CNContactFetchRequest(keysToFetch: [
                    CNContactIdentifierKey as CNKeyDescriptor, CNContactImageDataAvailableKey as CNKeyDescriptor,
                ])
                try? store.enumerateContacts(with: request) { contact, stop in
                    if contact.imageDataAvailable { ids.append(contact.identifier) }
                    if ids.count == 100 { stop.pointee = true }
                }
                return ids
            }()
            let ten = Array(photoIDs.prefix(10))
            func single(_ keys: [CNKeyDescriptor]) -> Int {
                ten.reduce(0) { count, id in
                    count + ((try? store.unifiedContact(withIdentifier: id, keysToFetch: keys)) == nil ? 0 : 1)
                }
            }
            func batch(_ ids: [String], _ keys: [CNKeyDescriptor]) -> Int {
                let predicate = CNContact.predicateForContacts(withIdentifiers: ids)
                return (try? store.unifiedContacts(matching: predicate, keysToFetch: keys).count) ?? 0
            }
            let identifierKey = [CNContactIdentifierKey as CNKeyDescriptor]
            let thumbnailKey = [CNContactThumbnailImageDataKey as CNKeyDescriptor]
            let imageKey = [CNContactImageDataKey as CNKeyDescriptor]
            func singleNotUnified(_ keys: [CNKeyDescriptor]) -> Int {
                ten.reduce(0) { count, id in
                    let request = CNContactFetchRequest(keysToFetch: keys)
                    request.predicate = CNContact.predicateForContacts(withIdentifiers: [id])
                    request.unifyResults = false
                    var found = 0
                    try? store.enumerateContacts(with: request) { _, _ in found += 1 }
                    return count + found
                }
            }
            let variants: [(String, () -> Int)] = [
                ("containersQuery", { (try? store.containers(matching: nil).count) ?? 0 }),
                ("groupsQuery", { (try? store.groups(matching: nil).count) ?? 0 }),
                ("photo10SingleThumbnailNotUnified", { singleNotUnified(thumbnailKey) }),
                ("identifiersOnly", { identifiers().count }),
                ("listKeys", { enumerate(listKeys) }),
                ("allKeys", { enumerate(fullKeys) }),
                ("allKeysButNote", { enumerate(withoutNote) }),
                ("allKeysParallel4", { parallel(fullKeys, slices: 4) }),
                ("allKeysParallel8", { parallel(fullKeys, slices: 8) }),
                ("photo10SingleIdentifierKey", { single(identifierKey) }),
                ("photo10SingleThumbnail", { single(thumbnailKey) }),
                ("photo10SingleImage", { single(imageKey) }),
                ("photo10SingleAllKeys", { single(fullKeys) }),
                ("photo10BatchThumbnail", { batch(ten, thumbnailKey) }),
                ("photo100BatchThumbnail", { batch(photoIDs, thumbnailKey) }),
                ("photo10BatchImage", { batch(ten, imageKey) }),
                ("allThumbnailsEager", { enumerate(thumbnailKey) }),
                ("allImagesEager", { enumerate(imageKey) }),
            ]
            for (name, run) in variants {
                var times: [Double] = []
                var count = 0
                for _ in 0..<3 {
                    let started = DispatchTime.now().uptimeNanoseconds
                    count = run()
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                }
                log.info("bench fetch experiment", [
                    "variant": name,
                    "contacts": count,
                    "medianMs": String(format: "%.1f", median(times)),
                    "minMs": String(format: "%.1f", times.min() ?? 0),
                ])
            }
        }.value
    }

    nonisolated private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

/// A count several threads add to.
private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0

    func add(_ amount: Int) {
        lock.lock()
        total += amount
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return total
    }
}

/// Small deterministic generator so a seed is reproducible.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func chance(_ probability: Double) -> Bool { unit() < probability }
    mutating func index(_ upperBound: Int) -> Int { Int(next() % UInt64(max(upperBound, 1))) }
}

private enum Names {
    static let given = [
        "Aaliyah", "Aaron", "Abigail", "Adam", "Adrian", "Aiden", "Alana", "Alejandro", "Alex", "Alice",
        "Amara", "Amelia", "Ana", "Andre", "Angela", "Anika", "Anthony", "Aria", "Arjun", "Ava",
        "Benjamin", "Bianca", "Brandon", "Brianna", "Caleb", "Camila", "Carlos", "Caroline", "Chen", "Chloe",
        "Christopher", "Claire", "Daniel", "Daniela", "David", "Diego", "Dmitri", "Elena", "Eli", "Elijah",
        "Emily", "Emma", "Ethan", "Eva", "Fatima", "Felix", "Gabriel", "Grace", "Hana", "Hannah",
        "Hiro", "Ian", "Isabella", "Isaac", "Jack", "Jacob", "James", "Jasmine", "Javier", "Jin",
        "John", "Jordan", "José", "Julia", "Kai", "Kate", "Kenji", "Laila", "Layla", "Leo",
        "Liam", "Lily", "Lucas", "Lucy", "Maria", "Mateo", "Maya", "Mei", "Mia", "Michael",
        "Mohammed", "Nadia", "Naomi", "Nathan", "Nina", "Noah", "Olivia", "Omar", "Owen", "Priya",
        "Rafael", "Ravi", "Rosa", "Ryan", "Samuel", "Sara", "Sofia", "Sophie", "Tariq", "Zoe",
    ]
    static let family = [
        "Abe", "Adams", "Ahmed", "Alvarez", "Anderson", "Bailey", "Baker", "Bennett", "Brooks", "Brown",
        "Campbell", "Carter", "Castillo", "Chang", "Chen", "Clark", "Collins", "Cook", "Cooper", "Cruz",
        "Davis", "Diaz", "Edwards", "Evans", "Fischer", "Flores", "Foster", "García", "Gomez", "Gonzalez",
        "Gray", "Green", "Gupta", "Hall", "Harris", "Hernández", "Hill", "Hughes", "Ito", "Jackson",
        "James", "Jensen", "Johnson", "Jones", "Kelly", "Khan", "Kim", "King", "Kowalski", "Kumar",
        "Lee", "Lewis", "Li", "Lopez", "Martin", "Martínez", "Miller", "Mitchell", "Moore", "Morales",
        "Morgan", "Müller", "Murphy", "Nakamura", "Nguyen", "Novak", "O'Brien", "Okafor", "Ortiz", "Park",
        "Patel", "Perez", "Peterson", "Phillips", "Price", "Ramirez", "Reed", "Reyes", "Richardson", "Rivera",
        "Roberts", "Robinson", "Rodriguez", "Rossi", "Sanchez", "Sato", "Schmidt", "Scott", "Shah", "Singh",
        "Smith", "Sullivan", "Suzuki", "Taylor", "Thomas", "Torres", "Turner", "Wang", "Williams", "Zhang",
    ]
    static let companies = [
        "Acme", "Apex", "Blue Harbor", "Brightline", "Cedar", "Cobalt", "Copperleaf", "Driftwood", "Evergreen",
        "Falcon", "Granite", "Harbor", "Ironwood", "Juniper", "Keystone", "Lakeside", "Lumen", "Maple",
        "Meridian", "Northwind", "Oakridge", "Orbit", "Pinnacle", "Quarry", "Redwood", "Riverstone",
        "Sable", "Summit", "Tidal", "Union", "Vertex", "Willow", "Zenith",
    ]
    static let companySuffixes = ["Labs", "Group", "Partners", "Studio", "Systems", "Ventures"]
    static let titles = [
        "Engineer", "Senior Engineer", "Product Manager", "Designer", "Director", "VP of Sales", "Recruiter",
        "Founder", "Analyst", "Consultant", "Account Executive", "Data Scientist", "Architect", "Partner",
    ]
    static let departments = ["Engineering", "Sales", "Marketing", "Design", "Finance", "Operations", "Research"]
    static let streets = ["Main St", "Oak Ave", "Elm St", "Congress Ave", "Lamar Blvd", "Guadalupe St", "6th St"]
    static let cities = ["Austin", "Houston", "Dallas", "San Antonio", "El Paso", "Fort Worth", "Waco"]
    static let noteSentences = [
        "Met at the regional developer meetup.",
        "Prefers email over phone calls.",
        "Follow up about the partnership proposal next quarter.",
        "Introduced by a mutual friend from the design community.",
        "Interested in offline-first sync and mobile architecture.",
        "Has two kids and coaches youth soccer on weekends.",
        "Discussed hiring plans for the platform team.",
        "Sent the slide deck after the conference talk.",
        "Allergic to peanuts; remember for team dinners.",
        "Moving to a new role at the start of next year.",
    ]
}
#endif
