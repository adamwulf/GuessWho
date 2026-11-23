Store state (median): enum storeMs 258.1, reload fetchMs 203.1. The fast store state survived every reboot (cold storeMs 221-296; the slow state was 1,035-1,109).
People launch, cold (shutdown + boot before each launch, launched 9-19 s after boot; tabs rotated Favorites, People, Organizations across reboots), baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 3 runs.
Runs 2 and 3 fetched twice: the launch prefetch finished before the reload started, so the reload began a second full fetch (`count: full fetches` 2). `enum: storeMs` is the first enumeration (the prefetch); `reload: fetchMs` is what the reload waited for.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 2.0 | 1.0-2.0 | 3 |
| count: list snapshots | 2.0 | 2.0-2.0 | 3 |
| count: list snapshots with rows | 1.0 | 1.0-1.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> contacts_list first populated frame ms | 925.5 | 578.3-953.8 | 3 |
| derived: app init -> first populated frame ms | 925.5 | 578.3-953.8 | 3 |
| derived: app init -> visible thumbnails ready ms | 1000.8 | 661.2-1027.2 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 19.9 | 14.5-20.4 | 3 |
| enum: storeMs | 258.1 | 238.6-279.3 | 3 |
| enum: totalMs | 277.9 | 253.1-299.6 | 3 |
| list: all snapshots build+apply ms | 63.3 | 61.7-63.5 | 3 |
| list: first rows applyMs | 25.1 | 24.8-25.4 | 3 |
| list: first rows buildMs | 37.7 | 36.4-38.5 | 3 |
| list: rows | 2765.0 | 2765.0-2765.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1366.1 | 1342.1-1559.2 | 3 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 2295.9 | 1944.4-2484.7 | 3 |
| milestone: contacts_list_first_snapshot (ms since process start) | 2290.0 | 1943.6-2478.5 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2290.2 | 1943.8-2478.8 | 3 |
| milestone: contacts_reload_started (ms since process start) | 1914.0 | 1718.7-2206.4 | 3 |
| milestone: did_finish_launching (ms since process start) | 1569.5 | 1547.2-1772.0 | 3 |
| milestone: scene_will_connect (ms since process start) | 1600.2 | 1575.2-1801.1 | 3 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 3 |
| photos: fullSize maxDecodeMs | 0.4 | 0.3-0.5 | 3 |
| photos: fullSize maxFetchMs | 207.9 | 190.1-214.7 | 3 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 3 |
| photos: fullSize medianDecodeMs | 0.2 | 0.2-0.2 | 3 |
| photos: fullSize medianFetchMs | 4.0 | 3.1-5.4 | 3 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 3 |
| photos: thumbnail maxDecodeMs | 1.6 | 1.6-1.9 | 3 |
| photos: thumbnail maxFetchMs | 14.6 | 14.2-14.7 | 3 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 3 |
| photos: thumbnail medianDecodeMs | 1.3 | 1.0-1.3 | 3 |
| photos: thumbnail medianFetchMs | 13.8 | 13.3-13.9 | 3 |
| photos: visible rows | 9.0 | 9.0-9.0 | 3 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 60.1 | 58.9-63.2 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2369.3 | 2027.3-2560.0 | 3 |
| reload: fetchMs | 203.1 | 156.1-308.7 | 3 |
| reload: indexMs | 4.5 | 4.4-4.5 | 3 |
| reload: projectionWalkMs | 0.0 | 0.0-0.1 | 3 |
| reload: publishMs | 64.3 | 62.8-64.6 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 0.1 | 0.1-0.1 | 3 |
| reload: totalMs | 272.3 | 225.0-376.1 | 3 |
