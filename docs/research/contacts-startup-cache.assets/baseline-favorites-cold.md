Store state (median): enum storeMs 256.0, reload fetchMs 117.3. The fast store state survived every reboot (cold storeMs 221-296; the slow state was 1,035-1,109).
Favorites launch, cold (shutdown + boot before each launch, launched 9-19 s after boot; tabs rotated Favorites, People, Organizations across reboots), baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 3 runs.
Run 3 fetched twice: the launch prefetch finished before the reload started, so the reload began a second full fetch (`count: full fetches` 2). `enum: storeMs` is the first enumeration (the prefetch); `reload: fetchMs` is what the reload waited for.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 1.0 | 1.0-2.0 | 3 |
| count: list snapshots | 5.0 | 5.0-5.0 | 3 |
| count: list snapshots with rows | 5.0 | 5.0-5.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> favorites_list first populated frame ms | 590.8 | 452.0-848.4 | 3 |
| derived: app init -> visible thumbnails ready ms | 667.6 | 517.0-915.8 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 17.6 | 15.3-21.1 | 3 |
| enum: storeMs | 256.0 | 221.1-296.0 | 3 |
| enum: totalMs | 273.6 | 236.4-317.2 | 3 |
| list: all snapshots build+apply ms | 0.0 | 0.0-0.0 | 3 |
| list: first rows applyMs | 0.0 | 0.0-0.0 | 3 |
| list: first rows buildMs | 0.0 | 0.0-0.0 | 3 |
| list: rows | 43.0 | 43.0-43.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 1430.9 | 1394.1-1566.5 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 2073.8 | 1827.0-2397.4 | 3 |
| milestone: contacts_reload_started (ms since process start) | 1928.9 | 1697.0-2100.1 | 3 |
| milestone: did_finish_launching (ms since process start) | 1624.1 | 1574.0-1770.3 | 3 |
| milestone: favorites_list_first_populated_frame (ms since process start) | 2021.7 | 1846.1-2414.9 | 3 |
| milestone: favorites_list_first_snapshot (ms since process start) | 2018.0 | 1839.7-2409.9 | 3 |
| milestone: scene_will_connect (ms since process start) | 1651.0 | 1599.0-1785.6 | 3 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 3 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.4 | 3 |
| photos: fullSize maxFetchMs | 185.2 | 170.6-241.2 | 3 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 3 |
| photos: fullSize medianDecodeMs | 0.2 | 0.2-0.2 | 3 |
| photos: fullSize medianFetchMs | 3.3 | 2.7-3.6 | 3 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 3 |
| photos: thumbnail maxDecodeMs | 1.9 | 1.7-3.5 | 3 |
| photos: thumbnail maxFetchMs | 14.5 | 14.2-23.6 | 3 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 3 |
| photos: thumbnail medianDecodeMs | 1.1 | 1.0-1.5 | 3 |
| photos: thumbnail medianFetchMs | 13.7 | 13.6-14.4 | 3 |
| photos: visible rows | 10.0 | 10.0-10.0 | 3 |
| photos: visible rows with photo | 6.0 | 5.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 67.3 | 64.9-76.6 | 3 |
| photos: visible thumbnails ready (ms since process start) | 2098.5 | 1911.1-2482.3 | 3 |
| reload: fetchMs | 117.3 | 57.6-283.3 | 3 |
| reload: indexMs | 4.6 | 4.3-4.9 | 3 |
| reload: projectionWalkMs | 8.3 | 7.3-82.2 | 3 |
| reload: publishMs | 0.8 | 0.0-0.9 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 8.4 | 7.4-82.3 | 3 |
| reload: totalMs | 144.8 | 129.8-297.1 | 3 |
