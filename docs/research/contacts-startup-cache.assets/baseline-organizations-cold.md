Store state (median): enum storeMs 276.2, reload fetchMs 249.4. The fast store state survived every reboot (cold storeMs 221-296; the slow state was 1,035-1,109).
Organizations launch, cold (shutdown + boot before each launch, launched 9-19 s after boot; tabs rotated Favorites, People, Organizations across reboots), baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 3 runs.
Runs 2 and 3 fetched twice: the launch prefetch finished before the reload started, so the reload began a second full fetch (`count: full fetches` 2). `enum: storeMs` is the first enumeration (the prefetch); `reload: fetchMs` is what the reload waited for.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 2.0 | 1.0-2.0 | 3 |
| count: list snapshots | 2.0 | 2.0-2.0 | 3 |
| count: list snapshots with rows | 1.0 | 1.0-1.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> organizations_list first populated frame ms | 895.8 | 554.5-1032.0 | 3 |
| derived: app init -> visible thumbnails ready ms | 924.8 | 582.1-1064.4 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 18.6 | 16.3-19.2 | 3 |
| enum: storeMs | 276.2 | 274.1-294.9 | 3 |
| enum: totalMs | 294.8 | 293.4-311.2 | 3 |
| list: all snapshots build+apply ms | 35.4 | 31.6-39.7 | 3 |
| list: first rows applyMs | 26.9 | 23.0-30.1 | 3 |
| list: first rows buildMs | 8.4 | 8.3-9.3 | 3 |
| list: rows | 276.0 | 276.0-276.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1509.0 | 1308.1-1589.5 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2479.4 | 1856.9-2534.3 | 3 |
| milestone: contacts_reload_started (ms since process start) | 2162.8 | 1651.2-2237.5 | 3 |
| milestone: did_finish_launching (ms since process start) | 1766.9 | 1503.3-1802.2 | 3 |
| milestone: organizations_list_first_populated_frame (ms since process start) | 2485.3 | 1862.6-2541.0 | 3 |
| milestone: organizations_list_first_snapshot (ms since process start) | 2479.2 | 1856.7-2534.1 | 3 |
| milestone: scene_will_connect (ms since process start) | 1802.7 | 1534.6-1830.9 | 3 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 3 |
| photos: fullSize maxDecodeMs | 0.5 | 0.4-0.7 | 3 |
| photos: fullSize maxFetchMs | 223.0 | 181.3-283.5 | 3 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 3 |
| photos: fullSize medianDecodeMs | 0.2 | 0.2-0.3 | 3 |
| photos: fullSize medianFetchMs | 4.7 | 3.8-6.2 | 3 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 3 |
| photos: thumbnail maxDecodeMs | 34.2 | 34.0-45.6 | 3 |
| photos: thumbnail maxFetchMs | 14.9 | 14.7-16.6 | 3 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 3 |
| photos: thumbnail medianDecodeMs | 1.4 | 1.0-1.4 | 3 |
| photos: thumbnail medianFetchMs | 14.0 | 13.4-14.1 | 3 |
| photos: visible rows | 11.0 | 11.0-11.0 | 3 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 28.8 | 27.3-32.2 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2514.3 | 1890.2-2573.4 | 3 |
| reload: fetchMs | 249.4 | 168.5-275.1 | 3 |
| reload: indexMs | 4.9 | 4.4-6.3 | 3 |
| reload: projectionWalkMs | 0.0 | 0.0-0.0 | 3 |
| reload: publishMs | 36.3 | 32.6-40.9 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 0.1 | 0.1-0.1 | 3 |
| reload: totalMs | 296.6 | 205.6-316.4 | 3 |
