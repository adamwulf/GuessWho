# Contact list startup cache — design (2026-11-23)

Design for a device-local snapshot of the People list, so a relaunch paints the
list (and its visible photos) before the ~0.8 s unified Contacts fetch
finishes. Follows [`startup-contacts-load.md`](startup-contacts-load.md) §6.1.
Measurements will be added below the design once they exist; every number
here that is not cited is a budget, not a measurement.

## 1. What the cache can and cannot replace

The People list needs nine values per row: the Contacts identifier, the
GuessWho identity URL, the contact type, the photo flag, and the given, family,
nick, organization and job-title names. That is all a row, its sort key, its
section letter, its initials avatar and its subtitle read
(`Contact+Search.swift`, `Contact+Display.swift`, `ContactAvatarPalette`).

The rest of the app reads full records from `ContactsRepository.contacts`:
search also matches emails, phones and URLs; the Mail extension's address cache,
LinkedIn matching, relations, organizations/departments, the CLI/MCP tools and
the detail card all need fields the row does not have. A minimal snapshot
therefore **cannot stand in for the full fetch**. The design keeps one full
fetch per launch as the authority and moves it off the first paint:

1. Paint the cached rows, after the change history has proved them current or
   corrected them (§4).
2. Run the full fetch exactly as today. When it lands it replaces the cached
   rows in one diffable pass; when nothing changed, no row moves or repaints
   visibly.

Caching every field (notes, phones, emails, addresses) would remove the full
fetch from relaunch entirely, but puts the whole address book on disk a second
time; that is Open Question 1.

Cached rows never enter `contacts` or its indexes. They live in a separate
provisional list that only the list surfaces read, so nothing that edits,
matches or exports a contact can see a partial record (the "lossless edit"
hazard in [`contacts-unified-fetch-key-audit.md`](contacts-unified-fetch-key-audit.md)).
`hasCompletedInitialLoad`, `.contactsRepositoryDidReload` and every consumer of
them (state restoration, the Mail bridge, the detail card's wait) are
unchanged; the provisional list has its own notification.

## 2. File format

One file, `contact-list.snapshot`, written atomically:

| Field | Bytes | Notes |
|---|---|---|
| magic `GWCLSNAP` | 8 | rejects foreign files |
| schema version | 4 | `UInt32` LE; any other value → wipe |
| payload length | 8 | `UInt64` LE; must equal the bytes that follow |
| payload SHA-256 | 32 | over the whole payload; mismatch → wipe |
| payload | n | below |

Payload (little-endian, strings as varint length + UTF-8, every read
bounds-checked; anything malformed → wipe):

- created-at (seconds since 1970, `Double`)
- change-history token (bytes) captured **before** the fetch that produced the
  rows (§4)
- Contacts accounts fingerprint: SHA-256 of the sorted container identifiers
- iCloud account fingerprint: SHA-256 of the archived
  `ubiquityIdentityToken`, or 32 zero bytes when signed out
- row count, then per row: Contacts identifier, contact type, flags
  (photo-available), given, family, nickname, organization, job title, and the
  `guesswho://contact/<uuid>` identity URL(s) — only those, never other URLs.

A binary layout rather than JSON: decoding ~3,000 rows is on the paint path,
and the hand-rolled reader is short, bounds-checked and fully unit-tested.
The history token sits in the header so the history read can start before the
rows are decoded.

## 3. Location and protection

- `Application Support/GuessWhoDeviceCache/` in the **app's own container** —
  not the App Group (so the Mail extension, CLI helper and share extension
  cannot read it) and not the sidecar root (so it never syncs to iCloud).
  Per-device and per-container by construction.
- `isExcludedFromBackup` on the directory and on every file, set after each
  write (an atomic write replaces the file and its attributes).
- Data protection **`NSFileProtectionComplete`** on the directory and every
  file (`.completeFileProtection` on write). The only reader is a foreground
  launch, which happens unlocked. GuessWho declares no background modes and
  prewarming stops before `UIApplicationMain`, so no code path needs the file
  while locked; if one ever does, the read fails, is treated as a cache miss,
  and the launch takes today's path. A write that lands after the device locks
  fails the same way and is skipped; the previous snapshot and its token stay
  valid (§4). `completeUntilFirstUserAuthentication` would buy nothing here.
  On Mac Catalyst the classes are not enforced; the file sits in the app's
  sandbox container (FileVault + sandbox), and backup exclusion is honored by
  Time Machine.
- Not in any export: "Export Debug Logs" zips only the App Group `Logs/`
  folder, and "Open Container Folder" opens the App Group container.
- Logs carry counts, durations, sizes and outcome/wipe reasons only — never a
  name, identifier or any field value.

## 4. Launch and reconcile

Invariant: **every Contacts change before the snapshot's token is reflected in
its rows.** The token is read on the adapter's serial work queue immediately
before the enumeration that produced the rows, so it holds by construction.
Changes after the token may or may not be in the rows; replaying them is
idempotent (an update re-reads the record's current state; a delete removes it
if present).

Relaunch, Contacts full access, snapshot present:

1. `didFinishLaunching` (where `prefetchForLaunch()` starts the full fetch
   today) starts the launch pipeline off the main actor instead:
   1. read + verify the snapshot header; decode the rows;
   2. compare the accounts fingerprint (`fetchSources()`, ~0.3 ms per
      `startup-contacts-load.md` §3) and the iCloud fingerprint;
   3. read the change history since the token — **including GuessWho's own
      writes** (the watcher excludes them because the repository already
      applied them; the snapshot predates them, so they must replay);
   4. if the delta has updates, re-read them in one batched unified read
      (`fetch(localIDs:)`, ~180–200 ms); deletes need no read;
   5. apply the delta to the rows (the same in-order `ContactWorkingSet` edits
      `ContactsRepository.apply(_:)` makes).
   Then it starts the full fetch, which the launch `reload()` joins through the
   adapter's single-flight as today.
2. `reload()` starts its early sidecar walk as today, awaits the pipeline's
   result and the walk (timestamps and link counts, so a time sort or a
   Linked filter paints in its final order with its badges), publishes the
   provisional rows, then awaits the full fetch.
3. The full fetch publishes exactly as today. The provisional list is dropped
   in the same main-actor turn, so a list never sees both.
4. After a winning reload (Contacts access still full), the rows of `contacts`
   are written to a new snapshot with the token read before that fetch,
   off the main thread.

Steps 1.3–1.4 sit in front of the full fetch on the adapter's serial queue, so
they delay the authoritative data by the history read (cost being measured;
§8) plus, only when Contacts changed while GuessWho was closed, one batched
read. To bound that, a delta with more updates than one batch (250) skips the
provisional paint and goes straight to the full fetch.

Ordering is stable: the provisional and the final list are sorted by the same
comparator. A Contacts-identifier tie-break is added after the existing
name tie-break so two identically named contacts can't swap between the two
publishes.

Fallback to today's path (no provisional paint) and **wipe**:

| Trigger | Wipe |
|---|---|
| no snapshot (first launch, after a wipe) | — |
| access is not full (denied, restricted, not determined, **limited**) | snapshot + thumbnails |
| bad magic, schema version, length, hash, or a malformed payload | snapshot |
| accounts fingerprint changed (an account signed in/out of Contacts) | snapshot + thumbnails |
| iCloud fingerprint changed (signed out, or another Apple ID) | snapshot + thumbnails |
| history read returns DropEverything (token expired, history truncated, database reset) | snapshot + thumbnails |
| history read or batched re-read fails | — (kept; next launch retries) |
| delta has more than 250 updates | — (overwritten after this launch's reload) |
| a reload's fetch fails, or access is no longer full when saving | snapshot + thumbnails |

Contacts never surfaces limited-access selection changes reliably through
history, so limited access never reads or writes the cache.

## 5. Thumbnails

Visible photos are the bigger win: today they need the full fetch **and** a
~200 ms batched thumbnail read before they show, and the provisional rows alone
cannot load them (a live photo load resolves the contact through `contacts`).
So the cache also keeps small "seed" thumbnails:

- What: the image the list would show, re-rendered at ≤128 px (list avatars are
  28 pt), JPEG, or PNG when the rendered image has transparency (a crop that
  extends past the photo).
- Where: `GuessWhoDeviceCache/thumbnails/`, one file per contact, named by
  SHA-256 of the contact's GuessWho ID (or Contacts identifier before it has
  one); same protection, backup exclusion and wipe rules as the snapshot.
  Header: magic, version, payload SHA-256; a bad entry is deleted.
- Bound: at most 2,000 files and 16 MB; least-recently-verified evicted.
- Written through on every live thumbnail load (only when the bytes differ;
  otherwise its date is refreshed), deleted when a live load finds no photo,
  and deleted for every contact named in a launch or watcher delta.
- Shown only while the repository has not completed its initial load. Every
  seed shown is then verified: once the full fetch lands, rows load their live
  thumbnail exactly as today and the result replaces the seed in place. The
  seed stays on screen until then, so the hand-off does not flash the initials
  placeholder. A photo changed on another device through GuessWho's own photo
  storage (not Contacts) is the one change no delta names; it shows its old
  seed until that verification, at most one launch.

## 6. During the provisional window

From the provisional paint until the full fetch lands (~0.8 s at 3,006
contacts, the same moment the list shows its first rows today):

- Rows, sections, the A–Z index, sort orders, the Linked filter, link badges,
  favorite stars and seed photos are final.
- Search matches the cached fields only (names, organization, job title);
  email/phone/URL matches join when the full fetch lands. An empty result shows
  the loading spinner, as today, not "No people match".
- Tapping a row opens the card, which already waits for the initial load
  before showing anything (`ContactDetailView` `contact_wait_initial_cache`).
- Swipe-to-delete and the row context menu resolve through the full cache and
  so are unavailable until it lands (as on a row that does not resolve today).
- Groups, tags, notes and favorites data are unaffected: they do not read the
  provisional list.

## 7. Privacy review

| Question | Answer |
|---|---|
| What is stored? | Per contact: Contacts identifier, type, photo flag, given/family/nickname, organization, job title, GuessWho identity URL; a ≤128 px photo for contacts whose photo was shown. No notes, phones, emails, addresses, dates, social profiles, relations or other URLs. |
| Where? | App container Application Support only; never the App Group, iCloud, or backups. |
| Protection | `NSFileProtectionComplete`; Catalyst: sandbox container. |
| Who can read it? | The app process only. |
| When is it removed? | The wipe triggers in §4 and §5, and app deletion (the container goes with it). |
| Logged? | Counts, durations, outcomes only. |
| Exported? | No; debug export covers the App Group `Logs/` folder only. |
| Integrity | SHA-256 over the payload, schema version, strict decoder; any failure wipes. |

## 8. Measurement plan

Same harness, simulator only (`startup-contacts-load.md` §1): a new dedicated
`GuessWho-StartupBench-Cache` simulator, 3,000 synthetic contacts seeded inside
it, Release without coverage, warm (5 runs) and cold (3 runs), medians.
Baseline = today's main on that simulator. New milestones: the provisional
first frame, visible seed thumbnails, and visible thumbnails verified live,
beside the existing first populated frame and visible thumbnails. Change-history
read costs (empty delta, 5/50 changes, unified vs. not, with and without own
writes) are measured first, since they sit in front of the full fetch.

## 9. Open questions

1. Keep the full fetch on every launch (this design), or cache every field so a
   relaunch needs none?
2. Favorites is the default launch screen on iPhone and Mac. Paint it (and the
   Catalyst sidebar's favorite rows) from the snapshot too, or People only?
3. Seed thumbnails at ≤128 px, 2,000 files / 16 MB — acceptable?
