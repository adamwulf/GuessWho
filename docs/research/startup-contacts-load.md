# Startup contacts load — iOS Simulator benchmark (2026-11-23)

How long GuessWho takes to show the People list, and its photos, on launch;
where that time goes; what changed; and what is left. Measured on a dedicated
iOS Simulator seeded with synthetic contacts. **No measurement or seeding
touched the Mac's own Contacts, iCloud, or any account**: the benchmark ran only
as an iOS Simulator app, and the seeder runs inside that simulator and refuses
to write unless the simulator's UDID and name match (see §1).

**TL;DR.** Every *unified* Contacts query pays a fixed cost for unification
that does not depend on how many records it returns — about **180 ms per query**
at 3,006 contacts, plus about **0.2 ms per record** (§3). The full launch fetch
pays it once (~840 ms warm), but every list row paid it again for its
thumbnail, one row after another, so the visible thumbnails appeared
**1.8 s (warm) to 2.2 s (cold) after the list**. Batching those reads, plus
four smaller fixes, cut the app-attributable time to visible thumbnails by
**60%** (warm 2.89 → 1.16 s, cold 3.88 → 1.53 s) and to the first rows by
**17–27%** (warm 1.11 → 0.92 s, cold 1.64 → 1.20 s); §5. The remaining big
item is the full fetch itself, which no key set or parallelism can shrink (§3);
only a device-local snapshot of the list can take it off the relaunch critical
path, and that is a new on-disk file awaiting a decision (§6).

## 1. Setup

| Item | Value |
|---|---|
| Simulator | `GuessWho-StartupBench`, iPhone 17, iOS 27.2 (24B8117), UDID `2AF9F0FC-8C7F-4453-908B-5994A40BB211`; created for this work, deleted afterwards |
| Host | MacBook Pro (Apple Silicon), macOS 27.3, Xcode toolchain with Instruments 27.2 |
| Build | Release (`-O`, whole-module), built with `CLANG_COVERAGE_MAPPING=NO` — see the note below |
| Data | 3,006 contacts: 3,000 synthetic + the simulator's 6 defaults; 241 organizations; 1,937 with a photo (1,655 JPEG, 282 HEIC; 70% 200–400 px, 25% 600–1,200 px, 97 at 2,000–3,000 px; 35 MB of image data); 1,165 with a Contacts note; 90% with 1–3 phones, 85% with 1–3 emails, 40% with addresses, plus URLs, birthdays, dates, social profiles, IM, relations |
| GuessWho data | 759 notes, 143 links, 43 favorites, 557 viewed stamps (written through the repository, so each touched contact carries its GuessWho identity); local sidecar root (the simulator is not signed in to iCloud) |

**Coverage instrumentation.** `xcodebuild -configuration Release build` with the
`GuessWho` scheme compiles with `-profile-generate` / coverage mapping (the
scheme gathers coverage), which inflates CPU. Every number here comes from a
build with `CLANG_COVERAGE_MAPPING=NO`; the build log was checked for
`profile-generate` (0 hits). Earlier reports in this folder that profiled
"Release" through the same scheme may have measured an instrumented binary.

**Seeding.** `App/GuessWho/Support/StartupBenchmark.swift` is compiled only for
the iOS Simulator (`#if targetEnvironment(simulator)`), so no device or Mac
Catalyst build contains it. `--bench-seed-contacts <n> --bench-seed-udid
<udid>` checks `SIMULATOR_UDID == udid` and that `SIMULATOR_DEVICE_NAME` starts
with `GuessWho-StartupBench`, then writes deterministic synthetic contacts in
batches of 50 and exits. Before seeding, the device was listed by UDID and
name, and Contacts/Calendar access was granted with `simctl privacy` on that
UDID only.

**Measurement.** `--startup-bench` opens the iPhone shell on the People tab,
records milestones, measures the visible rows' thumbnails and ten per-photo
thumbnail/full-size loads once the list shows rows, then exits. Milestones are
`startup milestone` log lines (`app.startup-load`), timed from process creation
(kernel `p_starttime`), plus the package's `contacts reload phases` and `full
contact enumeration` lines; all also emit points-of-interest signposts. Logs
were read with `simctl spawn <udid> log show` after enabling info persistence
for the app's subsystem. Driver and parser:
[`run_startup_bench.sh`](startup-contacts-load.assets/run_startup_bench.sh),
[`parse_startup_logs.py`](startup-contacts-load.assets/parse_startup_logs.py).

- **Warm (relaunch):** the app terminated and launched again with the simulator
  running. One discarded warm-up launch after each install, then the recorded
  runs.
- **Cold:** the simulator shut down and booted before each launch, the two
  builds installed alternately before each reboot. The first launch attempt
  after a boot was often refused by launchd (`Launchd job spawn failed`, not an
  app crash), so a cold launch lands ~5–20 s after boot; cold numbers are
  noisier than warm ones.

## 2. Baseline

Commit `547a594` (harness only, no optimization). Medians; [min–max] where
the spread matters. Full tables:
[warm](startup-contacts-load.assets/baseline-warm.md) (5 runs),
[cold](startup-contacts-load.assets/baseline-cold.md) (3 runs).

| Phase | Warm ms | Cold ms |
|---|---|---|
| process start → `AppDelegate.init` (simulator dyld, §3) | 1,171 | 1,402 |
| `AppDelegate.init` → reload starts (scene setup on main) | 98 | 234 |
| Contacts fetch (Contacts' own time / our CN→`Contact` mapping) | 840 (828 / 11) | 1,064 (1,041 / 18) |
| index build (`setContacts`) | 4 | 5 |
| sidecar corpus walk (after the fetch) | 74 | 99 [93–223] |
| publish: People snapshot build + diffable apply | 69 (46 + 22) | 80 (54 + 25) |
| **first populated frame**, since process start | **2,258** | **2,998** [2,799–3,235] |
| **app init → first populated frame** | **1,107** | **1,638** [1,398–1,728] |
| visible thumbnails (9 rows, 6 with photos), after the frame | 1,770 | 2,225 |
| **app init → visible thumbnails ready** | **2,891** | **3,882** [3,443–4,025] |

Photos, per photo (ten contacts with photos, read one at a time through the
repository, no cache):

| | Warm fetch / decode ms | Cold fetch / decode ms | bytes (median / max) |
|---|---|---|---|
| thumbnail | 175 / 1.0 | 213 / 1.3 | 6.7 KB / 9.1 KB |
| full size | 178 / 0.2 | 210 / 0.2 | 8.4 KB / 25 KB |

Decoding is negligible; each photo's time is one unified Contacts read (§3).
The ten sampled contacts are the first photo contacts in Contacts' order, so
they are small images; size barely moves a single read (all thumbnails 804 ms
vs. all full images 1,127 ms for 35 MB).

Exactly one full fetch and one reload ran per launch, and the People list
applied two snapshots (empty, then 2,765 rows), so there were no duplicate
fetches or redundant list updates to remove.

## 3. What a Contacts query costs

`--bench-fetch-experiments` times read shapes against the same 3,006-contact
store after launch (warm, each the median of 3 tries; two launches,
[run 1](startup-contacts-load.assets/fetch-experiments-run1.log) and
[run 2](startup-contacts-load.assets/fetch-experiments-run2.log)):

| Read | run 1 ms | run 2 ms |
|---|---|---|
| `containers(matching: nil)` / `groups(matching: nil)` | — | 0.3 / 0.2 |
| enumerate all contacts, identifier only | 786 | 880 |
| enumerate all, the list's 9 keys only | 781 | 913 |
| enumerate all, the app's 27 keys (today's launch fetch) | 849 | 929 |
| enumerate all, 27 keys minus the note | 831 | 829 |
| all 27 keys, split into 4 / 8 parallel identifier slices | 1,490 / 1,641 | 1,484 / 1,609 |
| 10 photo contacts, one unified read each: identifier only | 1,854 | 1,790 |
| … thumbnail / full image / all 27 keys | 1,840 / 1,827 / 1,780 | 1,749 / 1,761 / 1,754 |
| the same 10 thumbnails, one read each **without unification** | — | 24 |
| 10 / 100 thumbnails in **one** unified read | 183 / 201 | 184 / 201 |
| 10 full images in one unified read | 183 | 184 |
| every thumbnail (eager, 3,006 contacts) / every full image | 804 / 1,127 | 811 / 1,165 |

So a unified read costs about **180 ms no matter what it returns**, plus
**~0.2 ms per contact**, and the fixed part is unification: the same single
reads without it cost 2.4 ms each. Consequences:

- **The key set barely matters** (identifiers only is 93–95% of the full fetch),
  so fetching "list keys first, the rest later" would save ~60 ms while making
  every cached `Contact` partial — a lossless-edit hazard
  ([`contacts-unified-fetch-key-audit.md`](contacts-unified-fetch-key-audit.md)).
  Not done.
- **Parallel slices are slower**: each slice pays the fixed cost and contactsd
  serializes them. Not done.
- **Per-record reads are where the time was going**: each list row's
  thumbnail, each record of a change delta, and (outside this work) each
  group in a membership check paid the full ~180 ms. Batching them is the
  main change here.
- Non-unified reads are fast but would show a different photo or field values
  for a contact linked across accounts, so they are not used.

Eager vs. lazy photos: loading every thumbnail up front costs 804 ms (about
one full fetch) and every full image 1,127 ms. Loading lazily but batched costs
one ~185–200 ms read per screenful of rows, and only the rows the user sees.
Lazy + batched stays the design; full images are still read one at a time,
only for an opened card (~180 ms warm, ~210 ms cold, decode ≤0.5 ms).

Before `AppDelegate.init` the simulator spends ~1.1 s in `_dyld_sim_prepare`
(an App Launch trace's main thread is in dyld_sim from 488 ms to ~1.6 s). That
is the simulator's dyld building its launch closure; the app embeds only two
frameworks, and a device or Mac does not pay this. The app-attributable time to
the first rows is therefore `app_delegate_init → contacts_list_first_populated_frame`.

## 4. Changes

All behavior-preserving. Tests are in
`Tests/GuessWhoSyncTests/StartupLoadBatchingTests.swift`, plus the
prefetch-join test in `CNContactStoreAdapterTests.swift` and the in-claim walk
stop in `FileSystemSidecarStoreTests.swift`.

1. **Batched thumbnail reads** (`ContactThumbnailBatcher`,
   `ContactStoreProtocol.loadThumbnailImageData(localIDs:)`). The rows'
   requests that arrive together (a 10 ms window, then whatever queued during
   the read) become one unified read of up to 250 identifiers. Callers get
   the same three outcomes as the single read: bytes, `nil` for no photo, or
   `contactNotFound`. A batch that fails fails its requests and caches
   nothing. The adapter reads any identifier the batch didn't return on its
   own, so a result never differs from the old per-row read.
2. **Batched delta re-reads** (`fetch(localIDs:)`, `ContactWorkingSet`). A
   change delta's updated records are read in one query, then applied in
   history order to a working copy that makes exactly the old array edits in
   O(n + m) rather than O(n × m). If the batch fails, each record is read on
   its own as before.
3. **Sidecar walk overlaps the fetch.** `reload()` starts its corpus walk
   alongside the Contacts fetch. The engine counts its own sidecar writes
   (`localWriteGeneration`); if any landed while the walk ran, the reload walks
   again exactly as before, so a stamp or link written during the fetch is
   never hidden. Remote changes still supersede through `refreshGeneration`,
   and advancing it also stops the early walk if it is still reading
   (`CorpusWalkStop`), because nothing will use its result. One cost remains:
   on iCloud storage the file watcher's launch-time full refresh can land
   during the fetch (the benchmark used a local root, which has no watcher).
   The old code then skipped the reload's walk. Now whatever the early walk
   had read by then is discarded: up to one extra read of the sidecar corpus
   for that launch, off the main thread and off the critical path. The
   breadcrumb tells the cases apart (§7).
4. **Sort keys computed once per contact** for list sorts, with the same
   comparator, so the order is unchanged (People snapshot build 46.4 → 32.1 ms
   warm, median `list: first rows buildMs` in the committed tables, on every
   reload post — including the one each contact open causes).
5. **Launch prefetch** (`ContactsRepository.prefetchForLaunch()`): when access
   is already granted, the launch fetch starts before the scene is built and
   the reload joins it through the adapter's single-flight (logs show one
   fetch, `callers=2`). Nothing is fetched before access is granted.

Both batched reads are protocol requirements with defaults that loop the
single read, so every other conformer (the in-memory store, test stores, the
sample-data store) behaves as it did.

Kept in the code at near-zero cost, for regression checks: `startup milestone`
lines and signpost events (`app_delegate_init`, `did_finish_launching`,
`scene_will_connect`, `contacts_reload_started`/`_finished`,
`contacts_list_first_snapshot`, `contacts_list_first_populated_frame`), the
`contacts reload phases` and `full contact enumeration` breadcrumbs, and
signpost intervals `contacts_reload`, `contacts_enumerate`,
`contacts_batch_fetch`, `contacts_batch_thumbnails`, `contacts_list_snapshot`.

## 5. After

Commit `98e4a22`. Full tables: [warm](startup-contacts-load.assets/after-warm.md)
(5 runs), [cold](startup-contacts-load.assets/after-cold.md) (3 runs;
[the build before the prefetch](startup-contacts-load.assets/after-cold-before-prefetch.md)
for reference).

| Phase | Warm before → after | Cold before → after |
|---|---|---|
| reload waits on the fetch (fetch now starts at `didFinishLaunching`) | 840 → 759 | 1,064 → 807 |
| sidecar walk on the critical path | 74 → 0 | 99 → 0 |
| publish (snapshot build + apply) | 69 → 54 | 80 → 67 |
| **app init → first populated frame** | **1,107 → 917 (−17%)** | **1,638 → 1,199 (−27%)** |
| first populated frame, since process start | 2,258 → 2,073 | 2,998 → 2,652 |
| visible thumbnails, after the frame | 1,770 → 227 | 2,225 → 290 |
| **app init → visible thumbnails ready** | **2,891 → 1,156 (−60%)** | **3,882 → 1,532 (−61%)** |
| visible thumbnails ready, since process start | 4,038 → 2,312 | 5,242 → 2,958 |

Still one full fetch per launch (now `started` + `joined callers=2`), one
reload, two list snapshots. Per-photo single reads are unchanged (each is still
one unified query, ~176–186 ms warm); what changed is that a screenful of rows
now shares one.

Where the app-attributable 917 ms (warm) now goes: ~95 ms of launch and scene
setup before the reload runs (overlapped by the fetch), the fetch's remaining
~759 ms, 4 ms of indexing, and 54 ms to build and apply the list on the main
thread. The fetch is 83% of it.

## 6. What is left

1. **The full Contacts fetch on every launch** (~835 ms warm, ~1.1 s cold at
   3,006 contacts). Its cost is one unified query and cannot be cut by key
   choice or parallelism (§3). The one way to take it off a *relaunch's*
   critical path is a device-local snapshot of the contact list (Application
   Support next to the change-history cursor, excluded from backup, never
   iCloud), shown at once and then corrected by the change-history delta since
   the token captured before that snapshot's fetch, falling back to a full
   fetch on DropEverything, a bad token, or permission that isn't fully
   granted. That is a new on-disk file holding contact data, so it is waiting
   on a decision; it would not help a first launch.
2. **Simulator pre-main** (~1.1–1.4 s in `_dyld_sim_prepare`): simulator-only,
   not app work.
3. **Main-thread publish** (~54 ms warm): 32 ms building the sorted sections
   (mostly `localizedCaseInsensitiveCompare`) and 21 ms in the diffable apply.
   Small next to the fetch.
4. **The early walk on iCloud storage is unmeasured.** The simulator had no
   iCloud account (by design), so the file watcher never ran. On a device
   where the watcher's launch pass usually lands after the early walk started
   but before the fetch ended, the overlap adds up to one background corpus
   read per launch (§4, item 3). A pass that lands after the fetch costs
   nothing extra (the old code dropped its walk then too). The `earlyWalk`
   breadcrumb shows how often each happens (§7).

Measured and rejected: list-keys-first two-phase fetch (saves ~60 ms, makes
cached contacts partial), parallel identifier slices (slower), non-unified
reads (wrong data for linked contacts), eager photo loading (costs a full
fetch's worth up front for photos nobody looks at).

Seen along the way, outside launch, each paying the ~180 ms per unified query
per item (not changed here):

- `CNContactStoreAdapter.fetchGroupMemberships(contactLocalID:)` runs one
  unified query per group to find a contact's groups (1 + 1 + groups ×
  ~180 ms per contact-card open on this store).
- `sources(forContactLocalID:)` runs one unified query per account.
- `renameDepartment` re-reads each edited contact on its own.
- A contact with a GuessWho-stored photo reads Contacts' photo again
  (`photoAfterCheckingSystemSource`), one or two more queries per photo.
- The first GuessWho write to a contact (the Case-A identity mint) took
  0.5–1.5 s each while seeding.

## 7. Checking on a real device

The milestones and breadcrumbs are in every build, so a real launch's log
(Mac: Help → Export Debug Logs; iPhone: the debug-mode Export Logs button on
the Events list) answers the same questions without any benchmark flag:

- `startup milestone` lines: `contacts_list_first_populated_frame` minus
  `app_delegate_init` is the app-attributable time to the first rows, but only
  when its `openedBeforeContactsLoaded=true`. Both the iPhone and the Mac open
  on Favorites unless state restoration picks another section. When People is
  not the launch screen, the list milestones fire at the first list update
  after People is on screen, which can be much later or never in that process,
  and say `false`. `contacts_reload_finished` is the tab-independent one.
- `full contact fetch started` then `joined callers=2`: the prefetch worked.
  Two `started` lines in one launch would mean the reload missed it.
- `contacts reload phases`: `earlyWalk` says what happened to the walk
  started with the fetch.
  - `used`: its result was used (local storage, or no refresh landed during
    the fetch).
  - `rewalked`: a local sidecar write (or a failed walk) during the fetch
    forced a second walk; a failed walk also logs `early contacts projection
    walk failed`.
  - `stopped`: a newer refresh made the reload's projection moot while the
    walk was still running, so it was cut short; whatever it had read
    (possibly every file) was wasted.
  - `superseded`: the same, but the walk had already finished, so its whole
    read was wasted: that launch read the corpus once more than before this
    change (off the main thread).
  - `dropped`: the walk was used, but a refresh that landed after the fetch
    dropped its projection. The old code walked after the fetch and dropped
    that walk too, so this costs nothing extra.
  After `stopped`, `superseded`, or `dropped` the newer refresh provides the
  projection.
  On iCloud, `stopped` or `superseded` is expected when the file watcher's
  launch-time pass lands during the fetch, and `dropped` when it lands after. If `stopped` plus `superseded` turn out to be the usual
  result on a device, the overlap costs that device up to one background walk
  per launch and saves it nothing, which would argue for not starting the
  walk early there.
  `projectionWalkMs` (logged when the reload walked or used its early walk)
  is the time after the fetch until the projection was ready, so with `used`
  it is only the wait for an early walk still running when the fetch ended.
- `batched thumbnail read missed a record; reading it alone`: a batch didn't
  return an identifier it was asked for. Rare is fine (a contact deleted
  mid-scroll); frequent would mean unified identifiers don't round-trip on
  that store, and each miss costs a single read.

The `--startup-bench` and seeding paths exist only in Simulator builds.
