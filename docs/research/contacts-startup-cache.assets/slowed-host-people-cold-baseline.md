People, cold, build A (baseline); slowed host, interleaved with the other build. Logs: people-cold-A-1.log, people-cold-A-2.log, people-cold-A-3.log. See slowed-host-summary.md.

| metric | median | min-max | runs |
|---|---|---|---|
| count: full fetches | 2.0 | 1.0-2.0 | 3 |
| count: full fetches reused | 0.0 | 0.0-0.0 | 3 |
| count: list snapshots | 2.0 | 2.0-2.0 | 3 |
| count: list snapshots with rows | 1.0 | 1.0-1.0 | 3 |
| count: reloads | 1.0 | 1.0-1.0 | 3 |
| derived: app init -> contacts_list first populated frame ms | 3318.9 | 1770.1-4857.4 | 3 |
| derived: app init -> first populated frame ms | 3318.9 | 1770.1-4857.4 | 3 |
| derived: app init -> visible thumbnails ready ms | 3452.2 | 1926.4-5006.9 | 3 |
| enum: contacts | 3006.0 | 3006.0-3006.0 | 3 |
| enum: mapMs | 33.8 | 26.7-34.3 | 3 |
| enum: storeMs | 437.9 | 393.4-2252.9 | 3 |
| enum: totalMs | 464.7 | 427.2-2287.2 | 3 |
| list: all snapshots build+apply ms | 136.4 | 132.1-164.2 | 3 |
| list: first rows applyMs | 55.5 | 48.0-57.1 | 3 |
| list: first rows buildMs | 80.3 | 74.2-81.9 | 3 |
| list: rows | 2765.0 | 2765.0-2765.0 | 3 |
| milestone: app_delegate_init (ms since process start) | 3048.5 | 2865.4-3244.4 | 3 |
| milestone: contacts_list_first_populated_frame (ms since process start) | 6184.3 | 5014.5-7905.9 | 3 |
| milestone: contacts_list_first_snapshot (ms since process start) | 6171.7 | 5003.4-7893.5 | 3 |
| milestone: contacts_reload_finished (ms since process start) | 6172.3 | 5003.8-7894.0 | 3 |
| milestone: contacts_reload_started (ms since process start) | 4446.3 | 4131.8-4461.3 | 3 |
| milestone: did_finish_launching (ms since process start) | 3462.1 | 3263.4-3726.8 | 3 |
| milestone: scene_will_connect (ms since process start) | 3521.5 | 3317.1-3785.6 | 3 |
| photos: fullSize maxBytes | 28966.0 | 28966.0-28966.0 | 3 |
| photos: fullSize maxDecodeMs | 1.4 | 1.1-1.4 | 3 |
| photos: fullSize maxFetchMs | 486.0 | 400.4-551.1 | 3 |
| photos: fullSize medianBytes | 9417.0 | 9417.0-9417.0 | 3 |
| photos: fullSize medianDecodeMs | 0.5 | 0.4-0.6 | 3 |
| photos: fullSize medianFetchMs | 12.4 | 10.1-16.5 | 3 |
| photos: thumbnail maxBytes | 8914.0 | 8914.0-8914.0 | 3 |
| photos: thumbnail maxDecodeMs | 4.0 | 3.9-4.4 | 3 |
| photos: thumbnail maxFetchMs | 20.8 | 17.6-25.0 | 3 |
| photos: thumbnail medianBytes | 7408.0 | 7408.0-7408.0 | 3 |
| photos: thumbnail medianDecodeMs | 2.6 | 2.2-3.1 | 3 |
| photos: thumbnail medianFetchMs | 15.3 | 15.2-16.2 | 3 |
| photos: visible rows | 9.0 | 9.0-9.0 | 3 |
| photos: visible rows with photo | 6.0 | 6.0-6.0 | 3 |
| photos: visible thumbnails durationMs | 114.6 | 99.9-121.1 | 3 |
| photos: visible thumbnails ready (ms since process start) | 6317.6 | 5170.8-8055.4 | 3 |
| reload: fetchMs | 1567.8 | 414.3-3613.8 | 3 |
| reload: indexMs | 9.2 | 9.2-10.4 | 3 |
| reload: projectionWalkMs | 0.1 | 0.0-0.9 | 3 |
| reload: publishMs | 133.6 | 132.4-138.0 | 3 |
| reload: repairTimestampsMs | 0.0 | 0.0-0.0 | 3 |
| reload: sidecarProjectionMs | 0.2 | 0.2-1.0 | 3 |
| reload: totalMs | 1710.7 | 557.3-3762.0 | 3 |
