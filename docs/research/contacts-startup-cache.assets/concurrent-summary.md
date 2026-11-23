# Concurrent cache proof, slowed host: baseline vs fix vs fix + cache (2026-11-23)

Everything here ran on a **slowed host** (see Host below); read the percent
changes as directional, and use the flags.

## What was compared

| mode | build | launch flags |
|---|---|---|
| A, baseline | `ead02c2` (the 3-tab baseline: `b21867b` + hooks `7e1fd73`) | `--startup-bench --bench-tab <tab>` |
| F, fix only | `8b28e51` (the cache proof runs beside the fetch) | the same, plus `--bench-no-list-cache` (no proof, no cached paint, no snapshot write) |
| C, fix + cache | `8b28e51` | the same as A |

- **Builds:** both are Release with `CLANG_COVERAGE_MAPPING=NO`, and each build log has 0 `profile-generate` hits.
- **Comparisons:**
  - C vs F is the same build with the cache on and off, so it is the cleanest measure of the cache.
  - F vs A is the fetch fix alone.
  - C vs A is both together.

## Setup

- **Simulator:** a new dedicated simulator, `GuessWho-StartupBench-Cache2` (iPhone 17, iOS 27.2, UDID `3D9ECF28-4777-436F-BD15-1E584D100B04`).
  - It was seeded in-simulator by `--bench-seed-contacts 3000`: 3,006 contacts, 1,937 with a photo, 43 favorites, and 0 seed failures.
  - The seed's GuessWho ID pass took 39 minutes, at about 300 ms per Contacts read.
- **Store state:** the first history run (`--bench-history-experiments`) left the store slow (storeMs 1,509 and 2,268; photo reads about 390 ms). The second run switched it to the fast state partway through, the same as last round: 50 writes went from 14,608 ms to 676 ms, and the batched re-read from 418 ms to 22 ms. Photo reads then took 13 ms (thumbnail) and 3 ms (full size). Every edit was restored.
- **Probes:** two warm probes after the switch showed storeMs 313 and 503 and mapMs 32.6 and 31.1, against about 180 and about 12 normally. The host was loaded, and the manager said to run anyway, the same decision as last round.

## Protocol (interleaved)

- **Measured window:** 15:43 to 16:12 CST.
- **Warm, per tab** (Favorites, People, Organizations):
  - Blocks ran in the order A1, F1, C1, A2, F2, C2. Each block was one discarded launch followed by 3 measured launches.
  - Two extra C launches ran before C1 of each tab, so the seeds existed.
  - A is a separate install. F and C share the B install.
- **Cold, per tab:** 9 launches in the order A, F, C, three times, with a reboot (shutdown, boot) before each.
- **Pairs:**
  - Warm: each F and each C block median against the A block median with the same number, and C against F. That gives 2 pairs per comparison.
  - Cold: launches in the same cycle, 3 pairs per comparison.
- **Flags:** a pair is flagged when its mapMs ratio is above 1.5x or below 1/1.5 (the CPU load changed), or its storeMs ratio is above 2x or below 1/2 (a Contacts store stall).
- **Percent:** (X − Y) / Y × 100, per pair, then the median across pairs. Negative is faster. Raw ms are only in the per-tab detail tables.
- **Full data:** the first frame showing rows from the full fetch. For A and F this is the first populated frame; for C it is the first loaded frame.
- **Completeness:** all 18 warm blocks have 3 complete launches, and all 27 cold launches completed.
  - Every C launch (27 of 27) used the cache (`outcome=used`) and painted the cached rows first (`cached=true`).
  - Every C launch showed 6 of 6 photos.
  - A made 2 full fetches on every cold launch (9 of 9). F and C made 1. Every warm launch made 1.

## Host (`top -l 0 -n 0 -s 15` for the whole session)

Each block and each launch also has its own load / idle / free figures in the tables below.

| phase | 1-min load | CPU idle | app mapMs |
|---|---|---|---|
| warm Favorites | 8-20 | 41-73% | 22-25 in A1, F1, C1 and A2; 12 in F2 and C2. This is why the Favorites F vs A warm pair is flagged. |
| warm People and Organizations | 5-10 | 57-76% | 12-13.5, which is normal |
| cold | 5-133, mostly 50-110 | 3-58% | mostly 12-14; outliers of 102.5 (Favorites C1), 57.1 (Organizations A1), 32.0 (Organizations F1) and 21.8 (People C3) |

- **Memory:** unused memory ranged from about 160 MB to 15 GB, with an 11 GB compressor.
- **Busiest processes at setup:** three `bun` jobs, `bztransmit` (Backblaze), `duetexpertd` and several `codex` processes.
- **Load average is a poor predictor here.** Cold ran at a load around 100 with mostly normal mapMs. mapMs is the better proxy.

## Notes on the results

1. **First rows are gated by the window, not the fetch.**
   - On warm launches, the fetch finishes at about the time the list first gets a window.
   - Example, People warm C (pid 34333), in ms since process start:
     - cached snapshot applied: 1,445, before the list had a window;
     - fetch finished: 1,491;
     - first snapshot in a window: 1,500;
     - cached frame: 1,556.
   - The cached rows therefore can't show much earlier. On People and Organizations warm, C vs F first rows is about 0%.
   - On cold launches the launch prefetch finishes before the reload even starts. Example, People cold C1: the fetch finished at about 1,890 ms and `contacts_reload_started` was at 2,007 ms. The cached paint again has nothing to beat.
2. **C shows full data later than F because the cached rows stay up after the fetched rows exist.**
   - `ContactsRepository.listSource` returns the cached rows for as long as `isShowingProvisionalContacts` is true (`!hasCompletedInitialLoad`). `hasCompletedInitialLoad` is set only after the sidecar projection walk and the publish.
   - Without the cache (F), the list reads the fetched `contacts` as soon as `setContacts` has run:
     - People cold F1 applied the fetched rows (`cached=false`) at 2,124 ms;
     - its reload finished at 2,403 ms, after a 290 ms walk.
   - With the cache (C), People cold C1 behaved differently:
     - it painted the cached rows at 2,090 ms, even though the prefetch had finished at about 1,890 ms;
     - it kept them up until the reload finished at 2,268 ms, after a 182 ms walk;
     - its first loaded frame was at 2,274 ms.
   - Warm launches have the same shape:
     - C draws twice: the cached snapshot, then the fetched one (about 41 ms build plus a 15 ms animated apply), and only after the publish.
     - F draws the fetched rows once.
   - Result: C vs F full data is +1.5% to +22.4% warm, and +15% to +17% cold.
   - Organizations cold is −16.6% over all pairs, but its F1 is mapMs-flagged (32.0 vs 12.6). Over unflagged pairs it is +16.3%.
3. **Photos ready is where the cache helps.**
   - On C, the seed thumbnails are on screen with the cached frame (`durationMs=0`, `fromCache=true`).
   - C vs F photos ready: −10% to −36% warm; −3% to −23% cold.
4. **The fetch fix (F vs A) removes the cold double fetch.**
   - Cold: −16% to −21% for first rows and full data.
   - Warm: about 0% on People and Organizations. A made only one fetch warm, so there was nothing to fix.
   - Favorites warm F vs A shows −25.8%, but one of its two pairs is flagged: the A2 block ran at mapMs 25 and F2 at 12.
5. **The Favorites file-coordination timeout** ("Favorites file coordination timed out after 1.0s") hit 2 of the 9 Favorites cold launches, F1 and C1, and 0 of the 18 warm Favorites blocks. That F1 → C1 pair is also the mapMs-flagged one (17.9 vs 102.5).
6. **Cold has n=3 per mode.** Single-launch noise is large; see the per-launch load table for each tab. The table of unflagged pairs only drops the flagged pairs.

Raw logs were in `bench-logs/concurrent/` (local only, not committed, and deleted after this write-up). Run `python3 -I -B concurrent_pairs.py <parse_startup_logs.py> <log-dir> <out-dir>` to regenerate this file's tables and the per-mode `concurrent-<tab>-<warm|cold>-<A|F|C>.md` tables.

## Paired differences (the main result)

Median of the per-pair percent change, (X - Y) / Y x 100, in time after app init: negative is faster. C vs F (same build, cache on vs off) is the cache's own effect; F vs A is the fetch fix alone; C vs A is both. Warm pairs compare block medians (2 pairs per comparison); cold pairs compare launches in the same cycle (3 pairs). A pair is flagged when its mapMs ratio is above 1.5x or below 1/1.5 (CPU load moved) or its storeMs ratio above 2x or below 1/2 (a Contacts store stall). Raw ms are in the per-tab tables below.

### Median paired % change, all pairs

| tab | comparison | mode | pairs | first rows | photos ready | full data | flagged |
|---|---|---|---|---|---|---|---|
| Favorites | C vs F | warm | 2 | -23.6% | -35.9% | +1.5% | 0 |
| Favorites | C vs F | cold | 3 | +11.5% | -2.8% | +17.3% | 1 |
| Favorites | F vs A | warm | 2 | -25.8% | -25.0% | -25.8% | 1 |
| Favorites | F vs A | cold | 3 | -20.8% | -5.8% | -20.8% | 0 |
| Favorites | C vs A | warm | 2 | -43.7% | -52.1% | -24.8% | 1 |
| Favorites | C vs A | cold | 3 | -11.7% | -17.3% | -9.1% | 1 |
| People | C vs F | warm | 2 | -0.2% | -18.2% | +22.4% | 0 |
| People | C vs F | cold | 3 | +6.1% | -5.6% | +14.8% | 1 |
| People | F vs A | warm | 2 | -0.4% | -1.3% | -0.4% | 0 |
| People | F vs A | cold | 3 | -16.0% | -27.2% | -16.0% | 0 |
| People | C vs A | warm | 2 | -0.7% | -19.3% | +21.9% | 0 |
| People | C vs A | cold | 3 | -17.7% | -30.3% | -11.8% | 1 |
| Organizations | C vs F | warm | 2 | -2.1% | -10.5% | +7.0% | 0 |
| Organizations | C vs F | cold | 3 | -18.8% | -22.6% | -16.6% | 1 |
| Organizations | F vs A | warm | 2 | +0.6% | +0.7% | +0.6% | 0 |
| Organizations | F vs A | cold | 3 | -17.1% | -15.0% | -17.1% | 1 |
| Organizations | C vs A | warm | 2 | -1.5% | -9.9% | +7.7% | 0 |
| Organizations | C vs A | cold | 3 | -19.7% | -22.0% | -17.6% | 1 |

### Median paired % change, unflagged pairs only

| tab | comparison | mode | pairs | first rows | photos ready | full data | flagged |
|---|---|---|---|---|---|---|---|
| Favorites | C vs F | warm | 2 | -23.6% | -35.9% | +1.5% | 0 |
| Favorites | C vs F | cold | 2 | +10.6% | -7.6% | +16.1% | 1 |
| Favorites | F vs A | warm | 1 | -1.7% | -1.8% | -1.7% | 1 |
| Favorites | F vs A | cold | 3 | -20.8% | -5.8% | -20.8% | 0 |
| Favorites | C vs A | warm | 1 | -26.6% | -37.8% | -0.8% | 1 |
| Favorites | C vs A | cold | 2 | -16.4% | -22.9% | -12.4% | 1 |
| People | C vs F | warm | 2 | -0.2% | -18.2% | +22.4% | 0 |
| People | C vs F | cold | 2 | +2.1% | -12.3% | +9.9% | 1 |
| People | F vs A | warm | 2 | -0.4% | -1.3% | -0.4% | 0 |
| People | F vs A | cold | 3 | -16.0% | -27.2% | -16.0% | 0 |
| People | C vs A | warm | 2 | -0.7% | -19.3% | +21.9% | 0 |
| People | C vs A | cold | 2 | -20.9% | -30.8% | -14.9% | 1 |
| Organizations | C vs F | warm | 2 | -2.1% | -10.5% | +7.0% | 0 |
| Organizations | C vs F | cold | 2 | +13.9% | +7.5% | +16.3% | 1 |
| Organizations | F vs A | warm | 2 | +0.6% | +0.7% | +0.6% | 0 |
| Organizations | F vs A | cold | 2 | -9.1% | -7.1% | -9.1% | 1 |
| Organizations | C vs A | warm | 2 | -1.5% | -9.9% | +7.7% | 0 |
| Organizations | C vs A | cold | 2 | +0.9% | -2.5% | +3.1% | 1 |

## How long C's cached rows showed before full data (detail, ms)

Per C launch whose first populated frame was the cached rows: first loaded frame minus first populated frame, ms.

| tab | mode | cached rows shown |
|---|---|---|
| Favorites | warm | 72 [55-142] n=6 (6 of 6 launches painted cached rows); per launch: 85, 109, 142, 59, 55, 58 |
| Favorites | cold | 23 [21-47] n=3 (3 of 3 launches painted cached rows); per launch: 23, 47, 21 |
| People | warm | 66 [62-69] n=6 (6 of 6 launches painted cached rows); per launch: 66, 69, 62, 62, 67, 66 |
| People | cold | 59 [51-188] n=3 (3 of 3 launches painted cached rows); per launch: 59, 51, 188 |
| Organizations | warm | 24 [23-26] n=6 (6 of 6 launches painted cached rows); per launch: 24, 23, 26, 25, 23, 23 |
| Organizations | cold | 17 [15-18] n=3 (3 of 3 launches painted cached rows); per launch: 15, 18, 17 |

## Favorites

### Warm, per mode (6 launches per mode: 2 blocks of 3); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 451 [234-1,159] n=6 | 310 [240-516] n=6 | 222 [187-316] n=6 |
| photos ready: app init -> visible thumbnails ready | 534 [283-1,321] n=6 | 373 [292-646] n=6 | 224 [188-319] n=6 |
| full data: app init -> first fetched rows | 451 [234-1,159] n=6 | 310 [240-516] n=6 | 294 [242-458] n=6 |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 | 1 [1-1] n=6 |
| app_delegate_init (ms since process start) | 2,276 [1,234-5,009] n=6 | 1,534 [1,193-2,147] n=6 | 1,494 [1,183-2,488] n=6 |
| storeMs (first enumeration) | 340 [174-886] n=6 | 227 [174-381] n=6 | 220 [183-348] n=6 |
| mapMs (first enumeration) | 24.0 [12.2-57.3] n=6 | 16.9 [12.2-36.0] n=6 | 15.2 [11.8-25.6] n=6 |
| first populated frame cached=true | — | 0 of 6 | 6 of 6 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=6 / — | 6 [6-6] n=6 / — | 6 [6-6] n=6 / 6 [6-6] n=6 |
| C cache launch outcome | | | used: 6 |

C cache launch line: readMs 4.2 [3.5-5.7] n=6; accountsMs 3.8 [2.8-5.3] n=6; historyMs 62.1 [51.3-89.0] n=6; refetchMs 0.0 [0.0-0.0] n=6; replayMs 2.5 [2.0-3.9] n=6; totalMs 72.5 [60.1-104.0] n=6

#### Warm, C vs F (block medians)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 416 | 311 | -106 | -25.4% | 494 | 313 | -181 | -36.7% | 416 | 420 | 4 | +0.9% | 24.6 / 22.0 | 305 / 320 |  |
| F2 -> C2 | 240 | 188 | -52 | -21.9% | 292 | 189 | -103 | -35.2% | 240 | 245 | 5 | +2.2% | 12.4 / 12.2 | 176 / 184 |  |

#### Warm, F vs A (block medians)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 423 | 416 | -7 | -1.7% | 503 | 494 | -9 | -1.8% | 423 | 416 | -7 | -1.7% | 22.7 / 24.6 | 317 / 305 |  |
| A2 -> F2 | 479 | 240 | -239 | -49.9% | 565 | 292 | -273 | -48.3% | 479 | 240 | -239 | -49.9% | 25.3 / 12.4 | 364 / 176 | FLAG mapMs 0.49x, storeMs 0.49x |

#### Warm, C vs A (block medians)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 423 | 311 | -113 | -26.6% | 503 | 313 | -190 | -37.8% | 423 | 420 | -3 | -0.8% | 22.7 / 22.0 | 317 / 320 |  |
| A2 -> C2 | 479 | 188 | -291 | -60.8% | 565 | 189 | -376 | -66.5% | 479 | 245 | -234 | -48.8% | 25.3 / 12.2 | 364 / 184 | FLAG mapMs 0.48x |

### Cold, per mode (3 launches per mode, a reboot before each); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 854 [802-860] n=3 | 635 [618-1,519] n=3 | 708 [678-2,074] n=3 |
| photos ready: app init -> visible thumbnails ready | 927 [859-951] n=3 | 810 [700-1,711] n=3 | 710 [680-2,076] n=3 |
| full data: app init -> first fetched rows | 854 [802-860] n=3 | 635 [618-1,519] n=3 | 729 [725-2,096] n=3 |
| full fetches per launch | 2 [2-2] n=3 | 1 [1-1] n=3 | 1 [1-1] n=3 |
| app_delegate_init (ms since process start) | 1,524 [1,440-1,588] n=3 | 1,600 [1,529-1,744] n=3 | 1,571 [1,472-1,618] n=3 |
| storeMs (first enumeration) | 220 [182-230] n=3 | 211 [196-270] n=3 | 259 [218-530] n=3 |
| mapMs (first enumeration) | 14.4 [11.9-14.7] n=3 | 13.3 [12.1-17.9] n=3 | 14.0 [12.6-102.5] n=3 |
| first populated frame cached=true | — | 0 of 3 | 3 of 3 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=3 / — | 5 [5-6] n=3 / — | 6 [6-6] n=3 / 6 [6-6] n=3 |
| C cache launch outcome | | | used: 3 |

C cache launch line: readMs 4.8 [3.9-54.4] n=3; accountsMs 59.4 [4.6-125.6] n=3; historyMs 16.9 [15.2-21.1] n=3; refetchMs 0.0 [0.0-0.0] n=3; replayMs 3.1 [2.6-3.2] n=3; totalMs 81.7 [29.0-204.8] n=3

#### Cold, C vs F (launches)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 1,519 | 2,074 | 555 | +36.5% | 1,711 | 2,076 | 365 | +21.3% | 1,519 | 2,096 | 578 | +38.0% | 17.9 / 102.5 | 270 / 530 | FLAG mapMs 5.73x |
| F2 -> C2 | 618 | 678 | 60 | +9.7% | 700 | 680 | -20 | -2.8% | 618 | 725 | 107 | +17.3% | 12.1 / 14.0 | 196 / 259 |  |
| F3 -> C3 | 635 | 708 | 73 | +11.5% | 810 | 710 | -100 | -12.3% | 635 | 729 | 94 | +14.9% | 13.3 / 12.6 | 211 / 218 |  |

#### Cold, F vs A (launches)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 854 | 1,519 | 664 | +77.8% | 927 | 1,711 | 784 | +84.5% | 854 | 1,519 | 664 | +77.8% | 14.7 / 17.9 | 230 / 270 |  |
| A2 -> F2 | 860 | 618 | -242 | -28.1% | 951 | 700 | -251 | -26.4% | 860 | 618 | -242 | -28.1% | 14.4 / 12.1 | 220 / 196 |  |
| A3 -> F3 | 802 | 635 | -167 | -20.8% | 859 | 810 | -49 | -5.8% | 802 | 635 | -167 | -20.8% | 11.9 / 13.3 | 182 / 211 |  |

#### Cold, C vs A (launches)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 854 | 2,074 | 1,219 | +142.7% | 927 | 2,076 | 1,148 | +123.8% | 854 | 2,096 | 1,242 | +145.4% | 14.7 / 102.5 | 230 / 530 | FLAG mapMs 6.97x, storeMs 2.31x |
| A2 -> C2 | 860 | 678 | -182 | -21.1% | 951 | 680 | -271 | -28.5% | 860 | 725 | -135 | -15.7% | 14.4 / 14.0 | 220 / 259 |  |
| A3 -> C3 | 802 | 708 | -94 | -11.7% | 859 | 710 | -149 | -17.3% | 802 | 729 | -73 | -9.1% | 11.9 / 12.6 | 182 / 218 |  |

### Warm, load proxy per block

Host: median of the `top` samples during the block: 1-min load average / CPU idle / unused MB.

| block | first launch | n | app_delegate_init | mapMs | storeMs | full fetches | first rows | photos ready | full data | host |
|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 15:43:49 | 3 | 2,164 | 22.7 | 317 | 1 | 423 | 503 | 423 | 11 / 60% / 162 |
| F1 | 15:44:53 | 3 | 1,983 | 24.6 | 305 | 1 | 416 | 494 | 416 | 20 / 53% / 1,090 |
| C1 | 15:46:07 | 3 | 1,917 | 22.0 | 320 | 1 | 311 | 313 | 420 | 10 / 70% / 3,078 |
| A2 | 15:47:06 | 3 | 2,387 | 25.3 | 364 | 1 | 479 | 565 | 479 | 12 / 41% / 738 |
| F2 | 15:47:58 | 3 | 1,208 | 12.4 | 176 | 1 | 240 | 292 | 240 | 10 / 71% / 570 |
| C2 | 15:48:46 | 3 | 1,211 | 12.2 | 184 | 1 | 188 | 189 | 245 | 8 / 73% / 455 |

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | first rows | cached | photos ready | full data | cache outcome | host |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 15:59:06 | 1,588 | 14.7 | 230 | 2 | 854 |  | 927 | 854 |  | 5 / 57% / 8,382 |
| F1 | 15:59:44 | 1,744 | 17.9 | 270 | 1 | 1,519 | false | 1,711 | 1,519 |  | 38 / 17% / 3,885 |
| C1 | 16:00:13 | 1,618 | 102.5 | 530 | 1 | 2,074 | true | 2,076 | 2,096 | used | 43 / 40% / 14,336 |
| A2 | 16:00:53 | 1,440 | 14.4 | 220 | 2 | 860 |  | 951 | 860 |  | 47 / 17% / 10,240 |
| F2 | 16:01:22 | 1,600 | 12.1 | 196 | 1 | 618 | false | 700 | 618 |  | 65 / 23% / 10,240 |
| C2 | 16:01:48 | 1,571 | 14.0 | 259 | 1 | 678 | true | 680 | 725 | used | 73 / 3% / 1,797 |
| A3 | 16:02:18 | 1,524 | 11.9 | 182 | 2 | 802 |  | 859 | 802 |  | 133 / 8% / 12,288 |
| F3 | 16:02:46 | 1,529 | 13.3 | 211 | 1 | 635 | false | 810 | 635 |  | 117 / 12% / 13,312 |
| C3 | 16:03:13 | 1,472 | 12.6 | 218 | 1 | 708 | true | 710 | 729 | used | 113 / 21% / 10,240 |

## People

### Warm, per mode (6 launches per mode: 2 blocks of 3); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 290 [284-302] n=6 | 292 [280-306] n=6 | 288 [282-357] n=6 |
| photos ready: app init -> visible thumbnails ready | 357 [349-374] n=6 | 359 [350-376] n=6 | 290 [284-359] n=6 |
| full data: app init -> first fetched rows | 290 [284-302] n=6 | 292 [280-306] n=6 | 354 [344-423] n=6 |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 | 1 [1-1] n=6 |
| app_delegate_init (ms since process start) | 1,255 [1,192-1,335] n=6 | 1,284 [1,176-1,430] n=6 | 1,284 [1,239-1,348] n=6 |
| storeMs (first enumeration) | 186 [183-193] n=6 | 185 [180-192] n=6 | 185 [182-211] n=6 |
| mapMs (first enumeration) | 13.2 [12.1-14.3] n=6 | 12.6 [12.2-15.7] n=6 | 12.6 [12.2-13.6] n=6 |
| first populated frame cached=true | — | 0 of 6 | 6 of 6 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=6 / — | 6 [6-6] n=6 / — | 6 [6-6] n=6 / 6 [6-6] n=6 |
| C cache launch outcome | | | used: 6 |

C cache launch line: readMs 3.9 [3.6-4.2] n=6; accountsMs 3.3 [2.9-44.3] n=6; historyMs 32.8 [13.7-53.0] n=6; refetchMs 0.0 [0.0-0.0] n=6; replayMs 2.3 [2.1-2.6] n=6; totalMs 62.2 [22.8-64.9] n=6

#### Warm, C vs F (block medians)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 293 | 283 | -11 | -3.6% | 359 | 284 | -75 | -20.8% | 293 | 351 | 58 | +19.6% | 12.7 / 12.9 | 186 / 185 |  |
| F2 -> C2 | 285 | 294 | 9 | +3.2% | 350 | 296 | -54 | -15.5% | 285 | 357 | 72 | +25.2% | 12.5 / 12.6 | 182 / 184 |  |

#### Warm, F vs A (block medians)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 286 | 293 | 8 | +2.7% | 355 | 359 | 5 | +1.3% | 286 | 293 | 8 | +2.7% | 13.4 / 12.7 | 184 / 186 |  |
| A2 -> F2 | 295 | 285 | -10 | -3.4% | 365 | 350 | -15 | -4.0% | 295 | 285 | -10 | -3.4% | 13.0 / 12.5 | 189 / 182 |  |

#### Warm, C vs A (block medians)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 286 | 283 | -3 | -1.0% | 355 | 284 | -70 | -19.8% | 286 | 351 | 65 | +22.8% | 13.4 / 12.9 | 184 / 185 |  |
| A2 -> C2 | 295 | 294 | -1 | -0.4% | 365 | 296 | -69 | -18.9% | 295 | 357 | 62 | +21.0% | 13.0 / 12.6 | 189 / 184 |  |

### Cold, per mode (3 launches per mode, a reboot before each); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 859 [841-961] n=3 | 721 [687-745] n=3 | 729 [707-1,494] n=3 |
| photos ready: app init -> visible thumbnails ready | 1,065 [1,017-1,220] n=3 | 875 [775-883] n=3 | 731 [709-1,497] n=3 |
| full data: app init -> first fetched rows | 859 [841-961] n=3 | 721 [687-745] n=3 | 788 [758-1,682] n=3 |
| full fetches per launch | 2 [2-2] n=3 | 1 [1-1] n=3 | 1 [1-1] n=3 |
| app_delegate_init (ms since process start) | 1,480 [1,469-1,519] n=3 | 1,451 [1,438-1,519] n=3 | 1,486 [1,477-1,682] n=3 |
| storeMs (first enumeration) | 197 [183-210] n=3 | 191 [173-195] n=3 | 185 [181-293] n=3 |
| mapMs (first enumeration) | 13.4 [12.2-13.6] n=3 | 13.4 [11.6-13.4] n=3 | 12.1 [12.1-21.8] n=3 |
| first populated frame cached=true | — | 0 of 3 | 3 of 3 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=3 / — | 6 [5-6] n=3 / — | 6 [6-6] n=3 / 6 [6-6] n=3 |
| C cache launch outcome | | | used: 3 |

C cache launch line: readMs 4.7 [4.1-4.7] n=3; accountsMs 51.8 [4.8-64.8] n=3; historyMs 16.1 [16.0-57.7] n=3; refetchMs 0.0 [0.0-0.0] n=3; replayMs 2.9 [2.1-3.3] n=3; totalMs 75.3 [68.6-88.9] n=3

#### Cold, C vs F (launches)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 687 | 729 | 42 | +6.1% | 775 | 731 | -43 | -5.6% | 687 | 788 | 102 | +14.8% | 13.4 / 12.1 | 191 / 181 |  |
| F2 -> C2 | 721 | 707 | -14 | -2.0% | 875 | 709 | -166 | -19.0% | 721 | 758 | 36 | +5.0% | 13.4 / 12.1 | 195 / 185 |  |
| F3 -> C3 | 745 | 1,494 | 750 | +100.7% | 883 | 1,497 | 614 | +69.5% | 745 | 1,682 | 938 | +125.9% | 11.6 / 21.8 | 173 / 293 | FLAG mapMs 1.88x |

#### Cold, F vs A (launches)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 961 | 687 | -274 | -28.5% | 1,065 | 775 | -290 | -27.2% | 961 | 687 | -274 | -28.5% | 13.6 / 13.4 | 210 / 191 |  |
| A2 -> F2 | 859 | 721 | -138 | -16.0% | 1,017 | 875 | -142 | -14.0% | 859 | 721 | -138 | -16.0% | 13.4 / 13.4 | 197 / 195 |  |
| A3 -> F3 | 841 | 745 | -96 | -11.5% | 1,220 | 883 | -336 | -27.6% | 841 | 745 | -96 | -11.5% | 12.2 / 11.6 | 183 / 173 |  |

#### Cold, C vs A (launches)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 961 | 729 | -232 | -24.2% | 1,065 | 731 | -333 | -31.3% | 961 | 788 | -173 | -18.0% | 13.6 / 12.1 | 210 / 181 |  |
| A2 -> C2 | 859 | 707 | -152 | -17.7% | 1,017 | 709 | -308 | -30.3% | 859 | 758 | -101 | -11.8% | 13.4 / 12.1 | 197 / 185 |  |
| A3 -> C3 | 841 | 1,494 | 653 | +77.6% | 1,220 | 1,497 | 277 | +22.7% | 841 | 1,682 | 841 | +100.0% | 12.2 / 21.8 | 183 / 293 | FLAG mapMs 1.79x |

### Warm, load proxy per block

Host: median of the `top` samples during the block: 1-min load average / CPU idle / unused MB.

| block | first launch | n | app_delegate_init | mapMs | storeMs | full fetches | first rows | photos ready | full data | host |
|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 15:49:35 | 3 | 1,222 | 13.4 | 184 | 1 | 286 | 355 | 286 | 6 / 72% / 393 |
| F1 | 15:50:36 | 3 | 1,286 | 12.7 | 186 | 1 | 293 | 359 | 293 | 6 / 68% / 1,347 |
| C1 | 15:51:25 | 3 | 1,252 | 12.9 | 185 | 1 | 283 | 284 | 351 | 6 / 70% / 1,395 |
| A2 | 15:52:13 | 3 | 1,313 | 13.0 | 189 | 1 | 295 | 365 | 295 | 10 / 59% / 535 |
| F2 | 15:52:57 | 3 | 1,281 | 12.5 | 182 | 1 | 285 | 350 | 285 | 10 / 59% / 1,555 |
| C2 | 15:53:35 | 3 | 1,331 | 12.6 | 184 | 1 | 294 | 296 | 357 | 8 / 63% / 1,586 |

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | first rows | cached | photos ready | full data | cache outcome | host |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 16:03:41 | 1,519 | 13.6 | 210 | 2 | 961 |  | 1,065 | 961 |  | 102 / 14% / 8,903 |
| F1 | 16:04:12 | 1,519 | 13.4 | 191 | 1 | 687 | false | 775 | 687 |  | 107 / 17% / 9,061 |
| C1 | 16:04:37 | 1,486 | 12.1 | 181 | 1 | 729 | true | 731 | 788 | used | 103 / 8% / 12,288 |
| A2 | 16:05:06 | 1,469 | 13.4 | 197 | 2 | 859 |  | 1,017 | 859 |  | 89 / 15% / 13,312 |
| F2 | 16:05:34 | 1,438 | 13.4 | 195 | 1 | 721 | false | 875 | 721 |  | 87 / 12% / 13,312 |
| C2 | 16:06:02 | 1,477 | 12.1 | 185 | 1 | 707 | true | 709 | 758 | used | 88 / 18% / 11,264 |
| A3 | 16:06:32 | 1,480 | 12.2 | 183 | 2 | 841 |  | 1,220 | 841 |  | 100 / 14% / 7,880 |
| F3 | 16:07:05 | 1,451 | 11.6 | 173 | 1 | 745 | false | 883 | 745 |  | 88 / 22% / 15,360 |
| C3 | 16:07:31 | 1,682 | 21.8 | 293 | 1 | 1,494 | true | 1,497 | 1,682 | used | 98 / 20% / 11,264 |

## Organizations

### Warm, per mode (6 launches per mode: 2 blocks of 3); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 247 [246-256] n=6 | 252 [246-258] n=6 | 246 [242-261] n=6 |
| photos ready: app init -> visible thumbnails ready | 273 [271-281] n=6 | 278 [271-283] n=6 | 248 [243-263] n=6 |
| full data: app init -> first fetched rows | 247 [246-256] n=6 | 252 [246-258] n=6 | 269 [267-285] n=6 |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 | 1 [1-1] n=6 |
| app_delegate_init (ms since process start) | 1,223 [1,160-1,254] n=6 | 1,226 [1,208-1,245] n=6 | 1,214 [1,194-1,310] n=6 |
| storeMs (first enumeration) | 181 [178-184] n=6 | 179 [177-185] n=6 | 184 [176-204] n=6 |
| mapMs (first enumeration) | 12.2 [12.1-12.6] n=6 | 12.2 [12.1-13.6] n=6 | 12.1 [11.6-13.3] n=6 |
| first populated frame cached=true | — | 0 of 6 | 6 of 6 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=6 / — | 6 [6-6] n=6 / — | 6 [6-6] n=6 / 6 [6-6] n=6 |
| C cache launch outcome | | | used: 6 |

C cache launch line: readMs 3.5 [3.2-3.9] n=6; accountsMs 3.2 [2.9-39.6] n=6; historyMs 50.6 [13.3-52.4] n=6; refetchMs 0.0 [0.0-0.0] n=6; replayMs 2.3 [2.1-2.4] n=6; totalMs 59.8 [23.2-60.7] n=6

#### Warm, C vs F (block medians)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 252 | 249 | -3 | -1.0% | 278 | 251 | -27 | -9.6% | 252 | 272 | 20 | +8.1% | 12.1 / 11.8 | 183 / 186 |  |
| F2 -> C2 | 253 | 245 | -8 | -3.2% | 278 | 246 | -32 | -11.4% | 253 | 268 | 15 | +5.9% | 13.5 / 12.1 | 179 / 181 |  |

#### Warm, F vs A (block medians)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 246 | 252 | 6 | +2.2% | 271 | 278 | 6 | +2.3% | 246 | 252 | 6 | +2.2% | 12.2 / 12.1 | 178 / 183 |  |
| A2 -> F2 | 255 | 253 | -2 | -0.9% | 281 | 278 | -2 | -0.9% | 255 | 253 | -2 | -0.9% | 12.3 / 13.5 | 184 / 179 |  |

#### Warm, C vs A (block medians)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 246 | 249 | 3 | +1.2% | 271 | 251 | -20 | -7.5% | 246 | 272 | 26 | +10.6% | 12.2 / 11.8 | 178 / 186 |  |
| A2 -> C2 | 255 | 245 | -11 | -4.2% | 281 | 246 | -34 | -12.2% | 255 | 268 | 12 | +4.9% | 12.3 / 12.1 | 184 / 181 |  |

### Cold, per mode (3 launches per mode, a reboot before each); median [min-max] n, ms

| metric | A (baseline) | F (fix only) | C (fix + cache) |
|---|---|---|---|
| first rows: app init -> first populated frame | 836 [785-1,967] n=3 | 826 [651-1,479] n=3 | 756 [671-954] n=3 |
| photos ready: app init -> visible thumbnails ready | 862 [817-1,998] n=3 | 869 [694-1,539] n=3 | 759 [673-956] n=3 |
| full data: app init -> first fetched rows | 836 [785-1,967] n=3 | 826 [651-1,479] n=3 | 772 [689-971] n=3 |
| full fetches per launch | 2 [2-2] n=3 | 1 [1-1] n=3 | 1 [1-1] n=3 |
| app_delegate_init (ms since process start) | 1,512 [1,461-1,569] n=3 | 1,467 [1,460-1,507] n=3 | 1,543 [1,435-1,551] n=3 |
| storeMs (first enumeration) | 238 [187-648] n=3 | 276 [180-318] n=3 | 246 [210-273] n=3 |
| mapMs (first enumeration) | 13.4 [13.0-57.1] n=3 | 16.1 [12.7-32.0] n=3 | 12.6 [12.5-17.5] n=3 |
| first populated frame cached=true | — | 0 of 3 | 3 of 3 |
| photos ready: rows with photo (withPhoto) / rows flagged with photo | 6 [6-6] n=3 / — | 6 [6-6] n=3 / — | 6 [6-6] n=3 / 6 [6-6] n=3 |
| C cache launch outcome | | | used: 3 |

C cache launch line: readMs 4.5 [4.1-4.7] n=3; accountsMs 10.9 [3.9-56.9] n=3; historyMs 14.9 [13.5-21.0] n=3; refetchMs 0.0 [0.0-0.0] n=3; replayMs 2.8 [2.2-3.0] n=3; totalMs 38.2 [24.6-79.5] n=3

#### Cold, C vs F (launches)

| pair | F first rows | C first rows | C-F ms | % | F photos | C photos | C-F ms | % | F full data | C full data | C-F ms | % | mapMs F / C | storeMs F / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| F1 -> C1 | 1,479 | 756 | -722 | -48.8% | 1,539 | 759 | -780 | -50.7% | 1,479 | 772 | -707 | -47.8% | 32.0 / 12.6 | 318 / 246 | FLAG mapMs 0.39x |
| F2 -> C2 | 826 | 671 | -155 | -18.8% | 869 | 673 | -197 | -22.6% | 826 | 689 | -137 | -16.6% | 16.1 / 12.5 | 276 / 210 |  |
| F3 -> C3 | 651 | 954 | 303 | +46.5% | 694 | 956 | 261 | +37.6% | 651 | 971 | 320 | +49.2% | 12.7 / 17.5 | 180 / 273 |  |

#### Cold, F vs A (launches)

| pair | A first rows | F first rows | F-A ms | % | A photos | F photos | F-A ms | % | A full data | F full data | F-A ms | % | mapMs A / F | storeMs A / F | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> F1 | 1,967 | 1,479 | -489 | -24.9% | 1,998 | 1,539 | -459 | -23.0% | 1,967 | 1,479 | -489 | -24.9% | 57.1 / 32.0 | 648 / 318 | FLAG mapMs 0.56x, storeMs 0.49x |
| A2 -> F2 | 836 | 826 | -10 | -1.2% | 862 | 869 | 7 | +0.8% | 836 | 826 | -10 | -1.2% | 13.4 / 16.1 | 238 / 276 |  |
| A3 -> F3 | 785 | 651 | -134 | -17.1% | 817 | 694 | -123 | -15.0% | 785 | 651 | -134 | -17.1% | 13.0 / 12.7 | 187 / 180 |  |

#### Cold, C vs A (launches)

| pair | A first rows | C first rows | C-A ms | % | A photos | C photos | C-A ms | % | A full data | C full data | C-A ms | % | mapMs A / C | storeMs A / C | flag |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> C1 | 1,967 | 756 | -1,211 | -61.5% | 1,998 | 759 | -1,239 | -62.0% | 1,967 | 772 | -1,196 | -60.8% | 57.1 / 12.6 | 648 / 246 | FLAG mapMs 0.22x, storeMs 0.38x |
| A2 -> C2 | 836 | 671 | -165 | -19.7% | 862 | 673 | -190 | -22.0% | 836 | 689 | -147 | -17.6% | 13.4 / 12.5 | 238 / 210 |  |
| A3 -> C3 | 785 | 954 | 169 | +21.5% | 817 | 956 | 139 | +17.0% | 785 | 971 | 186 | +23.7% | 13.0 / 17.5 | 187 / 273 |  |

### Warm, load proxy per block

Host: median of the `top` samples during the block: 1-min load average / CPU idle / unused MB.

| block | first launch | n | app_delegate_init | mapMs | storeMs | full fetches | first rows | photos ready | full data | host |
|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 15:54:27 | 3 | 1,189 | 12.2 | 178 | 1 | 246 | 271 | 246 | 8 / 69% / 472 |
| F1 | 15:55:21 | 3 | 1,238 | 12.1 | 183 | 1 | 252 | 278 | 252 | 7 / 70% / 1,053 |
| C1 | 15:56:18 | 3 | 1,260 | 11.8 | 186 | 1 | 249 | 251 | 272 | 7 / 57% / 468 |
| A2 | 15:57:00 | 3 | 1,247 | 12.3 | 184 | 1 | 255 | 281 | 255 | 7 / 65% / 872 |
| F2 | 15:57:45 | 3 | 1,214 | 13.5 | 179 | 1 | 253 | 278 | 253 | 6 / 76% / 352 |
| C2 | 15:58:16 | 3 | 1,195 | 12.1 | 181 | 1 | 245 | 246 | 268 | 5 / 75% / 591 |

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | first rows | cached | photos ready | full data | cache outcome | host |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 | 16:08:00 | 1,512 | 57.1 | 648 | 2 | 1,967 |  | 1,998 | 1,967 |  | 91 / 15% / 4,619 |
| F1 | 16:08:27 | 1,467 | 32.0 | 318 | 1 | 1,479 | false | 1,539 | 1,479 |  | 92 / 11% / 14,336 |
| C1 | 16:08:53 | 1,551 | 12.6 | 246 | 1 | 756 | true | 759 | 772 | used | 75 / 27% / 14,336 |
| A2 | 16:09:27 | 1,461 | 13.4 | 238 | 2 | 836 |  | 862 | 836 |  | 59 / 58% / 12,288 |
| F2 | 16:09:57 | 1,507 | 16.1 | 276 | 1 | 826 | false | 869 | 826 |  | 53 / 56% / 14,336 |
| C2 | 16:10:22 | 1,543 | 12.5 | 210 | 1 | 671 | true | 673 | 689 | used | 48 / 41% / 11,264 |
| A3 | 16:10:50 | 1,569 | 13.0 | 187 | 2 | 785 |  | 817 | 785 |  | 54 / 22% / 5,889 |
| F3 | 16:11:18 | 1,460 | 12.7 | 180 | 1 | 651 | false | 694 | 651 |  | 55 / 21% / 9,255 |
| C3 | 16:11:43 | 1,435 | 17.5 | 273 | 1 | 954 | true | 956 | 971 | used | 52 / 44% / 10,240 |
