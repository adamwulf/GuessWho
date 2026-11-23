# Slowed-host interleaved A/B, 2026-11-23 13:47-14:14 CST

**A** = baseline build ead02c2 (b21867b + measurement hooks 7e1fd73).
**B** = startup-cache build c042ecb (merged into the bench branch).
Both Release with `CLANG_COVERAGE_MAPPING=NO` (0 `profile-generate`).
Same dedicated simulator `GuessWho-StartupBench-Cache` (iPhone 17, iOS 27.2, UDID
`A49261BF-1876-49D8-B458-DDE6120DB54A`), 3,006 contacts, no reseed, Contacts store in its fast state.

**The host was slowed and its load swung during the runs** (recorded by the manager):

- 13:47: load avg 4.3 / 6.4 / 14.4, CPU 72-76% idle, 1.2 GB free, kernel_task 79% (throttling).
- 14:14: load avg 236 / 246 / 183, 106+ running processes, CPU 28% idle, 166 MB free.

On a normal host, a warm launch shows app_delegate_init about 1,100 ms, mapMs about 12, and storeMs about 165
(baseline-*-warm.md). Here they were about 1,700-2,600 / 17-55 / 245-530. So read only the **paired**
differences below as the cache's effect; the overall medians mix in load drift.

**Protocol.**

- **Warm, per tab:** blocks in the order A1, B1, A2, B2. Each block is an upgrade install (keeping the data
  container), 1 discarded warm launch, then 3 measured launches, with one log per block.
  Before the first Favorites B block, 2 extra warm Favorites launches let its seed photos exist.
- **Cold, per tab:** 6 launches alternating A, B. Each is: install, `simctl shutdown` + `boot`, then launch
  about 8-15 s after boot, with one log per launch.

**Pairing.**

- Warm: each B block's median against the median of the A block just before it (A1 -> B1, A2 -> B2).
- Cold: each B launch against the nearest unpaired valid A launch, before it if there is one, else after it.
  Favorites' A1 failed (below), so Favorites' cold pairs use the A launch just *after* each B.
- FLAG: a pair whose mapMs (pure in-app CPU work) differs by more than 1.5x between A and B, meaning the
  load changed within the pair.

**Notes.**

- **Favorites cold A1 failed.**
  - The favorites read timed out twice: "Favorites file coordination timed out after 1.0s",
    `GuessWhoSync.FavoritesStore`, `op="favorites read failed"`.
  - The Favorites list stayed empty (rows=0) for the whole launch, so the run hit the bench timeout.
  - Its log is kept as `favorites-cold-A-1-FAILED-favorites-read-timeout.log`, and a 4th A launch replaced it.
  - The same timeout hit 8 of the 19 cold launches (People A1, B1, B3; Organizations A2, A3, B2, B3; plus this
    one) and 0 of 36 warm launches. On a slow, cold-booted device, Favorites can come up empty for the whole
    launch.
- **Full fetches.** A's cold launches often fetch twice: the prefetch finishes before the reload starts. B
  always fetches once (prefetch reused or joined).
- **storeMs** is the launch's first enumeration. A slow second fetch (e.g. People cold A3, storeMs 3,050)
  shows only in the frame times.
- **B's first populated frame is the cached rows** (cached=true) in all 27 B launches. B's first loaded frame
  is the first frame of fetched rows.
- **Thumbnails ready:** for B, when the seeds on screen (withPhoto) equal rowsFlaggedWithPhoto, the
  thumbnails are ready at the cached frame. "verified" is when the live photos are confirmed after the fetch.
- **Time to full data** compares B's first loaded frame (its full-fetch rows) with A's first populated frame
  (A's rows always come from the full fetch), using the same pairs.
  - "Cached rows shown" is, per B launch, first loaded frame minus first populated frame: how long the
    cached rows were on screen before the full data replaced them.
  - In cold launches it depends on how slow that launch's fetch was. For example, People cold B1's fetch
    ended about 2.9 s after its cached frame.

Raw logs (not committed): `bench-logs/slowed/` in the cache-bench worktree
(`/Users/adamwulf/Developer/swift/GuessWho/.itsybitsy/agents/cache-bench/repo/bench-logs/slowed/`).
Per-build parser tables: `slowed-host-<tab>-<warm|cold>-<baseline|cache>.md`. Regenerate everything with
`python3 -I slowed_host_pairs.py ../startup-contacts-load.assets/parse_startup_logs.py <log-dir> .`

## Paired differences (the main result)

Median of the per-pair B-A difference and of the per-pair B/A ratio, in ms after app init.

| tab | mode | pairs | frame: median B-A | frame: median B/A | thumbs: median B-A | thumbs: median B/A | pairs flagged (mapMs B/A > 1.5x or < 1/1.5) |
|---|---|---|---|---|---|---|---|
| Favorites | warm (block medians) | 2 | 14 | 1.03 | -57 | 0.86 | 1 |
| Favorites | cold | 3 | -356 | 0.79 | -483 | 0.74 | 2 |
| People | warm (block medians) | 2 | -3 | 0.99 | -89 | 0.85 | 0 |
| People | cold | 3 | -1,289 | 0.61 | -1,419 | 0.59 | 1 |
| Organizations | warm (block medians) | 2 | -55 | 0.89 | -88 | 0.83 | 0 |
| Organizations | cold | 3 | -960 | 0.67 | -1,001 | 0.67 | 0 |

## Time to full data (paired)

B's first loaded frame (its full-fetch rows) minus A's first populated frame (A's rows always come from the full fetch), in ms after app init, with the same pairs as above. "Cached rows shown" is, per B launch, first loaded frame minus first populated frame: how long the cached rows were on screen before the full data.

| tab | mode | pairs | full data: median B-A | full data: median B/A | pairs flagged | B cached rows shown (ms) |
|---|---|---|---|---|---|---|
| Favorites | warm (block medians) | 2 | 191 | 1.55 | 1 | 165 [101-265] n=6 |
| Favorites | cold | 3 | -299 | 0.83 | 2 | 58 [44-147] n=3 |
| People | warm (block medians) | 2 | 118 | 1.23 | 0 | 122 [103-168] n=6 |
| People | cold | 3 | -5 | 1.00 | 1 | 1,714 [116-2,937] n=3 |
| Organizations | warm (block medians) | 2 | 5 | 1.01 | 0 | 65 [55-86] n=6 |
| Organizations | cold | 3 | -129 | 0.93 | 0 | 40 [38-1,817] n=3 |

## Favorites

### Warm, overall (6 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 334 [327-421] n=6 | 349 [250-453] n=6 | 1.04 | 15 |
| app init -> first loaded frame (B: full fetch rows) | — | 513 [351-717] n=6 | — | — |
| app init -> visible thumbnails ready | 403 [392-510] n=6 | 351 [252-456] n=6 | 0.87 | -52 |
| app init -> thumbnails verified (B: live photos) | — | 571 [398-853] n=6 | — | — |
| app_delegate_init (ms since process start) | 1,746 [1,736-2,069] n=6 | 2,206 [1,706-2,786] n=6 |  |  |
| storeMs (first enumeration) | 249 [243-308] n=6 | 377 [246-526] n=6 |  |  |
| mapMs | 18 [17-27] n=6 | 29 [17-55] n=6 |  |  |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 |  |  |
| B: first populated frame cached=true | | 6 of 6 | | |
| B: cache launch outcome=used | | 6 of 6 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 5.8, accountsMs 3.0, historyMs 23.6, replayMs 4.0, totalMs 36.0

### Warm, paired blocks (block medians)

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> B1 | 332 | 256 | -76 | 0.77 | 402 | 258 | -144 | 0.64 | 17.6 | 17.3 | 0.98 |
| A2 -> B2 | 350 | 452 | 103 | 1.29 | 425 | 456 | 31 | 1.07 | 18.7 | 44.9 | 2.40 FLAG |

### Warm, time to full data (block medians)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A1 -> B1 | 332 | 358 | 26 | 1.08 | 17.6 | 17.3 | 0.98 |
| A2 -> B2 | 350 | 706 | 356 | 2.02 | 18.7 | 44.9 | 2.40 FLAG |

B cached rows shown before full data: median 165 [101-265] n=6; per launch: 101, 101, 102, 228, 253, 265

### Warm, load proxy and drift per block

| block | first launch | n | app_delegate_init | mapMs | storeMs | frame | thumbs |
|---|---|---|---|---|---|---|---|
| A1 | 13:47:49 | 3 | 1,752 | 17.6 | 245 | 332 | 402 |
| A2 | 13:49:22 | 3 | 1,741 | 18.7 | 257 | 350 | 425 |
| B1 | 13:48:35 | 3 | 1,772 | 17.3 | 249 | 256 | 258 |
| B2 | 13:50:12 | 3 | 2,634 | 44.9 | 502 | 452 | 456 |

### Cold, overall (3 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 1,846 [1,714-1,890] n=3 | 1,357 [1,101-1,547] n=3 | 0.74 | -489 |
| app init -> first loaded frame (B: full fetch rows) | — | 1,415 [1,248-1,591] n=3 | — | — |
| app init -> visible thumbnails ready | 1,960 [1,844-2,032] n=3 | 1,361 [1,104-1,552] n=3 | 0.69 | -600 |
| app init -> thumbnails verified (B: live photos) | — | 1,500 [1,332-1,694] n=3 | — | — |
| app_delegate_init (ms since process start) | 3,455 [3,378-3,518] n=3 | 3,284 [2,937-3,326] n=3 |  |  |
| storeMs (first enumeration) | 420 [383-440] n=3 | 370 [345-504] n=3 |  |  |
| mapMs | 35 [27-44] n=3 | 27 [23-35] n=3 |  |  |
| full fetches per launch | 2 [2-2] n=3 | 1 [1-1] n=3 |  |  |
| B: first populated frame cached=true | | 3 of 3 | | |
| B: cache launch outcome=used | | 3 of 3 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 7.4, accountsMs 5.0, historyMs 29.4, replayMs 5.9, totalMs 47.6

Not measured: favorites-cold-A-1-FAILED-favorites-read-timeout.log (see the notes).

### Cold, paired launches

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A2 -> B1 | 1,846 | 1,101 | -745 | 0.60 | 1,960 | 1,104 | -856 | 0.56 | 35.0 | 22.7 | 0.65 FLAG |
| A3 -> B2 | 1,714 | 1,357 | -356 | 0.79 | 1,844 | 1,361 | -483 | 0.74 | 44.1 | 27.2 | 0.62 FLAG |
| A4 -> B3 | 1,890 | 1,547 | -343 | 0.82 | 2,032 | 1,552 | -481 | 0.76 | 26.6 | 35.4 | 1.33 |

### Cold, time to full data (paired launches)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A2 -> B1 | 1,846 | 1,248 | -598 | 0.68 | 35.0 | 22.7 | 0.65 FLAG |
| A3 -> B2 | 1,714 | 1,415 | -298 | 0.83 | 44.1 | 27.2 | 0.62 FLAG |
| A4 -> B3 | 1,890 | 1,591 | -299 | 0.84 | 26.6 | 35.4 | 1.33 |

B cached rows shown before full data: median 58 [44-147] n=3; per launch: 147, 58, 44

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | frame | cached | thumbs |
|---|---|---|---|---|---|---|---|---|
| B1 | 13:57:39 | 2,937 | 22.7 | 345 | 1 | 1,101 | true | 1,104 |
| A2 | 13:58:30 | 3,378 | 35.0 | 440 | 2 | 1,846 |  | 1,960 |
| B2 | 13:59:19 | 3,326 | 27.2 | 370 | 1 | 1,357 | true | 1,361 |
| A3 | 14:00:10 | 3,455 | 44.1 | 420 | 2 | 1,714 |  | 1,844 |
| B3 | 14:01:06 | 3,284 | 35.4 | 504 | 1 | 1,547 | true | 1,552 |
| A4 | 14:02:02 | 3,518 | 26.6 | 383 | 2 | 1,890 |  | 2,032 |

## People

### Warm, overall (6 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 521 [396-645] n=6 | 517 [434-537] n=6 | 0.99 | -3 |
| app init -> first loaded frame (B: full fetch rows) | — | 626 [564-700] n=6 | — | — |
| app init -> visible thumbnails ready | 609 [482-761] n=6 | 520 [437-540] n=6 | 0.85 | -89 |
| app init -> thumbnails verified (B: live photos) | — | 705 [642-786] n=6 | — | — |
| app_delegate_init (ms since process start) | 1,796 [1,745-2,263] n=6 | 1,973 [1,718-2,300] n=6 |  |  |
| storeMs (first enumeration) | 340 [251-427] n=6 | 379 [318-449] n=6 |  |  |
| mapMs | 32 [18-37] n=6 | 32 [24-48] n=6 |  |  |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 |  |  |
| B: first populated frame cached=true | | 6 of 6 | | |
| B: cache launch outcome=used | | 6 of 6 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 5.3, accountsMs 2.8, historyMs 22.8, replayMs 3.8, totalMs 34.6

### Warm, paired blocks (block medians)

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> B1 | 513 | 503 | -10 | 0.98 | 596 | 505 | -91 | 0.85 | 31.4 | 32.0 | 1.02 |
| A2 -> B2 | 528 | 532 | 3 | 1.01 | 622 | 534 | -88 | 0.86 | 31.9 | 31.4 | 0.98 |

### Warm, time to full data (block medians)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A1 -> B1 | 513 | 606 | 93 | 1.18 | 31.4 | 32.0 | 1.02 |
| A2 -> B2 | 528 | 672 | 143 | 1.27 | 31.9 | 31.4 | 0.98 |

B cached rows shown before full data: median 122 [103-168] n=6; per launch: 114, 130, 103, 168, 135, 111

### Warm, load proxy and drift per block

| block | first launch | n | app_delegate_init | mapMs | storeMs | frame | thumbs |
|---|---|---|---|---|---|---|---|
| A1 | 13:50:56 | 3 | 1,839 | 31.4 | 342 | 513 | 596 |
| A2 | 13:52:05 | 3 | 1,752 | 31.9 | 338 | 528 | 622 |
| B1 | 13:51:33 | 3 | 1,828 | 32.0 | 373 | 503 | 505 |
| B2 | 13:52:34 | 3 | 2,074 | 31.4 | 427 | 532 | 534 |

### Cold, overall (3 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 3,319 [1,770-4,857] n=3 | 2,030 [1,649-2,234] n=3 | 0.61 | -1,289 |
| app init -> first loaded frame (B: full fetch rows) | — | 3,948 [1,765-4,967] n=3 | — | — |
| app init -> visible thumbnails ready | 3,452 [1,926-5,007] n=3 | 2,033 [1,653-2,237] n=3 | 0.59 | -1,419 |
| app init -> thumbnails verified (B: live photos) | — | 4,051 [2,172-5,109] n=3 | — | — |
| app_delegate_init (ms since process start) | 3,048 [2,865-3,244] n=3 | 3,076 [2,934-3,084] n=3 |  |  |
| storeMs (first enumeration) | 438 [393-2,253] n=3 | 476 [462-1,151] n=3 |  |  |
| mapMs | 34 [27-34] n=3 | 32 [32-42] n=3 |  |  |
| full fetches per launch | 2 [1-2] n=3 | 1 [1-1] n=3 |  |  |
| B: first populated frame cached=true | | 3 of 3 | | |
| B: cache launch outcome=used | | 3 of 3 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 12.4, accountsMs 6.9, historyMs 34.3, replayMs 5.1, totalMs 59.2

### Cold, paired launches

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> B1 | 3,319 | 2,030 | -1,289 | 0.61 | 3,452 | 2,033 | -1,419 | 0.59 | 34.3 | 32.3 | 0.94 |
| A2 -> B2 | 1,770 | 1,649 | -121 | 0.93 | 1,926 | 1,653 | -274 | 0.86 | 33.8 | 31.5 | 0.93 |
| A3 -> B3 | 4,857 | 2,234 | -2,624 | 0.46 | 5,007 | 2,237 | -2,770 | 0.45 | 26.7 | 42.2 | 1.58 FLAG |

### Cold, time to full data (paired launches)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A1 -> B1 | 3,319 | 4,967 | 1,648 | 1.50 | 34.3 | 32.3 | 0.94 |
| A2 -> B2 | 1,770 | 1,765 | -5 | 1.00 | 33.8 | 31.5 | 0.93 |
| A3 -> B3 | 4,857 | 3,948 | -910 | 0.81 | 26.7 | 42.2 | 1.58 FLAG |

B cached rows shown before full data: median 1,714 [116-2,937] n=3; per launch: 2,937, 116, 1,714

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | frame | cached | thumbs |
|---|---|---|---|---|---|---|---|---|
| A1 | 14:03:18 | 2,865 | 34.3 | 2,253 | 1 | 3,319 |  | 3,452 |
| B1 | 14:04:25 | 3,084 | 32.3 | 476 | 1 | 2,030 | true | 2,033 |
| A2 | 14:05:18 | 3,244 | 33.8 | 393 | 2 | 1,770 |  | 1,926 |
| B2 | 14:06:15 | 3,076 | 31.5 | 462 | 1 | 1,649 | true | 1,653 |
| A3 | 14:07:06 | 3,048 | 26.7 | 438 | 2 | 4,857 |  | 5,007 |
| B3 | 14:08:08 | 2,934 | 42.2 | 1,151 | 1 | 2,234 | true | 2,237 |

## Organizations

### Warm, overall (6 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 475 [454-670] n=6 | 423 [378-466] n=6 | 0.89 | -52 |
| app init -> first loaded frame (B: full fetch rows) | — | 499 [437-530] n=6 | — | — |
| app init -> visible thumbnails ready | 511 [488-718] n=6 | 427 [381-468] n=6 | 0.84 | -84 |
| app init -> thumbnails verified (B: live photos) | — | 518 [460-548] n=6 | — | — |
| app_delegate_init (ms since process start) | 2,029 [1,799-3,020] n=6 | 2,097 [1,839-2,569] n=6 |  |  |
| storeMs (first enumeration) | 336 [328-443] n=6 | 358 [305-399] n=6 |  |  |
| mapMs | 32 [24-40] n=6 | 29 [22-36] n=6 |  |  |
| full fetches per launch | 1 [1-1] n=6 | 1 [1-1] n=6 |  |  |
| B: first populated frame cached=true | | 6 of 6 | | |
| B: cache launch outcome=used | | 6 of 6 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 5.5, accountsMs 3.0, historyMs 22.6, replayMs 3.7, totalMs 34.8

### Warm, paired blocks (block medians)

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> B1 | 467 | 448 | -19 | 0.96 | 502 | 451 | -52 | 0.90 | 30.2 | 32.4 | 1.07 |
| A2 -> B2 | 493 | 402 | -91 | 0.81 | 528 | 404 | -124 | 0.76 | 33.5 | 26.3 | 0.79 |

### Warm, time to full data (block medians)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A1 -> B1 | 467 | 514 | 47 | 1.10 | 30.2 | 32.4 | 1.07 |
| A2 -> B2 | 493 | 457 | -36 | 0.93 | 33.5 | 26.3 | 0.79 |

B cached rows shown before full data: median 65 [55-86] n=6; per launch: 66, 65, 65, 60, 55, 86

### Warm, load proxy and drift per block

| block | first launch | n | app_delegate_init | mapMs | storeMs | frame | thumbs |
|---|---|---|---|---|---|---|---|
| A1 | 13:53:05 | 3 | 2,009 | 30.2 | 329 | 467 | 502 |
| A2 | 13:54:08 | 3 | 2,314 | 33.5 | 350 | 493 | 528 |
| B1 | 13:53:34 | 3 | 2,208 | 32.4 | 389 | 448 | 451 |
| B2 | 13:54:41 | 3 | 1,986 | 26.3 | 333 | 402 | 404 |

### Cold, overall (3 launches per build)

| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |
|---|---|---|---|---|
| app init -> first populated frame | 2,950 [1,821-4,191] n=3 | 1,989 [1,653-1,991] n=3 | 0.67 | -960 |
| app init -> first loaded frame (B: full fetch rows) | — | 2,030 [1,692-3,807] n=3 | — | — |
| app init -> visible thumbnails ready | 2,994 [1,882-4,252] n=3 | 1,993 [1,660-1,996] n=3 | 0.67 | -1,001 |
| app init -> thumbnails verified (B: live photos) | — | 2,061 [1,716-3,964] n=3 | — | — |
| app_delegate_init (ms since process start) | 3,208 [2,988-3,472] n=3 | 3,309 [2,811-3,513] n=3 |  |  |
| storeMs (first enumeration) | 1,991 [479-3,456] n=3 | 492 [416-602] n=3 |  |  |
| mapMs | 39 [36-51] n=3 | 31 [27-52] n=3 |  |  |
| full fetches per launch | 1 [1-2] n=3 | 1 [1-1] n=3 |  |  |
| B: first populated frame cached=true | | 3 of 3 | | |
| B: cache launch outcome=used | | 3 of 3 | | |
| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | 6 / 6 | | |

B cache launch line (medians): readMs 8.8, accountsMs 5.5, historyMs 27.8, replayMs 5.6, totalMs 49.1

### Cold, paired launches

| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|---|---|---|---|
| A1 -> B1 | 1,821 | 1,653 | -168 | 0.91 | 1,882 | 1,660 | -223 | 0.88 | 36.3 | 27.0 | 0.74 |
| A2 -> B2 | 4,191 | 1,991 | -2,200 | 0.48 | 4,252 | 1,996 | -2,256 | 0.47 | 50.9 | 52.3 | 1.03 |
| A3 -> B3 | 2,950 | 1,989 | -960 | 0.67 | 2,994 | 1,993 | -1,001 | 0.67 | 39.1 | 30.9 | 0.79 |

### Cold, time to full data (paired launches)

| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A | A mapMs | B mapMs | mapMs B/A |
|---|---|---|---|---|---|---|---|
| A1 -> B1 | 1,821 | 1,692 | -129 | 0.93 | 36.3 | 27.0 | 0.74 |
| A2 -> B2 | 4,191 | 2,030 | -2,160 | 0.48 | 50.9 | 52.3 | 1.03 |
| A3 -> B3 | 2,950 | 3,807 | 857 | 1.29 | 39.1 | 30.9 | 0.79 |

B cached rows shown before full data: median 40 [38-1,817] n=3; per launch: 38, 40, 1,817

### Cold, load proxy per launch

| launch | time | app_delegate_init | mapMs | storeMs | full fetches | frame | cached | thumbs |
|---|---|---|---|---|---|---|---|---|
| A1 | 14:09:05 | 3,208 | 36.3 | 479 | 2 | 1,821 |  | 1,882 |
| B1 | 14:10:01 | 3,513 | 27.0 | 416 | 1 | 1,653 | true | 1,660 |
| A2 | 14:10:57 | 3,472 | 50.9 | 3,456 | 1 | 4,191 |  | 4,252 |
| B2 | 14:12:06 | 2,811 | 52.3 | 602 | 1 | 1,991 | true | 1,996 |
| A3 | 14:12:58 | 2,988 | 39.1 | 1,991 | 1 | 2,950 |  | 2,994 |
| B3 | 14:13:49 | 3,309 | 30.9 | 492 | 1 | 1,989 | true | 1,993 |
