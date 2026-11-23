People, cold, C (fix + cache); slowed host, interleaved with the other two modes. Logs: people-cold-C-1.log, people-cold-C-2.log, people-cold-C-3.log. See concurrent-summary.md.

| metric | median | min-max | runs |
|---|---|---|---|
| cache launch: accountsMs | 51.8 | 4.8-64.8 | 3 |
| cache launch: historyMs | 16.1 | 16.0-57.7 | 3 |
| cache launch: readMs | 4.7 | 4.1-4.7 | 3 |
| cache launch: refetchMs | 0.0 | 0.0-0.0 | 3 |
| cache launch: replayMs | 2.9 | 2.1-3.3 | 3 |
| cache launch: totalMs | 75.3 | 68.6-88.9 | 3 |
| count: cache launch used | 1.0 | 1.0-1.0 | 3 |
| count: first populated frame cached | 1.0 | 1.0-1.0 | 3 |
| count: full fetches | 1.0 | 1.0-1.0 | 3 |
| count: full fetches reused | 1.0 | 1.0-1.0 | 3 |
| count: list snapshots | 2.0 | 2.0-2.0 | 3 |
| count: list snapshots with rows | 2.0 | 2.0-2.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> contacts_list first loaded frame ms | 788.4 | 757.6-1682.4 | 3 |
| derived: app init -> contacts_list first populated frame ms | 729.0 | 706.8-1494.1 | 3 |
| derived: app init -> first populated frame ms | 729.0 | 706.8-1494.1 | 3 |
| derived: app init -> visible thumbnails ready ms | 731.4 | 708.7-1496.7 | 3 |
| derived: app init -> visible thumbnails verified ms | 894.7 | 873.2-1819.5 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 12.1 | 12.1-21.8 | 3 |
| enum: storeMs | 185.1 | 181.4-293.0 | 3 |
| enum: totalMs | 197.2 | 193.5-314.8 | 3 |
| list: all snapshots build+apply ms | 81.6 | 75.5-82.5 | 3 |
| list: first rows applyMs | 2.9 | 2.9-2.9 | 3 |
| list: first rows buildMs | 31.6 | 30.6-31.8 | 3 |
| list: rows | 2765.0 | 2765.0-2765.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1485.5 | 1477.3-1681.7 | 3 |
| milestone: contacts_list_first_loaded_frame (ms since process start) | 2273.9 | 2234.9-3364.1 | 3 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 2214.5 | 2184.1-3175.8 | 3 |
| milestone: contacts_list_first_snapshot (ms since process start) | 2144.6 | 2123.6-3101.7 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2268.5 | 2230.9-3361.4 | 3 |
| milestone: contacts_reload_started (ms since process start) | 2006.8 | 1993.0-2960.0 | 3 |
| milestone: did_finish_launching (ms since process start) | 1688.7 | 1686.2-1893.6 | 3 |
| milestone: scene_will_connect (ms since process start) | 1703.4 | 1701.8-1922.9 | 3 |
| photos: fullSize maxBytes | 18704.0 | 18704.0-18704.0 | 3 |
| photos: fullSize maxDecodeMs | 0.5 | 0.5-0.5 | 3 |
| photos: fullSize maxFetchMs | 463.6 | 224.0-489.4 | 3 |
| photos: fullSize medianBytes | 8186.0 | 8186.0-8186.0 | 3 |
| photos: fullSize medianDecodeMs | 0.2 | 0.2-0.2 | 3 |
| photos: fullSize medianFetchMs | 5.7 | 3.2-18.4 | 3 |
| photos: thumbnail maxBytes | 8902.0 | 8902.0-8902.0 | 3 |
| photos: thumbnail maxDecodeMs | 3.2 | 2.0-49.1 | 3 |
| photos: thumbnail maxFetchMs | 75.2 | 60.2-155.2 | 3 |
| photos: thumbnail medianBytes | 5898.0 | 5898.0-5898.0 | 3 |
| photos: thumbnail medianDecodeMs | 1.9 | 1.6-2.1 | 3 |
| photos: thumbnail medianFetchMs | 17.7 | 14.2-32.3 | 3 |
| photos: visible rows | 9.0 | 9.0-9.0 | 3 |
| photos: visible rows flagged with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible rows with live photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 0.0 | 0.0-0.0 | 3 |
| photos: visible thumbnails from cache | 1.0 | 1.0-1.0 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2216.9 | 2186.0-3178.4 | 3 |
| photos: visible thumbnails verified (ms since process start) | 2380.2 | 2350.5-3501.2 | 3 |
| reload: fetchMs | 25.8 | 24.9-28.1 | 3 |
| reload: indexMs | 4.4 | 4.3-4.6 | 3 |
| reload: projectionWalkMs | 182.1 | 164.2-319.3 | 3 |
| reload: publishMs | 49.2 | 43.6-50.0 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 182.2 | 164.2-319.3 | 3 |
| reload: totalMs | 261.5 | 237.8-401.2 | 3 |
