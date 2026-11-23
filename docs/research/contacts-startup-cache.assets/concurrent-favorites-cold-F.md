Favorites, cold, F (fix only (--bench-no-list-cache)); slowed host, interleaved with the other two modes. Logs: favorites-cold-F-1.log, favorites-cold-F-2.log, favorites-cold-F-3.log. See concurrent-summary.md.

| metric | median | min-max | runs |
|---|---|---|---|
| count: first populated frame cached | 0.0 | 0.0-0.0 | 3 |
| count: full fetches | 1.0 | 1.0-1.0 | 3 |
| count: full fetches reused | 1.0 | 1.0-1.0 | 3 |
| count: list snapshots | 5.0 | 5.0-5.0 | 3 |
| count: list snapshots with rows | 5.0 | 5.0-5.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> favorites_list first loaded frame ms | 634.6 | 617.9-1518.6 | 3 |
| derived: app init -> favorites_list first populated frame ms | 634.9 | 618.2-1518.8 | 3 |
| derived: app init -> visible thumbnails ready ms | 809.7 | 699.8-1711.1 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 13.3 | 12.1-17.9 | 3 |
| enum: storeMs | 210.8 | 196.0-270.1 | 3 |
| enum: totalMs | 224.1 | 208.1-288.0 | 3 |
| list: all snapshots build+apply ms | 0.0 | 0.0-0.0 | 3 |
| list: first rows applyMs | 0.0 | 0.0-0.0 | 3 |
| list: first rows buildMs | 0.0 | 0.0-0.0 | 3 |
| list: rows | 43.0 | 43.0-43.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1600.4 | 1528.9-1744.2 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2267.2 | 2266.9-3861.9 | 3 |
| milestone: contacts_reload_started (ms since process start) | 2145.1 | 2080.5-3103.1 | 3 |
| milestone: did_finish_launching (ms since process start) | 1807.2 | 1735.1-1992.4 | 3 |
| milestone: favorites_list_first_loaded_frame (ms since process start) | 2218.3 | 2163.5-3262.8 | 3 |
| milestone: favorites_list_first_populated_frame (ms since process start) | 2218.6 | 2163.8-3263.0 | 3 |
| milestone: favorites_list_first_snapshot (ms since process start) | 2192.7 | 2131.6-3261.4 | 3 |
| milestone: scene_will_connect (ms since process start) | 1838.0 | 1765.7-2011.5 | 3 |
| photos: fullSize maxBytes | 18704.0 | 18704.0-18704.0 | 3 |
| photos: fullSize maxDecodeMs | 0.5 | 0.4-0.8 | 3 |
| photos: fullSize maxFetchMs | 276.4 | 209.3-686.7 | 3 |
| photos: fullSize medianBytes | 8186.0 | 8186.0-8186.0 | 3 |
| photos: fullSize medianDecodeMs | 0.3 | 0.3-0.3 | 3 |
| photos: fullSize medianFetchMs | 6.2 | 4.6-10.0 | 3 |
| photos: thumbnail maxBytes | 8902.0 | 8902.0-8902.0 | 3 |
| photos: thumbnail maxDecodeMs | 12.7 | 1.8-15.0 | 3 |
| photos: thumbnail maxFetchMs | 41.3 | 13.1-53.3 | 3 |
| photos: thumbnail medianBytes | 5898.0 | 5898.0-5898.0 | 3 |
| photos: thumbnail medianDecodeMs | 2.2 | 1.4-3.3 | 3 |
| photos: thumbnail medianFetchMs | 22.9 | 12.6-28.7 | 3 |
| photos: visible rows | 10.0 | 10.0-10.0 | 3 |
| photos: visible rows with photo | 5.0 | 5.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 174.0 | 79.4-188.7 | 3 |
| photos: visible thumbnails from cache | 0.0 | 0.0-0.0 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2338.6 | 2300.2-3455.3 | 3 |
| reload: fetchMs | 25.5 | 21.3-113.6 | 3 |
| reload: indexMs | 5.0 | 4.5-6.5 | 3 |
| reload: projectionWalkMs | 155.2 | 94.8-637.3 | 3 |
| reload: publishMs | 0.9 | 0.8-1.0 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 155.2 | 94.9-637.4 | 3 |
| reload: totalMs | 186.2 | 121.9-758.5 | 3 |
