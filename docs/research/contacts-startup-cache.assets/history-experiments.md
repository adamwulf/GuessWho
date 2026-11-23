# Contacts change-history experiments (2026-11-23)

`--startup-bench --bench-history-experiments --bench-history-udid <udid>`
(`App/GuessWho/Support/StartupBenchmark+History.swift`), Release build of
`14b360f` with `CLANG_COVERAGE_MAPPING=NO`, on the dedicated simulator
`GuessWho-StartupBench-Cache` (iPhone 17, iOS 27.2 24B8117, UDID
`A49261BF-1876-49D8-B458-DDE6120DB54A`; 3,006 contacts, 1,937 with a photo).
Two warm launches, run 1 at 11:16:47 and run 2 at 11:18:10 CST. Each variant
ran 3 times on its own `CNContactStore`; the cells are median / min ms. The
history reads go through the `GWSyncFetchContactChangeHistory` shim.

| Variant | Run 1 ms | Run 2 ms | Events (contacts) |
|---|---|---|---|
| a. `currentHistoryToken` read (195-byte token) | 0.20 / 0.19 | 0.11 / 0.08 | — |
| b. empty delta, the adapter's request (unified, our author excluded, no groups) | 16.03 / 13.99 | 13.74 / 13.28 | 0 |
| c. empty delta, no excluded authors | 11.77 / 11.57 | 12.60 / 12.54 | 0 |
| d. empty delta, `shouldUnifyResults = false` | 10.60 / 10.26 | 12.80 / 12.58 | 0 |
| e. K=5: write 5 edits (one save each, no author) | 60.12 / 45.00 (first 239.00) | 62.47 / 58.42 (first 256.33) | 5 saved |
| e. K=5: history since the pre-edit token, unified | 20.94 / 13.12 | 15.90 / 15.55 | 5 (5) |
| e. K=5: same, not unified | 15.89 / 14.15 | 14.46 / 14.14 | 5 (5) |
| e. K=5: one batched unified re-read, the app's 27 keys | 1.53 / 1.45 | 2.80 / 1.72 | 5 read |
| e. K=50: write 50 edits | 278.97 / 268.18 | 397.86 / 373.79 | 50 saved |
| e. K=50: history since the pre-edit token, unified | 24.84 / 19.37 | 228.91 / 22.18 | 50 (50) |
| e. K=50: same, not unified | 16.02 / 15.39 | 21.25 / 18.41 | 50 (50) |
| e. K=50: one batched unified re-read, the app's 27 keys | 9.84 / 9.73 | 221.36 / 10.85 | 50 read |
| f. history since a token taken at the start of the run (spans all 165 edits), unified | 20.37 / 20.10 | 25.22 / 24.40 | 50 (50) |
| f. same, not unified | 16.21 / 15.66 | 18.90 / 18.86 | 50 (50) |
| f. one batched unified re-read of those 50 | 10.18 / 9.89 | 12.67 / 12.58 | 50 read |

Notes:

- **History is coalesced per contact.** The token taken at the start of the
  run spans 165 edits (each of 5 contacts edited 6 times, 45 more edited 3
  times) and returns 50 update events, one per contact, unified or not. A
  catch-up delta is bounded by the number of distinct contacts changed, not
  the number of edits.
- **Reading history is cheap**: about 10–16 ms for an empty delta and
  16–25 ms for 50 changed contacts. Excluding our author and turning off
  unification change it by a few ms at most. The token read is ~0.1–0.2 ms.
- **Run 2, K=50: two of three tries took ~220 ms** for both the unified history
  read and the re-read (min 22 / 11 ms). Cause unknown. After each edit,
  `contactsd` also served change-history reads from `cmfsyncagent`,
  `siriknowledged`, and `TelephonyUtilities`.
- **The first external change in a process made the app reload in full.**
  In run 1 the app's own change watcher answered the first edit with a full
  fetch (`fetchID=2`, 850 ms), likely because its history cursor had never
  been saved on this install. Every later edit, including all of run 2, went
  through the delta path. The timed reads ran after a 3 s settle, so they did
  not overlap that work.
- **The store got faster between run 1 and run 2, and stayed fast.** Run 1's
  launch fetch took `storeMs` 834 and single photo reads ~185 ms, like the
  baseline tables. Run 2's took 207 and 14 ms (thumbnail) / 3 ms (full
  size), and a plain `--startup-bench` launch afterwards took 181 / 13.5 /
  3 ms. The change happened between 11:16:58 (a full fetch still took
  `storeMs` 839) and 11:18:13. The history reads above barely moved between
  the two runs.
- The run restores every job title it changed (`restoredContacts=45`; the
  other 5 were toggled back by an even number of edits).
