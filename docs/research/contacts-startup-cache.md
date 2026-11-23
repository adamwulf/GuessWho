# Contact list startup cache (2026-11-23)

A device-local snapshot of the contact rows that Favorites, People and
Organizations show, so a relaunch paints those lists (and their visible
photos) before the unified Contacts fetch finishes. Follows
[`startup-contacts-load.md`](startup-contacts-load.md) §6.1. §1–§7 are the
design (decisions confirmed by Adam on 2026-11-23: keep the full fetch, cache
row fields only, cover all three lists, seed thumbnails at ≤128 px); §8 is the
measurement.

## 1. What the cache can and cannot replace

A row in any of the three lists reads ten values per contact: the Contacts
identifier, the GuessWho identity URL, the contact type, the photo flag, and the
given, family, nick, organization, job-title and department names. Those are
what a row, its sort key, its section letter, its initials avatar and its
subtitle read (`Contact+Search.swift`, `Contact+Display.swift`,
`ContactAvatarPalette`), what an Organizations phantom row is computed from
(people's organization names, no record of that name), and what a favorited
department's row shows (the department name, and whether the organization still
has it).

The rest of the app reads full records from `ContactsRepository.contacts`:
search also matches emails, phones and URLs; the Mail extension's address cache,
LinkedIn matching, relations, the CLI/MCP tools and the detail card all need
fields a row does not have. A row-only snapshot therefore **cannot stand in for
the full fetch**. One full fetch per launch stays the authority, moved off the
first paint:

1. Paint the cached rows, after the change history has proved them current or
   corrected them (§4).
2. Run the full fetch as today. When it lands it replaces the cached rows in one
   diffable pass; when nothing changed, no row moves.

Cached rows never enter `contacts` or its indexes. They live in a separate
provisional list that only the three lists' projections read
(`peopleSectionIDs`, `organizationRowSectionIDs`, the `phantomOrganizations`
property, `favoriteListItems(…, includingProvisionalContacts: true)`, and
`listContact(id:)`), so nothing that edits, matches or exports a contact can see
a partial record (the "lossless edit" hazard in
[`contacts-unified-fetch-key-audit.md`](contacts-unified-fetch-key-audit.md)).
`hasCompletedInitialLoad`, `.contactsRepositoryDidReload` and their consumers
(state restoration, the Mail bridge, the detail card's wait, MCP) are unchanged;
the provisional list has its own notification,
`.contactsRepositoryProvisionalListDidChange`.

**Favorites** are the snapshot's contact rows joined with the favorites list
the app already reads at launch (`Favorites.json`, read by `FavoritesListStore`
in a task started from `AppDelegate.init`). Nothing from the favorites file is
copied into the cache: not the ids, not the order. That file is GuessWho's own
synced data in the sidecar root (iCloud Drive or the local fallback), written
with `.atomic` and the app's default protection class (no data-protection
entitlement, so complete-until-first-authentication). Contact and department
favorites resolve against the cached rows; group, event, guide and place
favorites resolve from their own stores exactly as before.

## 2. File format

One file, `contact-list.snapshot`, written atomically:

| Field | Bytes | Notes |
|---|---|---|
| magic `GWCLSNAP` | 8 | rejects foreign files |
| schema version | 4 | `UInt32` LE, currently 1; any other value → wipe |
| payload length | 8 | `UInt64` LE; must equal the bytes that follow |
| payload SHA-256 | 32 | over the whole payload; mismatch → wipe |
| payload | n | below |

Payload (little-endian; strings as LEB128 length + UTF-8; every read
bounds-checked; trailing bytes, an unknown type or flag, or a count the bytes
can't hold → wipe):

- created-at (seconds since 1970, `Float64`)
- change-history token, captured **before** the fetch that produced the rows
- Contacts accounts fingerprint: SHA-256 of the sorted container identifiers
- iCloud account fingerprint: SHA-256 of the archived `ubiquityIdentityToken`,
  or 32 zero bytes when signed out
- row count, then per row: Contacts identifier, contact type, flags (photo
  available), given, family, nickname, organization, job title, department,
  and the `guesswho://contact/<uuid>` URL(s) in card order — never other URLs.

Binary rather than JSON because decoding ~3,000 rows sits on the paint path;
the reader is short and fully unit-tested (`ContactListSnapshotTests`).

## 3. Location and protection

- `Application Support/GuessWhoDeviceCache/` in the **app's own container** —
  not the App Group (the Mail extension, CLI helper and share extension can't
  read it), not the sidecar root (it never syncs), and apart from
  `GuessWhoSync/` (a wipe can't touch the change cursor or device id).
  Per-device and per-container by construction.
- `isExcludedFromBackup` on the directory and every file, set again after each
  atomic write (an atomic write replaces the file and its attributes).
- **`NSFileProtectionComplete`** on iOS for the directories and every file — the
  strongest class, stricter than GuessWho's own synced data. The only reader is
  a foreground launch, which happens unlocked; GuessWho declares no background
  modes, and prewarming stops before `UIApplicationMain`. A read while locked
  fails, counts as a cache miss, and the launch takes today's path; a write after
  the device locks fails and is skipped, leaving the previous snapshot and its
  token valid (§4). Mac Catalyst does not enforce protection classes: there the
  files rely on the sandbox container and FileVault, and Time Machine honors the
  backup exclusion.
- Not in any export: "Export Debug Logs" zips only the App Group `Logs/`
  folder, and "Open Container Folder" opens the App Group container.
- Logs carry counts, durations, sizes and outcome/wipe reasons; file errors log
  domain and code only (`ContactListCache.codes`) because Foundation's
  descriptions name paths.

## 4. Launch and reconcile

Invariant: **every Contacts change before the snapshot's token is reflected in
its rows.** The adapter reads the token on its serial work queue immediately
before the enumeration that produced the rows, so it holds by construction.
Changes after the token may or may not be in the rows; replaying them is
idempotent (an update re-reads the record's current state; a delete removes it
if present).

Relaunch, Contacts full access, snapshot present
(`ContactListLaunch.prepare`, started by `prefetchForLaunch()` at
`didFinishLaunching`):

1. read and verify the snapshot; decode the rows;
2. compare the iCloud fingerprint and the Contacts accounts fingerprint
   (`listSnapshotSources()`);
3. read the change history since the token — **including GuessWho's own
   writes** (the watcher excludes them because the repository applied them; the
   snapshot predates them, so they must replay);
4. re-read the updated records in one batched unified read (deletes need none);
5. replay the delta onto the rows (the same in-order `ContactWorkingSet` edits
   `ContactsRepository.apply(_:)` makes) and drop the seed photos (§5) of every
   contact it names, under the identity before and after.

**The proof and the full fetch run side by side.** `prefetchForLaunch()` starts
both at once, plus the sidecar corpus walk (timestamps and link counts), which
the launch reload adopts unless a sidecar change stopped it in between. The
proof's Contacts reads (steps 2–4: `listSnapshotSources()`,
`listSnapshotChanges(since:)`, `listSnapshotContacts(localIDs:)`) run on the
adapter's own launch-proof queue with a second `CNContactStore`, not on the
serial queue the fetch uses, so neither waits for the other.

The launch `reload()` starts the cached paint as a side task and fetches with
`fetchAllForLaunch()` at once: it joins the prefetch's flight, or — new — takes
the prefetch's result when that flight already finished alone with no store
change signalled since it began (the benchmark's cold launches showed the scene
setup outlasting the whole fetch, and the reload then fetched a second time).
The paint publishes the proved rows only if it gets there first: the fetch's
return cancels it, a finished launch prefetch skips it (the reload takes that
result at once, or after a store change fetches again with no cached rows, as
an uncached launch does), so cached rows never appear once the real ones exist, and a
proof that finishes after the fetch paints nothing. When the fetch returns, the
reload drops the provisional rows before it sets `contacts`, so a list that
re-renders before the reload publishes (after its sidecar walk) reads the real
rows; the publish then posts as before. The reload saves a new snapshot off
the main thread with the token read before that fetch. Every
cache write after the fetch (that save, an access-loss wipe) waits for the
proof, which may itself wipe the cache, so a wipe can never land on the new
snapshot.

The paint waits for the walk only when it changes which rows show or where: a
time sort (timestamps) or a Linked filter (links). Otherwise the walk only adds
People and Organizations rows' "N links" captions, which then arrive with the
full fetch; Favorites reads neither. On the benchmark simulator the walk takes
~90 ms beside the fetch.

A delta with more than 250 updated records (one batch) skips the paint; the
fetch is already running.

Ordering is stable: provisional and final lists use the same comparator, and a
Contacts-identifier tie-break now follows the name tie-break, so two identically
named contacts can't swap between the two publishes. (This changes the order of
exact duplicates from Contacts' enumeration order to identifier order.)

| Trigger | Effect |
|---|---|
| no snapshot (first launch, after a wipe) | uncached; wipe seeds |
| access not full (denied, restricted, not determined, **limited**) | uncached; wipe snapshot + seeds |
| bad magic, schema version, length, hash, or malformed payload | uncached; wipe snapshot + seeds |
| time sort or Linked filter, and the sidecar walk isn't usable (a sidecar write or change since it began) | no cached paint (it would misorder or show the wrong rows); the fetch paints as before |
| Contacts accounts changed (an account signed in or out) | uncached; wipe snapshot + seeds |
| iCloud account changed (signed out, other Apple ID) | uncached; wipe snapshot + seeds |
| history says DropEverything (expired token, truncated history, database reset) | uncached; wipe snapshot + seeds |
| snapshot unreadable (locked device); accounts, history or batched re-read fails; more than 250 updated records | uncached; seeds wiped; the snapshot is replaced after this launch's fetch |
| full fetch fails and access is no longer full | wipe snapshot + seeds |
| access not full when saving | no save; wipe; no more seed writes |
| change history reset while running (the watcher's full reload) | wipe seeds |

Seeds survive a launch only when its delta was replayed: that alone names the
contacts whose photos changed since they were saved, so every other outcome
(including `missing` and a rejected file) deletes them.

Limited access never reads or writes the cache: its selection changes don't
reliably reach the change history, and a limited grant shouldn't leave a list of
every contact on disk.

## 5. Seed thumbnails

A visible photo needs the full fetch **and** a batched thumbnail read; a row
painted from the cache cannot load its live photo at all (the repository
resolves photos through `contacts`). So the cache also keeps "seed" thumbnails:

- What: the photo a row showed, re-rendered at ≤128 px (avatars are 20–28 pt),
  JPEG, or PNG when the rendering has transparent pixels (a crop past the
  photo's edge).
- Where: `GuessWhoDeviceCache/thumbnails/`, one file per contact named by the
  SHA-256 of its GuessWho ID (or Contacts identifier), so the listing holds no
  identifiers. Header: magic, payload SHA-256; a damaged entry is deleted on
  read. Same protection, backup exclusion and wipes as the snapshot.
- Bound: 2,000 files and 16 MB, least recently verified evicted (trimmed every
  50 writes and after each snapshot save). One seed serves a contact in every
  list, so the budget is per contact, not per list: the benchmark book has 1,937
  contacts with photos at ~5 KB per seed (~10 MB), which fits. Not raised.
- Written by the Favorites, People and Organizations lists and the Mac sidebar
  from each live thumbnail they show (rewritten only when the bytes differ,
  otherwise its date is refreshed), and only once this launch has seen full
  Contacts access; removed when a live load finds no photo; removed for every
  contact a launch or watcher delta names; all removed by a launch that didn't
  replay its delta and by a history reset while running (§4); pruned to the
  current contacts after every snapshot save.
- Shown only as a stand-in: while the cached rows show, a row being
  configured reads its seed synchronously (a ~5 KB file and a 128 px decode,
  nothing writes the cache then), so the photo paints in the same frame as the
  row; once the fetch lands each row loads its live thumbnail exactly as before
  and replaces the seed in place. `ContactPhotoLoader` keeps seeds through the one
  reload that replaces the cached rows so a photo doesn't flash back to
  initials, and drops them on any later data change. The one change no delta
  names is a photo changed on another device through GuessWho's own photo
  storage; it shows its old seed until that verification.

## 6. During the provisional window

From the cached paint until the full fetch lands:

- Rows, sections, the A–Z index, sort orders, the Linked filter, favorite
  stars, phantom organizations, department favorites and seed photos are
  final. People and Organizations rows' "N links" captions are final under a
  time sort or the Linked filter; under a name sort they appear when the full
  fetch lands (a caption added to a row, nothing moves).
- Search matches the cached fields only (names, organization, job title,
  department); email, phone and URL matches join when the fetch lands. An empty
  result shows the loading spinner, as before.
- A contact row tap opens the card, which already waits for the initial load
  (`ContactDetailView` `contact_wait_initial_cache`). A phantom organization or
  favorited department opens once the fetch lands, re-resolved from it, since
  those pages read the full cache.
- Swipe-to-delete and row context menus wait for the full record, as on a row
  that doesn't resolve.
- One deferred opening at a time: a later pick, or leaving the list, cancels it.
- Groups, tags, notes and favorites data are unaffected: they don't read the
  cached rows.

## 7. Privacy review

| Question | Answer |
|---|---|
| What is stored? | Per contact: Contacts identifier, type, photo flag, given/family/nickname, organization, job title, department, GuessWho identity URL; a ≤128 px photo for contacts whose photo a list showed. No notes, phones, emails, addresses, dates, social profiles, relations, other URLs, or favorites data. |
| Where? | App container Application Support only; never the App Group, iCloud, or backups. |
| Protection | `NSFileProtectionComplete` on iOS; sandbox container on Catalyst. |
| Who can read it? | The app process only. |
| When is it removed? | The wipes in §4, and app deletion (the container goes with it). |
| Logged? | Counts, durations, outcomes; file errors as domain/code. |
| Exported? | No; debug export covers the App Group `Logs/` folder only. |
| Integrity | SHA-256 over the payload, schema version, strict decoder; any failure wipes. |

## 8. Measurements

All on the dedicated simulator `GuessWho-StartupBench-Cache` (iPhone 17, iOS
27.2), seeded from inside the simulator by the existing simulator-only seeder:
3,006 contacts, 1,937 with a photo. Release builds with
`CLANG_COVERAGE_MAPPING=NO`, name sort, the default filters. Times are medians,
in ms after `app_delegate_init` unless marked. The raw tables are in
[`contacts-startup-cache.assets/`](contacts-startup-cache.assets/).

### 8.1 Launch milestones

Three times per launch, all from `app_delegate_init`:

- **first rows**: the list's first populated frame (cached rows for the cache
  build);
- **photos ready**: every visible row with a photo shows one (a seed for the
  cache build);
- **full data**: the first frame of rows from the full fetch (for the baseline,
  the same frame as first rows).

**Slowed host, interleaved A/B (the final build).**
[`slowed-host-summary.md`](contacts-startup-cache.assets/slowed-host-summary.md).

- Builds: A = `ead02c2` (main + measurement hooks) and B = `c042ecb`.
- Order: warm in blocks A1, B1, A2, B2 (1 discarded + 3 launches each); cold in
  launches A, B, A, B, A, B (simulator reboot each). The B−A columns are
  medians of paired differences; `mapMs` is each build's overall median.
- The host was throttled and loaded through the run: load average 4 → 246,
  `kernel_task` at 79%, under 1.3 GB free. `app_delegate_init` ran
  1,700–3,500 ms against ~1,100 normally, and the in-process `mapMs` 17–55 ms
  against ~12.
- So absolute times are ~2–3× a normal machine's. The cache's saving scales
  with the fetch's time, so on a normal machine the absolute gains are smaller.
- A pair is flagged when its `mapMs` moved more than 1.5× between A and B,
  meaning the load changed within the pair.

| Tab | Launch | Pairs (flagged) | First rows B−A (B/A) | Photos ready B−A (B/A) | Full data B−A (B/A) | `mapMs` A / B |
|---|---|---|---|---|---|---|
| **Favorites** | warm | 2 (1) | +14 (1.03); unflagged pair −76 | −57 (0.86); unflagged −144 | +191 (1.55); unflagged +26 | 18 / 29 |
| **Favorites** | cold | 3 (2) | −356 (0.79) | −483 (0.74) | −299 (0.83) | 35 / 27 |
| People | warm | 2 (0) | −3 (0.99) | −89 (0.85) | +118 (1.23) | 32 / 32 |
| People | cold | 3 (1) | −1,289 (0.61) | −1,419 (0.59) | −5 (1.00) | 34 / 32 |
| Organizations | warm | 2 (0) | −55 (0.89) | −88 (0.83) | +5 (1.01) | 32 / 29 |
| Organizations | cold | 3 (0) | −960 (0.67) | −1,001 (0.67) | −129 (0.93) | 39 / 31 |

- Every B launch painted from the cache (27 of 27, outcome `used`). Every tab
  showed all 6 visible photos as seeds in the cached frame.
- The launch proof cost ~35 ms warm (history read ~23) and 48–59 ms cold.
- A fetched all contacts twice in 6 of its 9 cold launches; B always fetched
  once. So the cold gains in first rows combine the cache and the double-fetch
  fix (§8.3); a build with only the fix would recover part of them.
- **Full data arrives later on warm launches.** In 4 of the 5 unflagged warm
  pairs it came 26–143 ms later (the fifth −36). The proof runs ahead of the
  fetch on the adapter's queue, and the cached paint and seed decodes take
  main-thread time before the fetched rows publish.
- The cached rows showed for 55–265 ms on warm launches before the full data
  replaced them.
- The "Favorites file coordination timed out after 1.0s" read failure (both
  builds, 8 of 19 cold launches, none warm) left one baseline launch's
  Favorites list empty for the whole launch. It is pre-existing and outside
  this change.

**Normal host, warm, an earlier build (`840ad31`), not interleaved.** Against
the fast-host baseline (`baseline-*-warm.md`), medians of 5 launches:

| Tab | First rows (baseline → cache) | Photos ready | Full data |
|---|---|---|---|
| **Favorites** | 243 → 155 (−88) | — (that build's Favorites seeds were missing; fixed since) | 243 → 236 (−7) |
| People | 277 → 258 (−19) | 344 → 260 (−85) | 277 → 319 (+42) |
| Organizations | 241 → 245 (+4) | 267 → 247 (−21) | 241 → 269 (+28) |

On a normal host, then, warm launches gain most on Favorites (the default
screen) and on photos, and pay ~30–40 ms in time to full data on People and
Organizations.

### 8.2 Change-history costs

From [`history-experiments.md`](contacts-startup-cache.assets/history-experiments.md)
(`--bench-history-experiments`, `StartupBenchmark+History.swift`):

| Read | ms |
|---|---|
| `currentHistoryToken` | 0.1–0.2 |
| history since a token, nothing changed | 10–16 |
| history since a token, 5 contacts changed | 16–21 |
| history since a token, 50 contacts changed | 16–25 (2 of 6 tries ~220) |
| one batched re-read of 50 contacts, all 27 keys | 10–13 (1 try ~220) |

The history is coalesced per contact: a token spanning 165 edits of 50
contacts returns 50 events, so a launch's catch-up costs scale with the number of
contacts changed while GuessWho was closed, not with the number of edits.

### 8.3 The store's speed changes the size of the win

Partway through the work the simulator's Contacts store got 4–10× faster and
stayed fast across reboots: the full fetch's `storeMs` fell from ~830 to
~165–180 ms warm, and a single photo read from ~185 to ~14 ms. It happened
after the store's first external edits (the history experiments), so the old
~830 ms was an artifact of a freshly seeded store, not a property of 3,006
contacts. Every number in §8.1 comes from the store's fast state (the slowed
host slowed the CPU, not the store's state).
The cache takes the full fetch off the first paint, so its saving is roughly
the fetch's time: large on a slow store, a few tens of ms on a fast warm one.

The baseline runs also showed a pre-existing cold-launch double fetch: in 5 of
9 cold launches the prefetch finished before the launch reload asked, and the
reload fetched all 3,006 contacts a second time. `fetchAllForLaunch()` now takes
the finished prefetch (§4), for every launch, cached or not.
