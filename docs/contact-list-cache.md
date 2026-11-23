# Contact list startup cache

A relaunch paints Favorites, People and Organizations from a device-local
snapshot of their rows, proved current against the Contacts change history,
before the launch's full Contacts fetch lands. The fetch still runs every launch
and replaces the cached rows. Design, privacy review and measurements:
[`research/contacts-startup-cache.md`](research/contacts-startup-cache.md).

## Pieces

| Type | Role |
|---|---|
| `ContactListSnapshot` | The rows (ten list fields per contact, no notes/phones/emails/addresses), the change-history token read before the fetch that produced them, and iCloud + Contacts-account fingerprints. `replay` applies a change delta. |
| `ContactListSnapshotCodec` | Binary format: magic, schema version, length, SHA-256, strict bounds-checked payload. |
| `ContactListCache` | The files: `contact-list.snapshot` and `thumbnails/` in the directory the app passes (`Application Support/GuessWhoDeviceCache/` in the app container). Backup-excluded; complete file protection on iOS; one lock around every operation. |
| `ContactListLaunch.prepare` | Launch proof: full access, snapshot checks, fingerprints, `listSnapshotChanges(since:)` (own writes included), one batched re-read, replay. Wipes when the cache is wrong. |
| `ContactsRepository` | `prefetchForLaunch()` starts the proof, the fetch and the sidecar walk together; the launch `reload()` paints the proved rows (`.contactsRepositoryProvisionalListDidChange`) beside its `fetchAllForLaunch()`, cancels that paint when the fetch returns, and saves a new snapshot after a winning reload. |
| `ContactPhotoLoader` + `ContactThumbnailSeed` | Seed photos (≤128 px) shown until the live thumbnail answers. |

## Rules

- **Cached rows never enter `contacts`.** They live in
  `listCacheState.provisional` and are read only through `peopleSectionIDs`,
  `organizationRowSectionIDs`, the `phantomOrganizations` property,
  `favoriteListItems(…, includingProvisionalContacts: true)` and
  `listContact(id:)`. Use those only to paint a row or to navigate by its
  `ContactID`; anything that edits, matches, exports or shows a card uses
  `contact(id:)` and the full cache. `hasCompletedInitialLoad` and
  `.contactsRepositoryDidReload` mean exactly what they meant before.
- **The token invariant.** A snapshot's rows reflect every Contacts change
  before its token. Only save rows with the token the adapter read before the
  fetch that produced them (`fetchAllWithHistoryToken()`); never pair rows with
  a later token (a watcher's cursor), because the history read excludes
  nothing the rows might lack.
- **The proof never delays the fetch.** Its Contacts reads go through the
  `listSnapshot…` protocol methods, which the adapter runs on their own queue
  and store, and the reload fetches without waiting for it. Cached rows paint
  only before the fetch returns, and not at all once the launch prefetch's
  fetch has landed (the reload takes that result at once, or after a store
  change fetches again, as an uncached launch would); a late proof paints
  nothing. The cached rows are dropped the moment the fetch returns, before
  the reload's sidecar walk and publish, so a list re-rendering on the new
  `contacts` reads the real rows. Cache writes after the fetch wait for the
  proof (`saveTail` starts with it).
- **Change the format → bump `ContactListSnapshot.currentSchemaVersion`.** An
  old file is wiped, never migrated; the launch's own fetch rebuilds it.
- **Full access only.** Limited, denied, restricted or undetermined access
  never reads or writes the cache, and wipes it. Seed writes wait until this
  launch has seen full access (`seedWritesAllowed`) and stop when a save finds
  it gone.
- **A paint that needs the sidecar walk waits for it.** Under a time sort or
  a Linked filter the cached rows paint only with the early walk's timestamps
  and links; if that walk isn't usable, there is no cached paint that launch.
- **Seeds need a replayed delta.** A launch keeps its seed photos only when it
  replayed the change history (outcome `used`); every other outcome, and a
  history reset while running, deletes them. Each snapshot save prunes seeds to
  the current contacts.
- **Logging.** Counts, durations, outcomes and wipe reasons only; file errors
  through `ContactListCache.codes` (domain and code). Never a name, identifier,
  or field value.
- A new list that should paint from the cache: observe
  `.contactsRepositoryProvisionalListDidChange`, render through the
  provisional-aware projections above, show `seedThumbnail(for:)` until
  `image(for:kind:savesLaunchSeed: true)` answers (when it answers nil, show
  `seedThumbnail(for:)` again, which a "no photo" answer has already cleared,
  then the initials), and defer any page that reads the full cache until
  `waitUntilInitialLoadCompletes()`.

## Checking a launch

Each launch logs one `contact list cache launch` line (`sync.contact-list-cache`)
with `outcome` (`used`, `missing`, `access-<level>`, `rejected-<reason>`,
`history-reset`, `icloud-account-changed`, `contacts-accounts-changed`,
`accounts-read-failed`, `history-read-failed`, `refetch-failed`,
`too-many-changes`, `unreadable`) and
its phase times (`readMs`, `accountsMs`, `historyMs`, `refetchMs`,
`replayMs`), then `contact list snapshot saved` after the fetch. The list
milestones (`<list>_first_populated_frame`) carry `cached=true` when the
cached rows painted first, and `<list>_first_loaded_frame` marks the first
rows from the full fetch. `full contact fetch reused` means the launch reload
took a prefetch that finished before it asked.
