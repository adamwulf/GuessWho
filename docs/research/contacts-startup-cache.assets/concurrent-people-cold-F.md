People, cold, F (fix only (--bench-no-list-cache)); slowed host, interleaved with the other two modes. Logs: people-cold-F-1.log, people-cold-F-2.log, people-cold-F-3.log. See concurrent-summary.md.

| metric | median | min-max | runs |
|---|---|---|---|
| count: first populated frame cached | 0.0 | 0.0-0.0 | 3 |
| count: full fetches | 1.0 | 1.0-1.0 | 3 |
| count: full fetches reused | 1.0 | 1.0-1.0 | 3 |
| count: list snapshots | 2.0 | 2.0-2.0 | 3 |
| count: list snapshots with rows | 2.0 | 2.0-2.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> contacts_list first loaded frame ms | 721.1 | 686.8-744.5 | 3 |
| derived: app init -> contacts_list first populated frame ms | 721.2 | 686.9-744.6 | 3 |
| derived: app init -> first populated frame ms | 721.2 | 686.9-744.6 | 3 |
| derived: app init -> visible thumbnails ready ms | 874.9 | 774.7-883.1 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 13.4 | 11.6-13.4 | 3 |
| enum: storeMs | 190.8 | 172.7-195.1 | 3 |
| enum: totalMs | 204.2 | 184.3-208.6 | 3 |
| list: all snapshots build+apply ms | 87.9 | 85.9-89.0 | 3 |
| list: first rows applyMs | 2.9 | 2.8-3.1 | 3 |
| list: first rows buildMs | 37.1 | 36.0-40.0 | 3 |
| list: rows | 2765.0 | 2765.0-2765.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1451.1 | 1437.7-1519.3 | 3 |
| milestone: contacts_list_first_loaded_frame (ms since process start) | 2195.6 | 2158.8-2206.1 | 3 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 2195.7 | 2158.9-2206.2 | 3 |
| milestone: contacts_list_first_snapshot (ms since process start) | 2168.0 | 2126.8-2177.7 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2316.8 | 2208.6-2403.7 | 3 |
| milestone: contacts_reload_started (ms since process start) | 2026.8 | 1978.3-2035.7 | 3 |
| milestone: did_finish_launching (ms since process start) | 1662.5 | 1657.5-1727.6 | 3 |
| milestone: scene_will_connect (ms since process start) | 1694.2 | 1686.7-1757.3 | 3 |
| photos: fullSize maxBytes | 18704.0 | 18704.0-18704.0 | 3 |
| photos: fullSize maxDecodeMs | 0.5 | 0.5-6.2 | 3 |
| photos: fullSize maxFetchMs | 429.7 | 219.8-493.8 | 3 |
| photos: fullSize medianBytes | 8186.0 | 8186.0-8186.0 | 3 |
| photos: fullSize medianDecodeMs | 0.2 | 0.2-0.2 | 3 |
| photos: fullSize medianFetchMs | 4.0 | 3.8-4.4 | 3 |
| photos: thumbnail maxBytes | 8902.0 | 8902.0-8902.0 | 3 |
| photos: thumbnail maxDecodeMs | 2.0 | 1.8-51.7 | 3 |
| photos: thumbnail maxFetchMs | 28.0 | 13.3-47.6 | 3 |
| photos: thumbnail medianBytes | 5898.0 | 5898.0-5898.0 | 3 |
| photos: thumbnail medianDecodeMs | 1.8 | 1.3-1.9 | 3 |
| photos: thumbnail medianFetchMs | 14.1 | 12.3-14.6 | 3 |
| photos: visible rows | 9.0 | 9.0-9.0 | 3 |
| photos: visible rows with photo | 6.0 | 5.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 135.8 | 86.0-150.4 | 3 |
| photos: visible thumbnails from cache | 0.0 | 0.0-0.0 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2312.6 | 2294.0-2334.2 | 3 |
| reload: fetchMs | 21.3 | 20.4-23.4 | 3 |
| reload: indexMs | 4.8 | 4.6-5.0 | 3 |
| reload: projectionWalkMs | 216.7 | 157.6-290.2 | 3 |
| reload: publishMs | 48.1 | 46.3-49.2 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 216.8 | 157.6-290.3 | 3 |
| reload: totalMs | 289.9 | 230.1-367.9 | 3 |
