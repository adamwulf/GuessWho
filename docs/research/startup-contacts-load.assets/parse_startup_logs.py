#!/usr/bin/env python3
"""Summarize startup benchmark logs saved by run_startup_bench.sh.

    python3 -I parse_startup_logs.py <run-log> [<run-log> ...]
    python3 -I parse_startup_logs.py --each-process <block-log> [...]

With `--each-process`, every launch in each file counts as a run (a log
saved once for a block of launches); otherwise each file is one run, its
last launch.

Prints one Markdown table: each metric's median and [min-max] across the
given runs. Metrics come from the app's own log lines:

* `startup milestone` (app.startup-load): ms since the process started.
* `full contact enumeration` (sync.contact-fetch): Contacts' own time vs. the
  CN -> Contact mapping inside the one full fetch.
* `contacts reload phases` (sync.contact-reload): the reload's phases.
* `bench list snapshot` (app.startup-bench): every People-list snapshot.
* `bench visible thumbnails ready` / `bench photo load` (app.startup-bench).
* `contact list cache launch` (sync.contact-list-cache): whether the launch
  used the cached list, and its phase times.
* `bench history experiment` (app.startup-bench, `--bench-history-experiments`):
  each change-history variant's times and counts.
"""
import re
import statistics
import sys

PAIR = re.compile(r'(\w+)=("(?:[^"\\]|\\.)*"|\S+)')


def parse_line(line):
    if " msg=" not in line:
        return None
    fields = {}
    for key, value in PAIR.findall(line):
        if value.startswith('"'):
            value = value[1:-1]
        fields[key] = value
    return fields


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


PROCESS = re.compile(r"GuessWho\[(\d+):")


def process_lines(path):
    """Each GuessWho process's lines in the file, in the order they appear."""
    by_pid = {}
    order = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            match = PROCESS.search(raw)
            if not match:
                continue
            pid = match.group(1)
            if pid not in by_pid:
                by_pid[pid] = []
                order.append(pid)
            by_pid[pid].append(raw)
    return [by_pid[pid] for pid in order]


def last_process_lines(path):
    """The lines of the last GuessWho process in the file, so a saved log
    whose time window overlaps the previous launch still yields one run."""
    processes = process_lines(path)
    return processes[-1] if processes else []


def parse_run(lines):
    metrics = {}
    counts = {"full fetches": 0, "full fetches reused": 0, "reloads": 0, "list snapshots": 0,
              "list snapshots with rows": 0}
    snapshot_ms = 0.0
    first_reload_seen = False
    for fields in filter(None, map(parse_line, lines)):
        msg = fields.get("msg")
        if msg == "startup milestone":
            name = fields.get("milestone")
            metrics.setdefault(f"milestone: {name} (ms since process start)",
                               number(fields.get("sinceProcessStartMs")))
            if name and name.endswith("_first_populated_frame") and "cached" in fields:
                # Builds with the startup cache: whether that frame showed
                # the cached rows.
                metrics.setdefault("count: first populated frame cached",
                                   1 if fields.get("cached") == "true" else 0)
        elif msg == "full contact fetch started":
            counts["full fetches"] += 1
        elif msg == "full contact fetch reused":
            counts["full fetches reused"] += 1
        elif msg == "contact list cache launch" and "count: cache launch used" not in metrics:
            # Builds with the startup cache: the launch's outcome and phases.
            metrics["count: cache launch used"] = 1 if fields.get("outcome") == "used" else 0
            for key, value in fields.items():
                if key.endswith("Ms") and number(value) is not None:
                    metrics[f"cache launch: {key}"] = number(value)
        elif msg == "full contact enumeration" and "enum: totalMs" not in metrics:
            for key in ("contacts", "totalMs", "storeMs", "mapMs"):
                metrics[f"enum: {key}"] = number(fields.get(key))
        elif msg == "contacts reload phases":
            counts["reloads"] += 1
            if not first_reload_seen:
                first_reload_seen = True
                for key in ("fetchMs", "indexMs", "repairTimestampsMs", "sidecarProjectionMs",
                            "projectionWalkMs", "provisionalMs", "publishMs", "totalMs"):
                    if key in fields:
                        metrics[f"reload: {key}"] = number(fields.get(key))
        elif msg == "bench list snapshot":
            counts["list snapshots"] += 1
            rows = number(fields.get("rows")) or 0
            build = number(fields.get("buildMs")) or 0
            apply_ms = number(fields.get("applyMs")) or 0
            snapshot_ms += build + apply_ms
            if rows > 0:
                counts["list snapshots with rows"] += 1
                if "list: first rows buildMs" not in metrics:
                    metrics["list: first rows buildMs"] = build
                    metrics["list: first rows applyMs"] = apply_ms
                    metrics["list: rows"] = rows
        elif msg == "bench visible thumbnails ready":
            metrics["photos: visible thumbnails durationMs"] = number(fields.get("durationMs"))
            metrics["photos: visible thumbnails ready (ms since process start)"] = number(
                fields.get("sinceProcessStartMs"))
            metrics["photos: visible rows"] = number(fields.get("visibleRows"))
            metrics["photos: visible rows with photo"] = number(fields.get("withPhoto"))
            if "rowsFlaggedWithPhoto" in fields:
                # Builds with the startup cache: visible rows whose contact
                # has a photo, against which `withPhoto` (seeds on screen)
                # is compared at the cached frame.
                metrics["photos: visible rows flagged with photo"] = number(fields.get("rowsFlaggedWithPhoto"))
            if "fromCache" in fields:
                metrics["photos: visible thumbnails from cache"] = 1 if fields.get("fromCache") == "true" else 0
        elif msg == "bench visible thumbnails verified":
            # Builds with the startup cache: the rows' live thumbnails, after
            # the seeds the cached paint showed.
            metrics["photos: visible thumbnails verified (ms since process start)"] = number(
                fields.get("sinceProcessStartMs"))
            metrics["photos: visible rows with live photo"] = number(fields.get("withPhoto"))
        elif msg == "bench fetch experiment":
            variant = fields.get("variant")
            metrics[f"fetch experiment: {variant} medianMs"] = number(fields.get("medianMs"))
            metrics[f"fetch experiment: {variant} contacts"] = number(fields.get("contacts"))
        elif msg == "bench history experiment":
            variant = fields.get("variant")
            for key in ("medianMs", "minMs", "firstMs", "events", "updates", "drops", "contacts", "saved"):
                if key in fields:
                    metrics[f"history experiment: {variant} {key}"] = number(fields.get(key))
        elif msg == "bench photo load":
            kind = fields.get("kind")
            for key in ("medianFetchMs", "maxFetchMs", "medianDecodeMs", "maxDecodeMs",
                        "medianBytes", "maxBytes"):
                metrics[f"photos: {kind} {key}"] = number(fields.get(key))
    for key, value in counts.items():
        metrics[f"count: {key}"] = value
    metrics["list: all snapshots build+apply ms"] = snapshot_ms
    # App-attributable times: from the app's first code (AppDelegate.init),
    # which excludes the simulator's dyld_sim launch-closure work before it.
    init = metrics.get("milestone: app_delegate_init (ms since process start)")
    frame = metrics.get("milestone: contacts_list_first_populated_frame (ms since process start)")
    thumbs = metrics.get("photos: visible thumbnails ready (ms since process start)")
    if init is not None and frame is not None:
        metrics["derived: app init -> first populated frame ms"] = frame - init
    if init is not None and thumbs is not None:
        metrics["derived: app init -> visible thumbnails ready ms"] = thumbs - init
    # Per list (--bench-tab): People's milestones are contacts_list_*, the
    # others favorites_list_* and organizations_list_*.
    for name in ("contacts_list", "favorites_list", "organizations_list"):
        listed = metrics.get(f"milestone: {name}_first_populated_frame (ms since process start)")
        if init is not None and listed is not None:
            metrics[f"derived: app init -> {name} first populated frame ms"] = listed - init
        # Builds with the startup cache: the first rows from the full fetch
        # (the populated frame above is then the cached rows).
        loaded = metrics.get(f"milestone: {name}_first_loaded_frame (ms since process start)")
        if init is not None and loaded is not None:
            metrics[f"derived: app init -> {name} first loaded frame ms"] = loaded - init
    verified = metrics.get("photos: visible thumbnails verified (ms since process start)")
    if init is not None and verified is not None:
        metrics["derived: app init -> visible thumbnails verified ms"] = verified - init
    return metrics


def main(args):
    # `--each-process`: every GuessWho process in each file is a run (one
    # saved log per block of launches); otherwise the last process per file.
    if args and args[0] == "--each-process":
        runs = [parse_run(lines) for path in args[1:] for lines in process_lines(path)]
    else:
        runs = [parse_run(last_process_lines(path)) for path in args]
    keys = []
    for run in runs:
        for key in run:
            if key not in keys:
                keys.append(key)
    print(f"| metric | median | min-max | runs |")
    print("|---|---|---|---|")
    for key in sorted(keys):
        values = [run[key] for run in runs if run.get(key) is not None]
        if not values:
            continue
        print(f"| {key} | {statistics.median(values):.1f} | {min(values):.1f}-{max(values):.1f} | {len(values)} |")


if __name__ == "__main__":
    main(sys.argv[1:])
