#!/usr/bin/env python3
"""Paired A / F / C summary of the concurrent-proof interleaved runs.

    python3 -I concurrent_pairs.py <parse_startup_logs.py> <log-dir> [<out-dir>]

With <out-dir>, writes concurrent-summary.md (keeping its hand-written
header) and the per-mode parser tables (concurrent-<tab>-<warm|cold>-<A|F|C>.md)
there instead of printing the summary.

The three modes:

* A: the baseline build (no list cache);
* F: the fix build launched with `--bench-no-list-cache` (the fetch changes,
  no cache);
* C: the same fix build with its list cache.

The log directory holds:

* warm: `<tab>-warm-<A|F|C>-block<1|2>.log`, one log per block of 3 measured
  launches (each block's discarded first launch is not in it), run in the
  order A1, F1, C1, A2, F2, C2 per tab;
* cold: `<tab>-cold-<A|F|C>-<cycle>.log`, one launch per log, a reboot before
  each, run in the order A, F, C three times; a file with FAILED in its name
  is counted but not measured;
* `host-top.log`: `top -l 0 -n 0 -s 15` output for the whole run.

Pairs: each F and each C block or launch against the A just before it (same
block number or cycle), and C against F in the same cycle. A pair is flagged
when its mapMs ratio is above 1.5x or below 1/1.5 (CPU load) or its storeMs
ratio is above 2x or below 1/2 (a Contacts store stall).
"""
import contextlib
import datetime
import importlib.util
import io
import os
import re
import statistics
import sys

TABS = [("favorites", "Favorites", "favorites_list"),
        ("people", "People", "contacts_list"),
        ("organizations", "Organizations", "organizations_list")]
MODES = [("A", "baseline"), ("F", "fix only (--bench-no-list-cache)"), ("C", "fix + cache")]
# C vs F (same build, cache on vs off) is the cleanest cache effect; F vs A is
# the fetch fix alone; C vs A is both.
COMPARISONS = [("C", "F"), ("F", "A"), ("C", "A")]
STAMP = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)")
MAP_FLAG = 1.5
STORE_FLAG = 2.0
CACHE_KEYS = ("readMs", "accountsMs", "historyMs", "refetchMs", "replayMs", "totalMs")
GENERATED_MARKER = "## Paired differences (the main result)"


def load_parser(path):
    spec = importlib.util.spec_from_file_location("parse_startup_logs", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def parse_time(text):
    return datetime.datetime.strptime(text, "%Y-%m-%d %H:%M:%S")


def launch(parser, lines, list_name, mode):
    m = parser.parse_run(lines)
    first = STAMP.match(lines[0]) if lines else None
    last = STAMP.match(lines[-1]) if lines else None
    outcome = None
    for fields in filter(None, map(parser.parse_line, lines)):
        if fields.get("msg") == "contact list cache launch":
            outcome = fields.get("outcome")
            break
    frame = m.get(f"derived: app init -> {list_name} first populated frame ms")
    loaded = m.get(f"derived: app init -> {list_name} first loaded frame ms")
    cached = m.get("count: first populated frame cached")
    # Full data: the first frame of rows from the full fetch. A and F always
    # show fetched rows first; C shows them at its first loaded frame (the
    # same frame as the populated one when the cached paint lost the race).
    full = frame
    if mode == "C":
        full = loaded if loaded is not None else (frame if cached == 0 else None)
    return {
        "start": parse_time(first.group(1)) if first else None,
        "end": parse_time(last.group(1)) if last else None,
        "time": first.group(1)[11:] if first else "?",
        "frame": frame,
        "loaded": loaded,
        "full": full,
        "thumbs": m.get("derived: app init -> visible thumbnails ready ms"),
        "init": m.get("milestone: app_delegate_init (ms since process start)"),
        "map": m.get("enum: mapMs"),
        "store": m.get("enum: storeMs"),
        "fetches": m.get("count: full fetches"),
        "reused": m.get("count: full fetches reused"),
        "cached": cached,
        "withPhoto": m.get("photos: visible rows with photo"),
        "flagged": m.get("photos: visible rows flagged with photo"),
        "visible": m.get("photos: visible rows"),
        "outcome": outcome,
        "cache": {key: m.get(f"cache launch: {key}") for key in CACHE_KEYS},
    }


def values(runs, key):
    return [run[key] for run in runs if run.get(key) is not None]


def median(runs, key):
    found = values(runs, key)
    return statistics.median(found) if found else None


def fmt(value, digits=0):
    return "—" if value is None else f"{value:,.{digits}f}"


def summary(found, digits=0):
    if not found:
        return "—"
    return (f"{fmt(statistics.median(found), digits)} [{fmt(min(found), digits)}-{fmt(max(found), digits)}] "
            f"n={len(found)}")


def ratio(b, a):
    return None if a in (None, 0) or b is None else b / a


def diff(b, a):
    return None if a is None or b is None else b - a


def pct(b, a):
    """Percent change from a to b: (b - a) / a x 100."""
    return None if a in (None, 0) or b is None else (b - a) / a * 100


def fmt_pct(value):
    return "—" if value is None else f"{value:+.1f}%"


def load_flags(x, y):
    """Why a pair is flagged: its CPU-load proxy (mapMs) or store time (storeMs)
    moved too much between the two sides."""
    flags = []
    r = ratio(x["map"], y["map"])
    if r is not None and (r > MAP_FLAG or r < 1 / MAP_FLAG):
        flags.append(f"mapMs {r:.2f}x")
    r = ratio(x["store"], y["store"])
    if r is not None and (r > STORE_FLAG or r < 1 / STORE_FLAG):
        flags.append(f"storeMs {r:.2f}x")
    return flags


# --- host load (top -l 0 -n 0 -s 15) ---------------------------------------

TOP_TIME = re.compile(r"^(\d{4})/(\d\d)/(\d\d) (\d\d:\d\d:\d\d)")
TOP_LOAD = re.compile(r"^Load Avg: ([\d.]+), ([\d.]+), ([\d.]+)")
TOP_CPU = re.compile(r"^CPU usage: .*?([\d.]+)% idle")
TOP_MEM = re.compile(r"^PhysMem: .*?(\d+)([MG]) unused")


def host_samples(path):
    """(time, 1-min load, CPU idle %, unused MB) per top sample; the first
    sample's CPU figure is since boot, so it is dropped."""
    samples, current = [], None
    if not os.path.exists(path):
        return samples
    with open(path, encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            line = raw.strip()
            match = TOP_TIME.match(line)
            if match:
                current = {"time": parse_time(f"{match.group(1)}-{match.group(2)}-{match.group(3)} {match.group(4)}")}
                samples.append(current)
                continue
            if current is None:
                continue
            if (match := TOP_LOAD.match(line)):
                current["load"] = float(match.group(1))
            elif (match := TOP_CPU.match(line)):
                current["idle"] = float(match.group(1))
            elif (match := TOP_MEM.match(line)):
                amount = float(match.group(1))
                current["unused"] = amount * 1024 if match.group(2) == "G" else amount
    return samples[1:]


def host_cell(samples, start, end):
    """The host samples taken while a launch or block ran (the nearest one
    before it when none fell inside): median 1-min load / CPU idle / free MB."""
    if not samples or start is None:
        return "—"
    end = end or start
    inside = [s for s in samples if start - datetime.timedelta(seconds=15) <= s["time"] <= end]
    if not inside:
        before = [s for s in samples if s["time"] <= start]
        inside = before[-1:] if before else samples[:1]
    load = statistics.median([s["load"] for s in inside if "load" in s] or [0])
    idle = statistics.median([s["idle"] for s in inside if "idle" in s] or [0])
    unused = statistics.median([s["unused"] for s in inside if "unused" in s] or [0])
    return f"{load:.0f} / {idle:.0f}% / {unused:,.0f}"


# --- runs -------------------------------------------------------------------

def warm_blocks(parser, log_dir, tab, list_name):
    blocks = {}
    for mode, _ in MODES:
        for n in (1, 2):
            path = os.path.join(log_dir, f"{tab}-warm-{mode}-block{n}.log")
            blocks[(mode, n)] = ([launch(parser, lines, list_name, mode) for lines in parser.process_lines(path)]
                                 if os.path.exists(path) else [])
    return blocks


def cold_launches(parser, log_dir, tab, list_name):
    runs, failed = {}, []
    for name in sorted(os.listdir(log_dir)):
        match = re.match(rf"{tab}-cold-([AFC])-(\d+)(.*)\.log$", name)
        if not match:
            continue
        if "FAILED" in match.group(3):
            failed.append(name)
            continue
        mode, cycle = match.group(1), int(match.group(2))
        run = launch(parser, parser.last_process_lines(os.path.join(log_dir, name)), list_name, mode)
        run["name"] = f"{mode}{cycle}"
        runs[(mode, cycle)] = run
    return runs, failed


def block_median(runs):
    """A warm block as one run: each metric's median over its launches."""
    merged = {key: median(runs, key) for key in
              ("frame", "loaded", "full", "thumbs", "init", "map", "store", "fetches")}
    merged["start"] = runs[0]["start"] if runs else None
    merged["end"] = runs[-1]["end"] if runs else None
    return merged


METRICS = (("frame", "first rows (first populated frame)"),
           ("thumbs", "photos ready (visible thumbnails ready)"),
           ("full", "full data (A/F: first populated frame; C: first loaded frame)"))


def pair_rows(pairs):
    """Per-pair rows plus, per metric, the list of (percent change, flagged)."""
    rows, out = [], {key: [] for key, _ in METRICS}
    for x, y, x_name, y_name in pairs:
        flags = load_flags(x, y)
        cells = [f"{y_name} -> {x_name}"]
        for key, _ in METRICS:
            d, p = diff(x[key], y[key]), pct(x[key], y[key])
            if p is not None:
                out[key].append((p, bool(flags)))
            cells += [fmt(y[key]), fmt(x[key]), fmt(d), fmt_pct(p)]
        cells += [f"{fmt(y['map'], 1)} / {fmt(x['map'], 1)}", f"{fmt(y['store'])} / {fmt(x['store'])}",
                  "FLAG " + ", ".join(flags) if flags else ""]
        rows.append("| " + " | ".join(cells) + " |")
    return rows, out


def pair_header(x, y):
    return (f"| pair | {y} first rows | {x} first rows | {x}-{y} ms | % | {y} photos | {x} photos | {x}-{y} ms | % "
            f"| {y} full data | {x} full data | {x}-{y} ms | % | mapMs {y} / {x} | storeMs {y} / {x} | flag |\n"
            "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")


def median_pct(found):
    return fmt_pct(statistics.median(found)) if found else "—"


def warm_pairs(blocks, x, y):
    return [(block_median(blocks[(x, n)]), block_median(blocks[(y, n)]), f"{x}{n}", f"{y}{n}")
            for n in (1, 2) if blocks[(x, n)] and blocks[(y, n)]]


def cold_pairs(runs, x, y):
    return [(runs[(x, c)], runs[(y, c)], f"{x}{c}", f"{y}{c}")
            for c in sorted({cycle for _, cycle in runs}) if (x, c) in runs and (y, c) in runs]


def cached_shown(c_runs):
    """Per C launch that painted cached rows: how long they showed before the
    full data (first loaded frame minus first populated frame)."""
    return [run["loaded"] - run["frame"] for run in c_runs
            if run["cached"] == 1 and run["loaded"] is not None and run["frame"] is not None]


def overall_table(by_mode):
    lines = ["| metric | A (baseline) | F (fix only) | C (fix + cache) |", "|---|---|---|---|"]
    rows = (("frame", "first rows: app init -> first populated frame", 0),
            ("thumbs", "photos ready: app init -> visible thumbnails ready", 0),
            ("full", "full data: app init -> first fetched rows", 0),
            ("fetches", "full fetches per launch", 0),
            ("init", "app_delegate_init (ms since process start)", 0),
            ("store", "storeMs (first enumeration)", 0),
            ("map", "mapMs (first enumeration)", 1))
    for key, label, digits in rows:
        lines.append(f"| {label} | " + " | ".join(summary(values(by_mode[mode], key), digits)
                                                    for mode, _ in MODES) + " |")
    cells = []
    for mode, _ in MODES:
        found = values(by_mode[mode], "cached")
        cells.append(f"{int(sum(found))} of {len(found)}" if found else "—")
    lines.append("| first populated frame cached=true | " + " | ".join(cells) + " |")
    cells = []
    for mode, _ in MODES:
        runs = by_mode[mode]
        with_photo, flagged = values(runs, "withPhoto"), values(runs, "flagged")
        cells.append(f"{summary(with_photo)} / {summary(flagged)}" if with_photo else "—")
    lines.append("| photos ready: rows with photo (withPhoto) / rows flagged with photo | " + " | ".join(cells) + " |")
    outcomes = {}
    for run in by_mode["C"]:
        outcomes[run["outcome"]] = outcomes.get(run["outcome"], 0) + 1
    lines.append("| C cache launch outcome | | | " +
                 ", ".join(f"{key}: {count}" for key, count in sorted(outcomes.items(), key=str)) + " |")
    return lines


def cache_line(c_runs):
    cells = []
    for key in CACHE_KEYS:
        found = [run["cache"][key] for run in c_runs if run["cache"].get(key) is not None]
        cells.append(f"{key} {summary(found, 1)}")
    return "; ".join(cells)


def cached_shown_line(c_runs):
    shown = cached_shown(c_runs)
    painted = sum(1 for run in c_runs if run["cached"] == 1)
    if not shown:
        return f"— ({painted} of {len(c_runs)} launches painted cached rows)"
    return (f"{summary(shown)} ({painted} of {len(c_runs)} launches painted cached rows); "
            f"per launch: {', '.join(fmt(value) for value in shown)}")


def write_tables(parser, log_dir, out_dir):
    """The per-mode parser tables, one file per tab, mode (warm/cold) and A/F/C."""
    for tab, title, _ in TABS:
        for mode, label in MODES:
            warm = [os.path.join(log_dir, f"{tab}-warm-{mode}-block{n}.log") for n in (1, 2)]
            cold = sorted(os.path.join(log_dir, name) for name in os.listdir(log_dir)
                          if re.match(rf"{tab}-cold-{mode}-\d+\.log$", name))
            for kind, args in (("warm", ["--each-process"] + warm), ("cold", cold)):
                buffer = io.StringIO()
                with contextlib.redirect_stdout(buffer):
                    parser.main(args)
                name = f"concurrent-{tab}-{kind}-{mode}.md"
                logs = ", ".join(os.path.basename(path) for path in args if path.endswith(".log"))
                with open(os.path.join(out_dir, name), "w", encoding="utf-8") as handle:
                    handle.write(f"{title}, {kind}, {mode} ({label}); slowed host, interleaved with the other "
                                 "two modes. "
                                 f"Logs: {logs}. See concurrent-summary.md.\n\n")
                    handle.write(buffer.getvalue())


def main(parser_path, log_dir, out_dir=None):
    parser = load_parser(parser_path)
    if not out_dir:
        render(parser, log_dir)
        return
    write_tables(parser, log_dir, out_dir)
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        render(parser, log_dir)
    path = os.path.join(out_dir, "concurrent-summary.md")
    # Keep the hand-written header (everything before the generated part).
    header = ""
    if os.path.exists(path):
        with open(path, encoding="utf-8") as handle:
            existing = handle.read()
        marker = existing.find(GENERATED_MARKER)
        if marker > 0:
            header = existing[:marker]
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(header + buffer.getvalue())


def render(parser, log_dir):
    samples = host_samples(os.path.join(log_dir, "host-top.log"))
    tabs = []
    for tab, title, list_name in TABS:
        blocks = warm_blocks(parser, log_dir, tab, list_name)
        runs, failed = cold_launches(parser, log_dir, tab, list_name)
        tabs.append((title, blocks, runs, failed))

    print(f"{GENERATED_MARKER}\n")
    print("Median of the per-pair percent change, (X - Y) / Y x 100, in time after app init: negative is "
          "faster. C vs F (same build, cache on vs off) is the cache's own effect; F vs A is the fetch fix "
          "alone; C vs A is both. Warm pairs compare block medians (2 pairs per comparison); cold pairs "
          "compare launches in the same cycle (3 pairs). A pair is flagged when its mapMs ratio is above "
          f"{MAP_FLAG}x or below 1/{MAP_FLAG} (CPU load moved) or its storeMs ratio above {STORE_FLAG:.0f}x or "
          f"below 1/{STORE_FLAG:.0f} (a Contacts store stall). Raw ms are in the per-tab tables below.\n")
    headline = []
    for title, blocks, runs, _ in tabs:
        for x, y in COMPARISONS:
            for kind in ("warm", "cold"):
                pairs = warm_pairs(blocks, x, y) if kind == "warm" else cold_pairs(runs, x, y)
                rows, out = pair_rows(pairs)
                headline.append((title, kind, x, y, rows, out))
    for subset, label in (("all", "all pairs"), ("unflagged", "unflagged pairs only")):
        print(f"### Median paired % change, {label}\n")
        print("| tab | comparison | mode | pairs | first rows | photos ready | full data | flagged |")
        print("|---|---|---|---|---|---|---|---|")
        for title, kind, x, y, rows, out in headline:
            cells = [title, f"{x} vs {y}", kind]
            used = None
            for key, _ in METRICS:
                found = [p for p, flagged in out[key] if subset == "all" or not flagged]
                used = len(found) if used is None else max(used, len(found))
                cells.append(median_pct(found))
            cells.insert(3, str(used or 0))
            cells.append(str(sum(1 for row in rows if "FLAG" in row)))
            print("| " + " | ".join(cells) + " |")
        print()

    print("## How long C's cached rows showed before full data (detail, ms)\n")
    print("Per C launch whose first populated frame was the cached rows: first loaded frame minus first "
          "populated frame, ms.\n")
    print("| tab | mode | cached rows shown |")
    print("|---|---|---|")
    for title, blocks, runs, _ in tabs:
        c_warm = blocks[("C", 1)] + blocks[("C", 2)]
        c_cold = [run for (mode, _), run in sorted(runs.items()) if mode == "C"]
        print(f"| {title} | warm | {cached_shown_line(c_warm)} |")
        print(f"| {title} | cold | {cached_shown_line(c_cold)} |")

    for title, blocks, runs, failed in tabs:
        print(f"\n## {title}\n")
        warm_by_mode = {mode: blocks[(mode, 1)] + blocks[(mode, 2)] for mode, _ in MODES}
        cold_by_mode = {mode: [run for (m, _), run in sorted(runs.items()) if m == mode] for mode, _ in MODES}
        for kind, by_mode in (("Warm", warm_by_mode), ("Cold", cold_by_mode)):
            per = "6 launches per mode: 2 blocks of 3" if kind == "Warm" else "3 launches per mode, a reboot before each"
            print(f"### {kind}, per mode ({per}); median [min-max] n, ms\n")
            print("\n".join(overall_table(by_mode)))
            print(f"\nC cache launch line: {cache_line(by_mode['C'])}\n")
            if kind == "Cold" and failed:
                print(f"Not measured: {', '.join(failed)} (see the notes).\n")
            for x, y in COMPARISONS:
                pairs = warm_pairs(blocks, x, y) if kind == "Warm" else cold_pairs(runs, x, y)
                rows, _ = pair_rows(pairs)
                what = "block medians" if kind == "Warm" else "launches"
                print(f"#### {kind}, {x} vs {y} ({what})\n")
                print(pair_header(x, y))
                print("\n".join(rows) if rows else "| (no pairs) |")
                print()
        print("### Warm, load proxy per block\n")
        print("Host: median of the `top` samples during the block: 1-min load average / CPU idle / unused MB.\n")
        print("| block | first launch | n | app_delegate_init | mapMs | storeMs | full fetches | first rows | photos ready | full data | host |")
        print("|---|---|---|---|---|---|---|---|---|---|---|")
        for n in (1, 2):
            for mode, _ in MODES:
                block = blocks[(mode, n)]
                merged = block_median(block)
                print(f"| {mode}{n} | {block[0]['time'] if block else '?'} | {len(block)} | "
                      f"{fmt(merged['init'])} | {fmt(merged['map'], 1)} | {fmt(merged['store'])} | "
                      f"{fmt(merged['fetches'])} | {fmt(merged['frame'])} | {fmt(merged['thumbs'])} | "
                      f"{fmt(merged['full'])} | {host_cell(samples, merged['start'], merged['end'])} |")
        print("\n### Cold, load proxy per launch\n")
        print("| launch | time | app_delegate_init | mapMs | storeMs | full fetches | first rows | cached | photos ready | full data | cache outcome | host |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|")
        for run in sorted(runs.values(), key=lambda run: run["start"] or datetime.datetime.min):
            cached = "" if run["cached"] is None else ("true" if run["cached"] else "false")
            print(f"| {run['name']} | {run['time']} | {fmt(run['init'])} | {fmt(run['map'], 1)} | "
                  f"{fmt(run['store'])} | {fmt(run['fetches'])} | {fmt(run['frame'])} | {cached} | "
                  f"{fmt(run['thumbs'])} | {fmt(run['full'])} | {run['outcome'] or ''} | "
                  f"{host_cell(samples, run['start'], run['end'])} |")


if __name__ == "__main__":
    main(*sys.argv[1:4])
