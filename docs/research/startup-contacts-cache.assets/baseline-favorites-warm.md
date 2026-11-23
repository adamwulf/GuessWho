Store state (median): enum storeMs 178.6, reload fetchMs 105.9.
Favorites launch, warm, baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 1 discarded + 5 runs.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: list snapshots | 5.0 | 5.0-5.0 | 5 |
| count: list snapshots with rows | 5.0 | 5.0-5.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> favorites_list first populated frame ms | 243.1 | 229.8-249.0 | 5 |
| derived: app init -> visible thumbnails ready ms | 297.3 | 281.5-308.8 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 12.3 | 12.0-13.4 | 5 |
| enum: storeMs | 178.6 | 168.4-181.8 | 5 |
| enum: totalMs | 190.9 | 180.5-194.8 | 5 |
| list: all snapshots build+apply ms | 0.0 | 0.0-0.0 | 5 |
| list: first rows applyMs | 0.0 | 0.0-0.0 | 5 |
| list: first rows buildMs | 0.0 | 0.0-0.0 | 5 |
| list: rows | 43.0 | 43.0-43.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1321.8 | 1145.7-1358.9 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1545.9 | 1359.4-1589.5 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1426.5 | 1244.8-1468.8 | 5 |
| milestone: did_finish_launching (ms since process start) | 1339.5 | 1163.8-1378.3 | 5 |
| milestone: favorites_list_first_populated_frame (ms since process start) | 1564.9 | 1375.5-1607.9 | 5 |
| milestone: favorites_list_first_snapshot (ms since process start) | 1559.5 | 1370.8-1601.8 | 5 |
| milestone: scene_will_connect (ms since process start) | 1352.5 | 1186.2-1404.5 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.3 | 5 |
| photos: fullSize maxFetchMs | 3.1 | 2.8-3.2 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.2 | 0.1-0.2 | 5 |
| photos: fullSize medianFetchMs | 2.4 | 2.3-2.9 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 1.5 | 1.4-1.5 | 5 |
| photos: thumbnail maxFetchMs | 13.6 | 13.5-13.7 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.0 | 0.9-1.0 | 5 |
| photos: thumbnail medianFetchMs | 13.1 | 13.0-13.4 | 5 |
| photos: visible rows | 10.0 | 10.0-10.0 | 5 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible thumbnails durationMs | 54.0 | 51.5-61.3 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1619.1 | 1427.2-1664.2 | 5 |
| reload: fetchMs | 105.9 | 102.5-107.9 | 5 |
| reload: indexMs | 4.3 | 4.3-4.7 | 5 |
| reload: projectionWalkMs | 7.2 | 7.1-7.5 | 5 |
| reload: publishMs | 0.7 | 0.6-0.7 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 7.2 | 7.1-7.5 | 5 |
| reload: totalMs | 118.8 | 114.5-120.6 | 5 |
