Store state (median): enum storeMs 173.1, reload fetchMs 107.3.
Organizations launch, warm, baseline build ead02c2 (b21867b + measurement hooks 7e1fd73), 1 discarded + 5 runs.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: list snapshots | 2.0 | 2.0-2.0 | 5 |
| count: list snapshots with rows | 1.0 | 1.0-1.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> organizations_list first populated frame ms | 241.3 | 235.6-259.1 | 5 |
| derived: app init -> visible thumbnails ready ms | 267.3 | 260.4-285.0 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 12.5 | 12.0-13.3 | 5 |
| enum: storeMs | 173.1 | 168.6-184.9 | 5 |
| enum: totalMs | 185.2 | 181.0-197.9 | 5 |
| list: all snapshots build+apply ms | 26.7 | 25.0-28.9 | 5 |
| list: first rows applyMs | 19.9 | 18.4-21.4 | 5 |
| list: first rows buildMs | 6.6 | 6.4-7.3 | 5 |
| list: rows | 276.0 | 276.0-276.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1175.1 | 1141.9-1291.9 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1406.4 | 1373.5-1541.4 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1272.2 | 1239.5-1395.5 | 5 |
| milestone: did_finish_launching (ms since process start) | 1191.9 | 1159.3-1310.3 | 5 |
| milestone: organizations_list_first_populated_frame (ms since process start) | 1410.7 | 1377.8-1546.6 | 5 |
| milestone: organizations_list_first_snapshot (ms since process start) | 1406.3 | 1373.3-1541.3 | 5 |
| milestone: scene_will_connect (ms since process start) | 1214.1 | 1181.8-1335.5 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.3 | 5 |
| photos: fullSize maxFetchMs | 2.9 | 2.7-3.5 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.1 | 0.1-0.1 | 5 |
| photos: fullSize medianFetchMs | 2.4 | 2.2-2.4 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 25.2 | 21.6-26.0 | 5 |
| photos: thumbnail maxFetchMs | 14.1 | 13.5-14.5 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.1 | 1.0-1.1 | 5 |
| photos: thumbnail medianFetchMs | 13.4 | 12.8-13.4 | 5 |
| photos: visible rows | 11.0 | 11.0-11.0 | 5 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible thumbnails durationMs | 25.8 | 24.7-27.0 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1435.5 | 1403.5-1573.8 | 5 |
| reload: fetchMs | 107.3 | 103.8-111.8 | 5 |
| reload: indexMs | 4.0 | 4.0-4.3 | 5 |
| reload: projectionWalkMs | 0.0 | 0.0-4.9 | 5 |
| reload: publishMs | 27.2 | 25.6-29.9 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 0.1 | 0.1-4.9 | 5 |
| reload: totalMs | 138.7 | 133.9-149.8 | 5 |
