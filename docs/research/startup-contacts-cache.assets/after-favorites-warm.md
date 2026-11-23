Store state (median): enum storeMs 162.5, reload fetchMs 115.2.
Favorites launch, warm, after build 840ad31 (startup cache), merged into the bench branch, 1 discarded + 5 runs. Every run used the cache and ran one full fetch (the reload joined it).
At the cached frame, `photos: visible rows with photo` (seed photos on screen) is 0 against `visible rows flagged with photo` 6: Favorites' cached paint shows no seed photos.

| metric | median | min-max | runs |
|---|---|---|---|
| cache launch: accountsMs | 1.7 | 1.7-1.8 | 5 |
| cache launch: historyMs | 13.2 | 12.6-13.3 | 5 |
| cache launch: readMs | 3.3 | 3.1-3.7 | 5 |
| cache launch: refetchMs | 0.0 | 0.0-0.0 | 5 |
| cache launch: replayMs | 2.0 | 2.0-2.2 | 5 |
| cache launch: totalMs | 20.2 | 19.6-20.7 | 5 |
| count: cache launch used | 1.0 | 1.0-1.0 | 5 |
| count: full fetches | 1.0 | 1.0-1.0 | 5 |
| count: full fetches reused | 0.0 | 0.0-0.0 | 5 |
| count: list snapshots | 5.0 | 5.0-5.0 | 5 |
| count: list snapshots with rows | 5.0 | 5.0-5.0 | 5 |
| count: reloads | 1.0 | 1.0-1.0 | 5 |
| derived: app init -> favorites_list first loaded frame ms | 235.8 | 234.2-241.6 | 5 |
| derived: app init -> favorites_list first populated frame ms | 155.4 | 152.5-156.2 | 5 |
| derived: app init -> visible thumbnails ready ms | 157.0 | 154.2-157.9 | 5 |
| derived: app init -> visible thumbnails verified ms | 285.1 | 282.4-290.7 | 5 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 5 |
| enum: mapMs | 11.9 | 11.7-12.3 | 5 |
| enum: storeMs | 162.5 | 161.3-167.3 | 5 |
| enum: totalMs | 174.4 | 173.6-179.2 | 5 |
| list: all snapshots build+apply ms | 0.0 | 0.0-0.0 | 5 |
| list: first rows applyMs | 0.0 | 0.0-0.0 | 5 |
| list: first rows buildMs | 0.0 | 0.0-0.0 | 5 |
| list: rows | 43.0 | 43.0-43.0 | 5 |
| milestone: app_delegate_init (ms since process start) | 1098.5 | 1089.4-1102.6 | 5 |
| milestone: contacts_reload_finished (ms since process start) | 1324.3 | 1315.9-1335.4 | 5 |
| milestone: contacts_reload_started (ms since process start) | 1195.3 | 1186.8-1202.3 | 5 |
| milestone: did_finish_launching (ms since process start) | 1116.0 | 1107.1-1121.3 | 5 |
| milestone: favorites_list_first_loaded_frame (ms since process start) | 1332.7 | 1325.2-1343.6 | 5 |
| milestone: favorites_list_first_populated_frame (ms since process start) | 1251.0 | 1244.8-1258.8 | 5 |
| milestone: favorites_list_first_snapshot (ms since process start) | 1229.5 | 1222.1-1237.2 | 5 |
| milestone: scene_will_connect (ms since process start) | 1135.0 | 1118.9-1144.8 | 5 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 5 |
| photos: fullSize maxDecodeMs | 0.3 | 0.3-0.4 | 5 |
| photos: fullSize maxFetchMs | 3.3 | 3.0-3.8 | 5 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 5 |
| photos: fullSize medianDecodeMs | 0.1 | 0.1-0.1 | 5 |
| photos: fullSize medianFetchMs | 2.4 | 2.2-2.5 | 5 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 5 |
| photos: thumbnail maxDecodeMs | 1.5 | 1.4-1.6 | 5 |
| photos: thumbnail maxFetchMs | 13.4 | 13.4-13.7 | 5 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 5 |
| photos: thumbnail medianDecodeMs | 1.0 | 0.9-1.1 | 5 |
| photos: thumbnail medianFetchMs | 13.2 | 13.0-13.3 | 5 |
| photos: visible rows | 10.0 | 10.0-10.0 | 5 |
| photos: visible rows flagged with photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with live photo | 6.0 | 6.0-6.0 | 5 |
| photos: visible rows with photo | 0.0 | 0.0-0.0 | 5 |
| photos: visible thumbnails durationMs | 0.0 | 0.0-0.0 | 5 |
| photos: visible thumbnails from cache | 1.0 | 1.0-1.0 | 5 |
| photos: visible thumbnails ready (ms since process start) | 1252.7 | 1246.4-1260.4 | 5 |
| photos: visible thumbnails verified (ms since process start) | 1380.9 | 1374.5-1392.7 | 5 |
| reload: fetchMs | 115.2 | 114.5-119.2 | 5 |
| reload: indexMs | 4.1 | 3.9-4.2 | 5 |
| reload: projectionWalkMs | 7.0 | 6.8-7.1 | 5 |
| reload: provisionalMs | 1.4 | 1.4-1.5 | 5 |
| reload: publishMs | 1.2 | 1.1-1.2 | 5 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 5 |
| reload: sidecarProjectionMs | 7.0 | 6.9-7.2 | 5 |
| reload: totalMs | 128.9 | 128.3-133.0 | 5 |
