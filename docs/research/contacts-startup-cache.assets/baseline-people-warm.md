Store state (median): enum storeMs 175.4, reload fetchMs 107.4.
People launch, warm, baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 1 discarded + 5 runs.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: list snapshots | 2.0 | 2.0-2.0 | 5 |
| count: list snapshots with rows | 1.0 | 1.0-1.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> contacts_list first populated frame ms | 277.3 | 268.5-294.2 | 5 |
| derived: app init -> first populated frame ms | 277.3 | 268.5-294.2 | 5 |
| derived: app init -> visible thumbnails ready ms | 344.1 | 333.4-364.5 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 12.5 | 12.1-13.2 | 5 |
| enum: storeMs | 175.4 | 168.9-189.0 | 5 |
| enum: totalMs | 188.6 | 181.0-201.7 | 5 |
| list: all snapshots build+apply ms | 56.6 | 54.0-57.9 | 5 |
| list: first rows applyMs | 23.2 | 20.9-23.4 | 5 |
| list: first rows buildMs | 33.3 | 33.0-34.4 | 5 |
| list: rows | 2765.0 | 2765.0-2765.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1227.3 | 1155.8-1255.9 | 5 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 1504.6 | 1424.3-1550.1 | 5 |
| milestone: contacts_list_first_snapshot (ms since process start) | 1498.9 | 1419.2-1543.7 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1499.1 | 1419.4-1543.9 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1330.6 | 1252.9-1365.0 | 5 |
| milestone: did_finish_launching (ms since process start) | 1245.6 | 1172.8-1275.6 | 5 |
| milestone: scene_will_connect (ms since process start) | 1264.3 | 1194.9-1302.0 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.4 | 5 |
| photos: fullSize maxFetchMs | 3.0 | 2.9-3.3 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.1 | 0.1-0.2 | 5 |
| photos: fullSize medianFetchMs | 2.5 | 2.4-2.6 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 1.4 | 1.4-1.6 | 5 |
| photos: thumbnail maxFetchMs | 13.6 | 13.6-13.7 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.0 | 1.0-1.1 | 5 |
| photos: thumbnail medianFetchMs | 13.3 | 13.2-13.4 | 5 |
| photos: visible rows | 9.0 | 9.0-9.0 | 5 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible thumbnails durationMs | 53.3 | 51.9-56.6 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1571.4 | 1489.2-1620.4 | 5 |
| reload: fetchMs | 107.4 | 104.6-115.8 | 5 |
| reload: indexMs | 4.1 | 4.1-4.3 | 5 |
| reload: projectionWalkMs | 0.0 | 0.0-0.1 | 5 |
| reload: publishMs | 57.4 | 54.8-59.0 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 0.1 | 0.1-0.1 | 5 |
| reload: totalMs | 168.4 | 166.4-178.8 | 5 |
