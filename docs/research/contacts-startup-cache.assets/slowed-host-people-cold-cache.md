People, cold, build B (cache); slowed host, interleaved with the other build. Logs: people-cold-B-1.log, people-cold-B-2.log, people-cold-B-3.log. See slowed-host-summary.md.

| metric | median | min-max | runs |
|---|---|---|---|
| cache launch: accountsMs | 6.9 | 6.8-253.0 | 3 |
| cache launch: historyMs | 34.3 | 31.4-534.4 | 3 |
| cache launch: readMs | 12.4 | 10.0-445.1 | 3 |
| cache launch: refetchMs | 0.0 | 0.0-0.0 | 3 |
| cache launch: replayMs | 5.1 | 4.8-273.4 | 3 |
| cache launch: totalMs | 59.2 | 53.4-1505.9 | 3 |
| count: cache launch used | 1.0 | 1.0-1.0 | 3 |
| count: first populated frame cached | 1.0 | 1.0-1.0 | 3 |
| count: full fetches | 1.0 | 1.0-1.0 | 3 |
| count: full fetches reused | 1.0 | 0.0-1.0 | 3 |
| count: list snapshots | 2.0 | 2.0-3.0 | 3 |
| count: list snapshots with rows | 2.0 | 2.0-2.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> contacts_list first loaded frame ms | 3947.9 | 1764.8-4967.0 | 3 |
| derived: app init -> contacts_list first populated frame ms | 2030.2 | 1648.8-2233.9 | 3 |
| derived: app init -> first populated frame ms | 2030.2 | 1648.8-2233.9 | 3 |
| derived: app init -> visible thumbnails ready ms | 2033.4 | 1652.6-2237.0 | 3 |
| derived: app init -> visible thumbnails verified ms | 4051.3 | 2171.9-5109.1 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 32.3 | 31.5-42.2 | 3 |
| enum: storeMs | 476.2 | 461.9-1151.1 | 3 |
| enum: totalMs | 508.5 | 493.4-1193.3 | 3 |
| list: all snapshots build+apply ms | 186.8 | 171.7-289.6 | 3 |
| list: first rows applyMs | 6.7 | 6.4-106.4 | 3 |
| list: first rows buildMs | 67.1 | 60.9-67.8 | 3 |
| list: rows | 2765.0 | 2765.0-2765.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 3075.9 | 2934.0-3084.5 | 3 |
| milestone: contacts_list_first_loaded_frame (ms since process start) | 6881.9 | 4840.7-8051.5 | 3 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 5114.7 | 4724.7-5167.9 | 3 |
| milestone: contacts_list_first_snapshot (ms since process start) | 4984.7 | 4604.5-5159.3 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 6880.9 | 4835.9-8047.2 | 3 |
| milestone: contacts_reload_started (ms since process start) | 4653.6 | 4324.1-4748.4 | 3 |
| milestone: did_finish_launching (ms since process start) | 3528.5 | 3357.3-3542.7 | 3 |
| milestone: scene_will_connect (ms since process start) | 3582.8 | 3411.7-3597.2 | 3 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 3 |
| photos: fullSize maxDecodeMs | 0.8 | 0.7-0.9 | 3 |
| photos: fullSize maxFetchMs | 439.3 | 410.7-1161.7 | 3 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 3 |
| photos: fullSize medianDecodeMs | 0.4 | 0.4-0.6 | 3 |
| photos: fullSize medianFetchMs | 10.4 | 8.7-10.8 | 3 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 3 |
| photos: thumbnail maxDecodeMs | 9.7 | 4.7-195.3 | 3 |
| photos: thumbnail maxFetchMs | 18.3 | 18.2-274.5 | 3 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 3 |
| photos: thumbnail medianDecodeMs | 2.6 | 2.2-6.4 | 3 |
| photos: thumbnail medianFetchMs | 15.6 | 15.4-143.8 | 3 |
| photos: visible rows | 9.0 | 9.0-9.0 | 3 |
| photos: visible rows flagged with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible rows with live photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 0.0 | 0.0-0.0 | 3 |
| photos: visible thumbnails from cache | 1.0 | 1.0-1.0 | 3 |
| photos: visible thumbnails ready (ms since process start) | 5117.9 | 4728.5-5171.0 | 3 |
| photos: visible thumbnails verified (ms since process start) | 6985.3 | 5247.8-8193.6 | 3 |
| reload: fetchMs | 354.1 | 49.7-1592.1 | 3 |
| reload: indexMs | 10.0 | 8.8-10.0 | 3 |
| reload: projectionWalkMs | 342.2 | 0.1-2810.3 | 3 |
| reload: provisionalMs | 4.4 | 3.0-505.9 | 3 |
| reload: publishMs | 118.8 | 104.9-122.2 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 342.4 | 0.2-2810.4 | 3 |
| reload: totalMs | 2227.0 | 511.4-3298.5 | 3 |
