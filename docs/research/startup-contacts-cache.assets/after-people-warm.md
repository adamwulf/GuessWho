Store state (median): enum storeMs 163.0, reload fetchMs 158.7.
People launch, warm, after build 840ad31 (startup cache), merged into the bench branch, 1 discarded + 5 runs. Every run used the cache and ran one full fetch (the reload joined it).
At the cached frame, seed photos on screen equal the visible rows flagged with a photo (6 of 6).

| metric | median | min-max | runs |
|---|---|---|---|
| cache launch: accountsMs | 1.8 | 1.7-1.9 | 5 |
| cache launch: historyMs | 12.9 | 12.5-13.2 | 5 |
| cache launch: readMs | 3.2 | 3.1-3.5 | 5 |
| cache launch: refetchMs | 0.0 | 0.0-0.0 | 5 |
| cache launch: replayMs | 2.1 | 2.0-2.3 | 5 |
| cache launch: totalMs | 20.0 | 19.3-20.6 | 5 |
| count: cache launch used | 1.0 | 1.0-1.0 | 5 |
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: full fetches reused | 0.0 | 0.0-0.0 | 5 |
| count: list snapshots | 2.0 | 2.0-2.0 | 5 |
| count: list snapshots with rows | 2.0 | 2.0-2.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> contacts_list first loaded frame ms | 319.3 | 317.4-326.6 | 5 |
| derived: app init -> contacts_list first populated frame ms | 257.9 | 254.1-266.5 | 5 |
| derived: app init -> first populated frame ms | 257.9 | 254.1-266.5 | 5 |
| derived: app init -> visible thumbnails ready ms | 259.5 | 255.5-268.2 | 5 |
| derived: app init -> visible thumbnails verified ms | 370.7 | 367.2-378.3 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 11.7 | 11.4-12.5 | 5 |
| enum: storeMs | 163.0 | 162.3-164.8 | 5 |
| enum: totalMs | 174.5 | 174.2-176.4 | 5 |
| list: all snapshots build+apply ms | 81.5 | 80.4-84.4 | 5 |
| list: first rows applyMs | 2.7 | 2.6-2.7 | 5 |
| list: first rows buildMs | 28.7 | 27.7-28.9 | 5 |
| list: rows | 2765.0 | 2765.0-2765.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1119.2 | 1095.1-1221.3 | 5 |
| milestone: contacts_list_first_loaded_frame (ms since process start) | 1436.7 | 1414.4-1547.9 | 5 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 1377.1 | 1353.9-1487.8 | 5 |
| milestone: contacts_list_first_snapshot (ms since process start) | 1333.2 | 1310.2-1439.1 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1434.5 | 1409.9-1543.4 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1218.5 | 1193.6-1325.9 | 5 |
| milestone: did_finish_launching (ms since process start) | 1137.6 | 1112.3-1240.1 | 5 |
| milestone: scene_will_connect (ms since process start) | 1160.3 | 1134.7-1264.1 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.5 | 5 |
| photos: fullSize maxFetchMs | 3.2 | 2.8-3.3 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.1 | 0.1-0.2 | 5 |
| photos: fullSize medianFetchMs | 2.4 | 2.0-2.4 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 1.5 | 1.3-1.6 | 5 |
| photos: thumbnail maxFetchMs | 13.6 | 13.3-14.0 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.0 | 0.9-1.1 | 5 |
| photos: thumbnail medianFetchMs | 13.2 | 12.9-13.5 | 5 |
| photos: visible rows | 9.0 | 9.0-9.0 | 5 |
| photos: visible rows flagged with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with live photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible thumbnails durationMs | 0.0 | 0.0-0.0 | 5 |
| photos: visible thumbnails from cache | 1.0 | 1.0-1.0 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1378.7 | 1355.4-1489.5 | 5 |
| photos: visible thumbnails verified (ms since process start) | 1489.6 | 1465.8-1599.6 | 5 |
| reload: fetchMs | 158.7 | 156.3-160.4 | 5 |
| reload: indexMs | 4.0 | 3.9-4.2 | 5 |
| reload: projectionWalkMs | 0.8 | 0.1-3.0 | 5 |
| reload: provisionalMs | 1.4 | 1.4-1.5 | 5 |
| reload: publishMs | 52.5 | 50.2-54.3 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 0.9 | 0.2-3.1 | 5 |
| reload: totalMs | 217.3 | 215.9-220.7 | 5 |
