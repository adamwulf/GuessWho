#!/usr/bin/env python3
"""Paired A/B summary of the slowed-host interleaved runs.

    python3 -I slowed_host_pairs.py <parse_startup_logs.py> <log-dir> [<out-dir>]

With <out-dir>, writes slowed-host-summary.md and the per-build parser
tables (slowed-host-<tab>-<warm|cold>-<baseline|cache>.md) there instead of
printing the summary.

A is the baseline build, B the startup-cache build. The log directory holds:

* warm: `<tab>-warm-<A|B>-block<1|2>.log`, one log per block of 3 launches,
  run in the order A1, B1, A2, B2 per tab;
* cold: `<tab>-cold-<A|B>-<n>.log`, one launch per log, alternating A and B;
  a file with FAILED in its name is counted but not measured.

Prints Markdown: overall medians and B/A; paired differences (warm: each B
block against the A block just before it; cold: each B launch against the
nearest unpaired valid A launch, before it if there is one, else after it);
a load proxy (app_delegate_init and mapMs) per warm block and per cold
launch; block-to-block drift per build; and B's cache launch line.
"""
import contextlib
import importlib.util
import io
import os
import re
import statistics
import sys

TABS = [("favorites", "Favorites", "favorites_list"),
        ("people", "People", "contacts_list"),
        ("organizations", "Organizations", "organizations_list")]
STAMP = re.compile(r"^\d{4}-\d\d-\d\d (\d\d:\d\d:\d\d)")
LOAD_FLAG = 1.5


def load_parser(path):
    spec = importlib.util.spec_from_file_location("parse_startup_logs", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def launch(parser, lines, list_name):
    m = parser.parse_run(lines)
    first = STAMP.match(lines[0]) if lines else None
    return {
        "time": first.group(1) if first else "?",
        "frame": m.get(f"derived: app init -> {list_name} first populated frame ms"),
        "loaded": m.get(f"derived: app init -> {list_name} first loaded frame ms"),
        "thumbs": m.get("derived: app init -> visible thumbnails ready ms"),
        "verified": m.get("derived: app init -> visible thumbnails verified ms"),
        "init": m.get("milestone: app_delegate_init (ms since process start)"),
        "map": m.get("enum: mapMs"),
        "store": m.get("enum: storeMs"),
        "fetches": m.get("count: full fetches"),
        "cached": m.get("count: first populated frame cached"),
        "withPhoto": m.get("photos: visible rows with photo"),
        "flagged": m.get("photos: visible rows flagged with photo"),
        "cacheUsed": m.get("count: cache launch used"),
        "cache": {key: m.get(f"cache launch: {key}")
                  for key in ("readMs", "accountsMs", "historyMs", "replayMs", "totalMs")},
    }


def values(runs, key):
    return [run[key] for run in runs if run.get(key) is not None]


def median(runs, key):
    found = values(runs, key)
    return statistics.median(found) if found else None


def fmt(value, digits=0):
    return "—" if value is None else f"{value:,.{digits}f}"


def summary(runs, key):
    found = values(runs, key)
    if not found:
        return "—"
    return f"{fmt(statistics.median(found))} [{fmt(min(found))}-{fmt(max(found))}] n={len(found)}"


def ratio(b, a):
    return None if a in (None, 0) or b is None else b / a


def diff(b, a):
    return None if a is None or b is None else b - a


def load_change(b_map, a_map):
    r = ratio(b_map, a_map)
    if r is None:
        return "?"
    return f"{r:.2f}" + (" FLAG" if r > LOAD_FLAG or r < 1 / LOAD_FLAG else "")


def warm_blocks(parser, log_dir, tab, list_name):
    blocks = {}
    for build in ("A", "B"):
        for n in (1, 2):
            path = os.path.join(log_dir, f"{tab}-warm-{build}-block{n}.log")
            blocks[(build, n)] = [launch(parser, lines, list_name) for lines in parser.process_lines(path)]
    return blocks


def cold_launches(parser, log_dir, tab, list_name):
    runs, failed = [], []
    for name in sorted(os.listdir(log_dir)):
        match = re.match(rf"{tab}-cold-([AB])-(\d+)(.*)\.log$", name)
        if not match:
            continue
        if "FAILED" in match.group(3):
            failed.append(name)
            continue
        run = launch(parser, parser.last_process_lines(os.path.join(log_dir, name)), list_name)
        run["build"] = match.group(1)
        run["name"] = f"{match.group(1)}{match.group(2)}"
        runs.append(run)
    runs.sort(key=lambda run: run["time"])
    return runs, failed


def cold_pairs(runs):
    """Each B with the nearest unpaired valid A before it, else after it."""
    pairs, used = [], set()
    for index, run in enumerate(runs):
        if run["build"] != "B":
            continue
        partner = None
        for j in range(index - 1, -1, -1):
            if runs[j]["build"] == "A" and j not in used:
                partner = j
                break
        if partner is None:
            for j in range(index + 1, len(runs)):
                if runs[j]["build"] == "A" and j not in used:
                    partner = j
                    break
        if partner is not None:
            used.add(partner)
            pairs.append((runs[partner], run))
    return pairs


def paired_lines(pairs, label_a, label_b):
    """Rows for a pair table plus the per-pair differences and ratios."""
    rows, out = [], {"frame": [], "thumbs": []}
    for a, b, a_name, b_name in pairs:
        cells = [f"{a_name} -> {b_name}"]
        for key in ("frame", "thumbs"):
            d, r = diff(b[key], a[key]), ratio(b[key], a[key])
            if d is not None:
                out[key].append((d, r))
            cells += [fmt(a[key]), fmt(b[key]), fmt(d), fmt(r, 2)]
        cells += [fmt(a["map"], 1), fmt(b["map"], 1), load_change(b["map"], a["map"])]
        rows.append("| " + " | ".join(cells) + " |")
    return rows, out


PAIR_HEADER = ("| pair | A frame | B frame | B-A | B/A | A thumbs | B thumbs | B-A | B/A "
               "| A mapMs | B mapMs | mapMs B/A |\n|---|---|---|---|---|---|---|---|---|---|---|---|")


def full_data_lines(pairs):
    """Time to full data: B's first loaded frame (its full-fetch rows) against
    A's first populated frame (A's rows always come from the full fetch)."""
    rows, out = [], []
    for a, b, a_name, b_name in pairs:
        d, r = diff(b["loaded"], a["frame"]), ratio(b["loaded"], a["frame"])
        if d is not None:
            out.append((d, r))
        rows.append(f"| {a_name} -> {b_name} | {fmt(a['frame'])} | {fmt(b['loaded'])} | {fmt(d)} | "
                    f"{fmt(r, 2)} | {fmt(a['map'], 1)} | {fmt(b['map'], 1)} | {load_change(b['map'], a['map'])} |")
    return rows, out


FULL_HEADER = ("| pair | A full data (first populated frame) | B full data (first loaded frame) | B-A | B/A "
               "| A mapMs | B mapMs | mapMs B/A |\n|---|---|---|---|---|---|---|---|")


def cached_shown(b_runs):
    """Per B launch: how long the cached rows showed before the full data."""
    return [b["loaded"] - b["frame"] for b in b_runs if b["loaded"] is not None and b["frame"] is not None]


def cached_shown_line(b_runs):
    shown = cached_shown(b_runs)
    if not shown:
        return "—"
    return (f"median {fmt(statistics.median(shown))} [{fmt(min(shown))}-{fmt(max(shown))}] n={len(shown)}; "
            f"per launch: {', '.join(fmt(value) for value in shown)}")


def overall_table(a_runs, b_runs):
    lines = ["| metric | A (baseline) median [min-max] n | B (cache) median [min-max] n | B/A | B-A |",
             "|---|---|---|---|---|"]
    for key, label in (("frame", "app init -> first populated frame"),
                       ("loaded", "app init -> first loaded frame (B: full fetch rows)"),
                       ("thumbs", "app init -> visible thumbnails ready"),
                       ("verified", "app init -> thumbnails verified (B: live photos)"),
                       ("init", "app_delegate_init (ms since process start)"),
                       ("store", "storeMs (first enumeration)"),
                       ("map", "mapMs"),
                       ("fetches", "full fetches per launch")):
        a, b = median(a_runs, key), median(b_runs, key)
        show_ratio = key in ("frame", "thumbs", "loaded", "verified")
        lines.append(f"| {label} | {summary(a_runs, key)} | {summary(b_runs, key)} | "
                     f"{fmt(ratio(b, a), 2) if show_ratio else ''} | {fmt(diff(b, a)) if show_ratio else ''} |")
    cached = values(b_runs, "cached")
    used = values(b_runs, "cacheUsed")
    lines.append(f"| B: first populated frame cached=true | | {int(sum(cached))} of {len(cached)} | | |")
    lines.append(f"| B: cache launch outcome=used | | {int(sum(used))} of {len(used)} | | |")
    lines.append(f"| B: seeds shown at ready (withPhoto / rowsFlaggedWithPhoto, medians) | | "
                 f"{fmt(median(b_runs, 'withPhoto'))} / {fmt(median(b_runs, 'flagged'))} | | |")
    return lines


def cache_line(b_runs):
    cells = []
    for key in ("readMs", "accountsMs", "historyMs", "replayMs", "totalMs"):
        found = [run["cache"][key] for run in b_runs if run["cache"].get(key) is not None]
        cells.append(f"{key} {fmt(statistics.median(found), 1) if found else '—'}")
    return ", ".join(cells)


def write_tables(parser, log_dir, out_dir):
    """The per-build parser tables, one file per tab, mode, and build."""
    for tab, title, _ in TABS:
        for build, label in (("A", "baseline"), ("B", "cache")):
            warm = [os.path.join(log_dir, f"{tab}-warm-{build}-block{n}.log") for n in (1, 2)]
            cold = sorted(os.path.join(log_dir, name) for name in os.listdir(log_dir)
                          if re.match(rf"{tab}-cold-{build}-\d+\.log$", name))
            for mode, args in (("warm", ["--each-process"] + warm), ("cold", cold)):
                buffer = io.StringIO()
                with contextlib.redirect_stdout(buffer):
                    parser.main(args)
                name = f"slowed-host-{tab}-{mode}-{label}.md"
                with open(os.path.join(out_dir, name), "w", encoding="utf-8") as handle:
                    handle.write(f"{title}, {mode}, build {build} ({label}); slowed host, interleaved with the "
                                 f"other build. Logs: {', '.join(os.path.basename(path) for path in args if path.endswith('.log'))}. "
                                 "See slowed-host-summary.md.\n\n")
                    handle.write(buffer.getvalue())


def main(parser_path, log_dir, out_dir=None):
    parser = load_parser(parser_path)
    if out_dir:
        write_tables(parser, log_dir, out_dir)
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            render(parser, log_dir)
        path = os.path.join(out_dir, "slowed-host-summary.md")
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
    else:
        render(parser, log_dir)


GENERATED_MARKER = "## Paired differences (the main result)"


def render(parser, log_dir):
    print(f"{GENERATED_MARKER}\n")
    print("Median of the per-pair B-A difference and of the per-pair B/A ratio, in ms after app init.\n")
    print("| tab | mode | pairs | frame: median B-A | frame: median B/A | thumbs: median B-A | thumbs: median B/A | pairs flagged (mapMs B/A > 1.5x or < 1/1.5) |")
    print("|---|---|---|---|---|---|---|---|")
    details = []
    full_summary = []
    for tab, title, list_name in TABS:
        blocks = warm_blocks(parser, log_dir, tab, list_name)
        block_medians = {key: {m: median(runs, m) for m in ("frame", "loaded", "thumbs", "map", "init")}
                         for key, runs in blocks.items()}
        warm_pairs = [(block_medians[("A", n)], block_medians[("B", n)], f"A{n}", f"B{n}") for n in (1, 2)]
        warm_rows, warm_out = paired_lines(warm_pairs, "A", "B")
        warm_full_rows, warm_full_out = full_data_lines(warm_pairs)
        runs, failed = cold_launches(parser, log_dir, tab, list_name)
        pairs = [(a, b, a["name"], b["name"]) for a, b in cold_pairs(runs)]
        cold_rows, cold_out = paired_lines(pairs, "A", "B")
        cold_full_rows, cold_full_out = full_data_lines(pairs)
        b_warm_runs = blocks[("B", 1)] + blocks[("B", 2)]
        b_cold_runs = [run for run in runs if run["build"] == "B"]
        full_summary.append((title, "warm (block medians)", warm_full_rows, warm_full_out, b_warm_runs))
        full_summary.append((title, "cold", cold_full_rows, cold_full_out, b_cold_runs))
        for mode, out, rows in (("warm (block medians)", warm_out, warm_rows), ("cold", cold_out, cold_rows)):
            flagged = sum(1 for row in rows if "FLAG" in row)
            cells = [title, mode, str(len(rows))]
            for key in ("frame", "thumbs"):
                d = [x for x, _ in out[key]]
                r = [y for _, y in out[key] if y is not None]
                cells += [fmt(statistics.median(d)) if d else "—", fmt(statistics.median(r), 2) if r else "—"]
            cells.append(str(flagged))
            print("| " + " | ".join(cells) + " |")
        details.append((title, blocks, block_medians, warm_rows, runs, failed, cold_rows,
                        warm_full_rows, cold_full_rows))

    print("\n## Time to full data (paired)\n")
    print("B's first loaded frame (its full-fetch rows) minus A's first populated frame (A's rows always come "
          "from the full fetch), in ms after app init, with the same pairs as above. \"Cached rows shown\" is, "
          "per B launch, first loaded frame minus first populated frame: how long the cached rows were on "
          "screen before the full data.\n")
    print("| tab | mode | pairs | full data: median B-A | full data: median B/A | pairs flagged | B cached rows shown (ms) |")
    print("|---|---|---|---|---|---|---|")
    for title, mode, rows, out, b_runs in full_summary:
        d = [x for x, _ in out]
        r = [y for _, y in out if y is not None]
        shown = cached_shown(b_runs)
        shown_cell = (f"{fmt(statistics.median(shown))} [{fmt(min(shown))}-{fmt(max(shown))}] n={len(shown)}"
                      if shown else "—")
        print(f"| {title} | {mode} | {len(rows)} | {fmt(statistics.median(d)) if d else '—'} | "
              f"{fmt(statistics.median(r), 2) if r else '—'} | {sum(1 for row in rows if 'FLAG' in row)} | "
              f"{shown_cell} |")

    for title, blocks, block_medians, warm_rows, runs, failed, cold_rows, warm_full_rows, cold_full_rows in details:
        a_warm = blocks[("A", 1)] + blocks[("A", 2)]
        b_warm = blocks[("B", 1)] + blocks[("B", 2)]
        a_cold = [run for run in runs if run["build"] == "A"]
        b_cold = [run for run in runs if run["build"] == "B"]
        print(f"\n## {title}\n")
        print("### Warm, overall (6 launches per build)\n")
        print("\n".join(overall_table(a_warm, b_warm)))
        print(f"\nB cache launch line (medians): {cache_line(b_warm)}\n")
        print("### Warm, paired blocks (block medians)\n")
        print(PAIR_HEADER)
        print("\n".join(warm_rows))
        print("\n### Warm, time to full data (block medians)\n")
        print(FULL_HEADER)
        print("\n".join(warm_full_rows))
        print(f"\nB cached rows shown before full data: {cached_shown_line(b_warm)}\n")
        print("### Warm, load proxy and drift per block\n")
        print("| block | first launch | n | app_delegate_init | mapMs | storeMs | frame | thumbs |")
        print("|---|---|---|---|---|---|---|---|")
        for build in ("A", "B"):
            for n in (1, 2):
                runs_ = blocks[(build, n)]
                print(f"| {build}{n} | {runs_[0]['time'] if runs_ else '?'} | {len(runs_)} | "
                      f"{fmt(median(runs_, 'init'))} | {fmt(median(runs_, 'map'), 1)} | "
                      f"{fmt(median(runs_, 'store'))} | {fmt(median(runs_, 'frame'))} | "
                      f"{fmt(median(runs_, 'thumbs'))} |")
        print("\n### Cold, overall (3 launches per build)\n")
        print("\n".join(overall_table(a_cold, b_cold)))
        print(f"\nB cache launch line (medians): {cache_line(b_cold)}\n")
        if failed:
            print(f"Not measured: {', '.join(failed)} (see the notes).\n")
        print("### Cold, paired launches\n")
        print(PAIR_HEADER)
        print("\n".join(cold_rows))
        print("\n### Cold, time to full data (paired launches)\n")
        print(FULL_HEADER)
        print("\n".join(cold_full_rows))
        print(f"\nB cached rows shown before full data: {cached_shown_line(b_cold)}\n")
        print("### Cold, load proxy per launch\n")
        print("| launch | time | app_delegate_init | mapMs | storeMs | full fetches | frame | cached | thumbs |")
        print("|---|---|---|---|---|---|---|---|---|")
        for run in runs:
            cached = "" if run["cached"] is None else ("true" if run["cached"] else "false")
            print(f"| {run['name']} | {run['time']} | {fmt(run['init'])} | {fmt(run['map'], 1)} | "
                  f"{fmt(run['store'])} | {fmt(run['fetches'])} | {fmt(run['frame'])} | {cached} | "
                  f"{fmt(run['thumbs'])} |")


if __name__ == "__main__":
    main(*sys.argv[1:4])
