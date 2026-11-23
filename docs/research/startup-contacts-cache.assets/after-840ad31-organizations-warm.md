Store state (median): enum storeMs 176.4, reload fetchMs 142.2.
Organizations launch, warm, after build 840ad31 (startup cache), merged into the bench branch, 1 discarded + 5 runs. Every run used the cache and ran one full fetch (the reload joined it).
At the cached frame, seed photos on screen equal the visible rows flagged with a photo (6 of 6).

| metric | median | min-max | runs |
|---|---|---|---|
| cache launch: accountsMs | 1.9 | 1.6-2.4 | 5 |
| cache launch: historyMs | 13.0 | 12.5-13.7 | 5 |
| cache launch: readMs | 3.7 | 3.1-3.9 | 5 |
| cache launch: refetchMs | 0.0 | 0.0-0.0 | 5 |
| cache launch: replayMs | 2.2 | 2.1-2.2 | 5 |
| cache launch: totalMs | 20.6 | 19.7-22.0 | 5 |
| count: cache launch used | 1.0 | 1.0-1.0 | 5 |
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: full fetches reused | 0.0 | 0.0-0.0 | 5 |
| count: list snapshots | 2.0 | 2.0-2.0 | 5 |
| count: list snapshots with rows | 2.0 | 2.0-2.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> organizations_list first loaded frame ms | 268.8 | 260.7-270.8 | 5 |
| derived: app init -> organizations_list first populated frame ms | 245.1 | 237.9-246.2 | 5 |
| derived: app init -> visible thumbnails ready ms | 246.7 | 239.7-247.8 | 5 |
| derived: app init -> visible thumbnails verified ms | 284.0 | 276.9-286.7 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 11.7 | 11.7-12.0 | 5 |
| enum: storeMs | 176.4 | 169.1-181.4 | 5 |
| enum: totalMs | 188.3 | 180.9-193.1 | 5 |
| list: all snapshots build+apply ms | 17.4 | 17.2-18.2 | 5 |
| list: first rows applyMs | 1.5 | 1.5-1.6 | 5 |
| list: first rows buildMs | 5.0 | 4.8-5.3 | 5 |
| list: rows | 276.0 | 276.0-276.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1202.7 | 1098.2-1232.2 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1469.0 | 1355.5-1496.7 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1305.1 | 1196.8-1335.3 | 5 |
| milestone: did_finish_launching (ms since process start) | 1220.9 | 1115.5-1251.6 | 5 |
| milestone: organizations_list_first_loaded_frame (ms since process start) | 1473.5 | 1358.9-1501.0 | 5 |
| milestone: organizations_list_first_populated_frame (ms since process start) | 1448.9 | 1336.1-1477.3 | 5 |
| milestone: organizations_list_first_snapshot (ms since process start) | 1400.9 | 1287.1-1429.0 | 5 |
| milestone: scene_will_connect (ms since process start) | 1244.9 | 1137.2-1275.7 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.4 | 5 |
| photos: fullSize maxFetchMs | 2.9 | 2.7-3.2 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.2 | 0.1-0.2 | 5 |
| photos: fullSize medianFetchMs | 2.4 | 2.2-2.8 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 26.3 | 21.3-27.0 | 5 |
| photos: thumbnail maxFetchMs | 13.5 | 13.4-13.9 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.0 | 0.9-1.1 | 5 |
| photos: thumbnail medianFetchMs | 13.3 | 13.2-13.4 | 5 |
| photos: visible rows | 11.0 | 11.0-11.0 | 5 |
| photos: visible rows flagged with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with live photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible thumbnails durationMs | 0.0 | 0.0-0.0 | 5 |
| photos: visible thumbnails from cache | 1.0 | 1.0-1.0 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1450.5 | 1337.9-1478.9 | 5 |
| photos: visible thumbnails verified (ms since process start) | 1489.4 | 1375.1-1518.0 | 5 |
| reload: fetchMs | 142.2 | 135.4-143.8 | 5 |
| reload: indexMs | 4.2 | 4.2-4.3 | 5 |
| reload: projectionWalkMs | 1.2 | 0.8-1.3 | 5 |
| reload: provisionalMs | 1.5 | 1.4-1.6 | 5 |
| reload: publishMs | 12.4 | 12.2-12.9 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 1.2 | 0.9-1.3 | 5 |
| reload: totalMs | 161.3 | 154.6-163.8 | 5 |
