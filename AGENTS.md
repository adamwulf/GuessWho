# GuessWho

## Product principle: sidecar is an implementation detail, never a user-facing concept

From the user's perspective there is **one** kind of contact and **one** kind
of event. The sidecar is how we persist GuessWho-only data (notes, tags,
links, favorites) for records whose source-of-truth lives in Contacts.app /
Calendar.app, but the user never sees, names, or chooses "sidecar" anywhere
in the UI. We hide the seam.

Concrete consequences — do NOT add UI that violates these, and remove any you
find:

- **Never offer "Unlink from Calendar" / "Unlink from Contacts."** Unlinking
  surfaces the sidecar/EventKit boundary as a user concept. The only way for
  a user to remove GuessWho data is to delete the record outright; the
  underlying Calendar.app / Contacts.app entry is unaffected. The
  `unlinkEvent` / `unlinkContact` service methods may still exist for
  migration/repair, but no UI should call them.
- **Never offer a "pick from existing Calendar event" / "pick from existing
  Contact" flow.** Adoption happens automatically when the user opens a row
  the EventKit/Contacts adapter surfaces — `EventDetailView` mints the
  sidecar on first load via the adopt-on-load path in `reload()`. No
  user-facing "link to a calendar event" or "link to a contact" affordance.
- **"Add event" / "Add contact" always creates a brand-new GuessWho record.**
  It must not present a picker over EventKit / Contacts results.
- The detail view's title, fields, and actions read identically whether the
  record is sidecar-only, EventKit-only (ephemeral, pre-adoption), or
  EventKit+sidecar. List rows use a single icon per kind (one icon for
  events, one for contacts) — never branch icon on `isLinked` /
  source-of-truth.
- Internal vocabulary stays internal. Strings like "sidecar," "reconcile,"
  and "GuessWho" (as a noun for our private records) MUST NOT appear in
  any user-facing label, message, or banner. The carve-out is **debug-mode
  surfaces** (the contact-row reconcile checkmark, the contact detail Debug
  section, debug toggle copy in Settings, log breadcrumbs) —
  those are for the developer, not the user, and the vocabulary helps
  diagnose issues. Anything visible without flipping the debug switch
  must use plain-language: "contact," "event," "notes," "tags," "storage,"
  etc.

When in doubt: if a label, button, or sheet uses the word "sidecar,"
"link," "unlink," "EventKit," "Calendar event," or "existing contact,"
it's almost certainly wrong. Rephrase in terms of the user's mental model
(events, contacts, notes, tags) or remove it.

## Repo layout

- `Sources/GuessWhoSync/` — the storage + sync engine (Swift Package).
  Sidecar storage, EventKit/Contacts adapters, model types (`Event`,
  `Contact`, `ContactLink`, `ContactNote`, `EventTag`, `SidecarKey`,
  `MapsGuide`, `MapsPlace`, `GroupIdentity`, `GroupFolderTree`).
- `App/GuessWho/` — the app target. SwiftUI + UIKit (Catalyst 3-column
  shell, iPhone tab-bar shell). Detail views, list view controllers,
  scene delegate.
- `App/GuessWhoLinkedIn/` — the LinkedIn Safari Web Extension.
- `App/GuessWhoChrome/` — the LinkedIn Chrome/Brave extension. NOT a second
  code copy: `build.sh` assembles it from the Safari extension's `Resources/`
  plus a Chrome-specific manifest/background (localhost handoff). See its
  `README.md` for build/test/Web-Store instructions.
- `App/GuessWhoShare/` — the iOS share extension: share a LinkedIn profile
  URL from the LinkedIn app and it re-opens in Safari, where the Safari
  extension captures it; share an Apple Maps guide link and it bounces into
  the app via the wake scheme for import. Bounce-only — no parsing, no
  storage, no entitlements. iOS only (not Catalyst).
- `App/GuessWhoAppKitBridge/` — in-process AppKit `.bundle` for the rare
  AppKit-only needs on Catalyst (e.g. `NSOpenPanel`).
- `App/GuessWhoMailExtension/` — the Apple Mail extension: a NATIVE macOS
  MailKit `.appex` embedded only in the Catalyst app. Highlights mail from
  favorite people, journals metadata for mail from known people, and adds a
  recipient-details popover to compose windows. Like `guesswho-cli`, its
  target lives in `App/guesswho-cli.xcodeproj` and a nested `xcodebuild`
  (the app's "Build and Embed GuessWhoMailExtension" phase) builds, embeds,
  and signs it. Links only GuessWhoLogging (logs to `mail-*.log`).
- `App/GuessWhoMailShared/` — the Foundation-only file formats the Mail
  extension shares with the app through the App Group (contact cache,
  incoming-message journal, address/Message-ID handling), compiled into both
  targets. See `docs/apple-mail-extension.md`.
- `Sources/GuessWhoLogging/` — `GuessWhoLog`, a thin facade over
  FellerBuncher (swift-log) for file logging.
- `Tests/` — XCTest + swift-testing suites for the package.

## Documentation

Current, code-accurate docs live in `docs/`. Read the relevant one before
touching that subsystem:

- [`docs/contact-identity.md`](docs/contact-identity.md) — **the** identity
  contract: `ContactID` (the app's opaque token), GuessWho ID vs. `localID`,
  unified-only fetch, the four reconciliation cases. Read before any
  identity/reconcile/fetch work.
- [`docs/linkedin-safari-extension.md`](docs/linkedin-safari-extension.md) —
  the LinkedIn extension + extension↔app handoff: App Group / iCloud
  wiring, Debug-vs-Release ids, the wake-URL flow, match→diff→confirm→save.
- [`docs/apple-mail-extension.md`](docs/apple-mail-extension.md) — the Apple
  Mail extension: target/embed rules, the App Group `Mail/` files (contact
  cache and incoming-message journal) and their version rules, the bounded,
  fenced claim → settle lifecycle for draining the journal, what the
  extension reads and stores, the best-effort `message://` link, and how to
  enable and hand-check it in Mail.
- [`docs/maps-guides.md`](docs/maps-guides.md) — the Apple Maps guide
  import: the share-link/protobuf format, guide/place sidecars, MapKit
  place-ID resolution, and the Guides tab's entry points.
- [`docs/group-folders.md`](docs/group-folders.md) — folders that organize
  groups: the stored parent assignments, the pure `GroupFolderTree`
  projection (deletion redirects, cycle suppression), the repository commands,
  a folder's combined member list, why group identity is independent of
  placement, and what an older build does with the new directory. Read before
  touching the Groups list, group identity, or the group hierarchy.
- [`docs/sidecar-compatibility.md`](docs/sidecar-compatibility.md) — the
  forward-compatibility contract for synced envelopes: what an older build
  preserves, and the rules a storage change must keep.
- [`docs/mail-activity.md`](docs/mail-activity.md) — incoming-mail activity
  on contacts: the `mailActivity:<uuid>` cells, Message-ID normalization and
  hashing, the forward-only `lastInteracted` merge, retention, tombstones, and
  the repository notifications. Read before touching mail activity or any code
  that walks every cell of a contact envelope.
- [`docs/highlighted-emails.md`](docs/highlighted-emails.md) — emails the user
  drops onto a contact ("Highlighted Emails"): the `highlightedEmail:<uuid>`
  cells, kept apart from mail activity because the sender can be anyone (so
  `lastInteracted` never moves), the user curates them (no retention), and the
  user can remove one (tombstone; a re-drop revives it). Covers the
  Message-ID-derived id, the overlay/revive write rules, the repository
  surface, its change notification, the contact card's whole-profile drop
  target (a UIKit drop interaction on the `List`'s collection view, because
  of SwiftUI bug FB24490454, with the system drop progress UI turned off)
  and its hand-test log, the two phases of a Mail drop (the row from the
  `message:` URL at once, the `.eml`'s sender and sent date later, never
  reviving a removed row), and the section. Also covers a dropped web,
  `mailto:`, or `tel:` link, which the same drop target adds to the
  contact's website, email, or phone rows through `addContactValues` (one
  call per drop, then a card re-load). Read before touching highlighted
  emails, the card's drop target, a drop onto a SwiftUI `List`, or any code
  that walks every cell of a contact envelope.
- [`docs/profile-photos.md`](docs/profile-photos.md) — a contact's photos: many
  photos with one current, and Contacts holding only that one. Covers the
  add-only `contactPhoto` cells and why pointers never move between cells, the
  rules for every write, dedup by SHA-256, the crop editor and its coordinates,
  All Photos, older encrypted files, changes made in Contacts.app, and what a
  failed write leaves behind. Read before touching contact photos, a `.dat`
  file's lifetime, or `ContactPhotoSourceTracker`.
- [`docs/contact-list-cache.md`](docs/contact-list-cache.md) — the launch
  cache that paints Favorites, People and Organizations from a device-local
  snapshot proved current by the Contacts change history: where cached rows
  may be read (never `contacts`), the token invariant, the schema-version and
  full-access rules, seed thumbnails, and the launch log lines. Read before
  touching launch loading, the contact lists' data sources, or the list photo
  loader.
- [`docs/autocomplete.md`](docs/autocomplete.md) — text-field autocomplete:
  how a field opts in (`.autocomplete(text:candidates:)` +
  `.autocompleteMenuHost()`), the shared filter, the candidate lists, and
  the keyboard/tap interaction. Read before adding suggestions to a field.
- [`docs/contacts-notes-entitlement-application.md`](docs/contacts-notes-entitlement-application.md)
  and [`docs/research/contact-note-134092-strategy.md`](docs/research/contact-note-134092-strategy.md)
  — how to obtain the `com.apple.developer.contacts.notes` entitlement, and
  the research behind the TestFlight-only 134092 note-save crash.

`docs/` holds **only** current docs (so `grep docs/` is trustworthy). Big
build plans live in `plans/`; superseded plans are moved to `archive/` with
an `ARCHIVED` banner — don't treat those as guidance.

## Building & testing

All commands are verified to build/pass on the current tree.

### App target (`xcodebuild`)

Build the app target from the `App/` directory. Use a local
`.build/DerivedData` so the package checkouts land alongside the build
products (easier dependency analysis).

- **Mac Catalyst:**
  ```sh
  xcodebuild -project App/GuessWho.xcodeproj -scheme GuessWho \
    -destination 'platform=macOS,variant=Mac Catalyst' \
    -derivedDataPath .build/DerivedData build
  ```
- **iPhone simulator** (pick an installed simulator name/OS from
  `xcrun simctl list devices available`):
  ```sh
  xcodebuild -project App/GuessWho.xcodeproj -scheme GuessWho \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.0' \
    -derivedDataPath .build/DerivedData build
  ```

### `Package.resolved` is ALWAYS committed, NEVER gitignored

**Both** `Package.resolved` lockfiles are always committed and are never
gitignored, so the exact built dependency set is recorded at every commit hash:

1. the **package-root** lockfile next to `Package.swift`
   (`./Package.resolved`), regenerated with `swift package resolve`; and
2. the **app workspace** lockfile at
   `App/GuessWho.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

There is **no** `Package.resolved` ignore rule anywhere in `.gitignore` — not
even a root-only `/Package.resolved`. We always commit both files so that we
know exactly what was built at each commit hash.

The app workspace lockfile is also load-bearing for the build: the app build
has automatic dependency resolution disabled, so a missing, stale, or untracked
`Package.resolved` breaks the build with:

> resolved file is required when automatic dependency resolution is disabled
> and should be placed at … `Package.resolved`

After adding, removing, or repinning any package dependency in `Package.swift`
or the Xcode project, re-resolve and commit **both** updated lockfiles. Don't
hand-edit a resolved file; change `Package.swift` / the project and re-resolve:

```sh
swift package resolve
git add Package.resolved

xcodebuild -project App/GuessWho.xcodeproj -scheme GuessWho \
  -resolvePackageDependencies -derivedDataPath .build/DerivedData
git add App/GuessWho.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
```

### Sync package (`swift`)

The `GuessWhoSync` package (storage + sync engine, no app shell) builds
and tests straight from the repo root with SwiftPM:

```sh
swift build          # compile GuessWhoSync + GuessWhoSyncTesting
swift test           # run Tests/GuessWhoSyncTests (XCTest + swift-testing)
```

Run a single test or suite with `swift test --filter <name>`. The same
targets are also exposed as the `GuessWhoSync` / `GuessWhoSyncTesting`
Xcode schemes.

### `guesswho-cli` helper: generated `BuildSettings.swift`

The helper reads its CLI/MCP App Group id from a compiled-in constant,
`BuildSettings.GUESSWHO_CLI_APP_GROUP` in `App/guesswho-cli/BuildSettings.swift`.
That file is regenerated on every build by the `Generate BuildSettings.swift`
Run Script phase in `guesswho-cli.xcodeproj`, from `$(GUESSWHO_CLI_APP_GROUP)`
(`Config/CLIAppGroup-*.xcconfig`, INV-4). Never hand-edit it, and never read
the id from the `Info.plist` via `Bundle.main` — under the `/usr/local/bin`
symlink launch `Bundle.main` mis-resolves and the key comes back `nil` (this
was the original bug).

**Git:** the file is committed holding the **Release** value, so Release/CI
builds regenerate it identically and leave the tree clean. A **Debug** build
rewrites it to the `.debug` value; never commit that, and silence the churn
with `git update-index --assume-unchanged App/guesswho-cli/BuildSettings.swift`.

## Identity: the GuessWho URL and unified contacts

A contact is identified **only** by its GuessWho ID — a UUID the package mints
and stores as a `guesswho://contact/<uuid>` URL on the contact. `Contact.localID`
(Apple's unified `CNContact.identifier`) is an internal, transient lookup token;
never persist, compare, or key GuessWho data on it. The package always works
with Apple-unified contacts, and reconciliation collapses any contact carrying
multiple GuessWho IDs onto one canonical ID.

**See [`docs/contact-identity.md`](docs/contact-identity.md)** for the full
treatment — GuessWho ID vs. `localID`, the unified-only fetch model, the four
reconciliation cases, and why callers must use the GuessWho ID. Read it before
touching identity or reconciliation.

Keep these concepts distinct: a Contacts **relationship** is a name-only
`CNContactRelation` resolved best-effort for UI; a sidecar **contact link** is a
durable `Link` between GuessWho-ID endpoints. Details and the package-caller
identity contract are in `docs/contact-identity.md`.

## Platforms

- **Mac Catalyst:** 3-column `UISplitViewController` shell driven by
  `GuessWhoSceneDelegate`. Sidebar → list (supplementary) → detail
  (secondary). Selecting a row REPLACES the secondary column.
- **iPhone / iPad (non-Catalyst):** tab-bar shell. Selecting a row PUSHES
  the detail onto the active tab's nav stack.

Both shells host the same SwiftUI detail views
(`ContactDetailView`, `EventDetailView`) inside `UIHostingController`s.

## Conventions

- No `git -C` — operate from the worktree.
- Use `grep`, not `rg`.
- Never silence an error by commenting it out; fix the underlying cause.
- Slow is smooth; smooth is fast. Be methodical.

## Logging

All logging goes through swift-log (`Logger`), which FellerBuncher writes to the
per-process log file. Don't add `os.Logger`, `NSLog`, or `print`. Two existing
exceptions: the share extension has no App Group to log into, so it uses
`os.Logger`, and the Debug-only sample-data seeding uses `NSLog`.

- **Keep the message a fixed string and put values in a context dictionary.** Do
  not interpolate values into the message:
  ```swift
  // App target (GuessWhoLogging's overload takes a plain dictionary):
  Self.log.notice("guide imported", ["guideID": id])
  Self.log.error("guide import failed", error.logContext(["guideID": id.uuidString]))

  // GuessWhoSync (plain swift-log, so it takes Logger.Metadata):
  Self.log.error("contact photo restore failed",
                 metadata: error.logMetadata(["localID": .string(localID)]))
  ```
  The extras passed to `logContext` must be strings.
- **Context holds IDs, counts, and states.** Never log names, note text, email
  addresses, phone numbers, web addresses, message subjects, or file contents.
  Identify a contact with `contactID.logValue`, its GuessWho ID. Before a contact
  exists, log a count or a position instead.
- **Log an error with `error.logContext()` / `error.logMetadata()`, never with
  `error.localizedDescription` alone.** That text can reduce to "The operation
  couldn't be completed. (Type error 0.)", which drops the enum case and its
  payload (a real keychain `-34018` was lost this way). The context carries
  `error`, `errorDomain`, `errorCode`, an enum's `errorCase`, and the domain and
  code of an `NSUnderlyingErrorKey` error. A struct's own fields aren't captured,
  so log a wrapper's `underlying` error directly. Never dump a whole `userInfo`,
  because it can hold a whole contact. Use `error.logCodes()` for an error about a
  file the user chose, because Foundation's description names the file.
- **These helpers live in `GuessWhoSync`.** The Mail extension doesn't link it and
  logs `LoggedError.fingerprint` instead, so an error's text can't put a path or
  an address in its log. The Safari extension, `GuessWhoLogging`, and
  `LinkedInLocalhostReceiver` put the error text in the context dictionary.
  `GuessWhoMCPTransport` links neither `GuessWhoSync` nor `GuessWhoLogging`, so it
  does the same through swift-log's `metadata:`.
- **`errorCase` prints an enum error's payload.** An error enum whose payload can
  hold user data must define a `debugDescription` that leaves it out, as
  `SidecarStoreError` does.
- **Those fields are developer-facing.** Show users `localizedDescription`, and
  give an error type that can reach an alert a plain-language `LocalizedError`.
- **Log every failure you catch and don't rethrow.** A failure recorded only in
  a property or swallowed as "best-effort" leaves no trace in the log.

# Codex

Codex agents run inside an outer filesystem and process sandbox. A command
that works in a normal interactive shell may fail before the compiler reaches
project code. Treat the permission profile and writable roots supplied for the
current session as authoritative; do not assume the whole home directory,
Developer directory, simulator database, or system log directories are
writable.

## Compilation paths

- Put DerivedData, SwiftPM build products, package checkouts, module caches,
  and other generated output inside the current writable worktree whenever
  the build tool supports an explicit path.
- The system Xcode installation and SDKs may be readable while their usual
  support directories are not writable. Use only the writable roots declared
  by the harness. Commonly available scratch locations are the worktree,
  explicitly listed cache directories, and temporary directories, but verify
  availability from the active permission profile.
- Do not redirect caches or change `HOME` merely to bypass the sandbox unless
  the task requires it and the resulting location is explicitly writable.
  Never write into the main checkout or another agent worktree from an
  isolated worktree.
- Keep each shell invocation to one command when the harness requires it. Do
  not use pipelines, command chaining, subshells, or an environment-prefix
  wrapper if the command allow-list rejects those forms.

## Xcode and simulator constraints

- `xcodebuild` can initialize CoreSimulator and related launchd services even
  for a generic destination or a Mac Catalyst build. The outer sandbox may
  deny those services, system log paths, filesystem event streams, or
  simulator support directories and may terminate `xcodebuild` before
  compilation begins.
- Errors such as `Operation not permitted`, `sandbox_apply` failures,
  unavailable CoreSimulatorService, or an early signal termination are
  environment failures unless compiler diagnostics show that project sources
  were actually compiled.
- Do not weaken access control, expose package internals, change production
  behavior, or edit project settings merely to make a sandbox-limited compile
  start. Use the intended public API and validate as much as the environment
  permits.

## SwiftPM and tests

- SwiftPM normally creates its own child sandbox. In an already sandboxed
  harness this can fail with `sandbox_apply` before the package manifest is
  evaluated. The SwiftPM `--disable-sandbox` option may avoid that nested
  sandbox, but it does not expand the outer harness permissions.
- Tests that need simulator services, backup attributes, restricted
  user-library locations, or filesystem behavior outside writable roots can
  fail for environmental reasons. Prefer a relevant targeted test when
  possible, while still running the requested broader suite when the
  environment supports it.
- A successful package build does not prove that an application target
  compiles. Conversely, an Xcode process that never reaches `CompileSwift`
  does not establish a source-code failure.

## Reporting verification

Always report the exact verification command and outcome. Separate source
diagnostics from harness limitations, include the first actionable
environmental error, and never claim that a build or test passed when the
sandbox prevented it from running. If full verification is blocked, perform
safe static checks or narrower compiler checks that use allowed tools, then
clearly state what remains to be run outside the sandbox.
