#!/usr/bin/env python3
"""Compare complete standalone Response runs. No app data is inspected."""
import argparse
import csv
import math
import re
from pathlib import Path
from statistics import mean, median

from inject import REFERENCE

TABS = ("Trends", "Sleep", "Today")
FIELDS = "revision,tap,tab,callback_ns,window_ns,cpu_us".split(",")


def load(path, reference):
    with path.open(newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        rows = list(reader)
    if reader.fieldnames != FIELDS or len(rows) != 30:
        raise ValueError(f"{path}: expected one warm-up plus nine complete three-tap journeys")
    revision = rows[0]["revision"]
    if not re.fullmatch("[0-9a-f]{40}", revision) or (revision == REFERENCE) != reference:
        raise ValueError(f"{path}: wrong revision or reversed A/B inputs")
    samples = []
    for i, row in enumerate(rows):
        if (None in row or row["revision"] != revision or row["tap"] != str(i + 1)
                or row["tab"] != TABS[i % 3]):
            raise ValueError(f"{path}: invalid sequence at tap {i + 1}")
        tick, window, cpu = (int(row[k]) for k in FIELDS[3:])
        if tick <= 0 or window <= 0 or cpu < 0:
            raise ValueError(f"{path}: invalid timing at tap {i + 1}")
        samples.append((tick / 1e6, window / 1e6, cpu / 1e3))
    return revision, samples[3:]


def p95(values):
    return sorted(values)[math.ceil(0.95 * len(values)) - 1]


def reduction(a, b):
    return f"{100 * (1 - b / a):+.1f}%" if a > 0 else "n/a"


def compare(a, b):
    old, ref = load(a, True)
    new, candidate = load(b, False)
    print(f"{old} -> {new}\n27 taps per version after one warm-up journey. All times in ms.")
    print("Tap handler to first display-link callback (proxy only). Process CPU is user + system.")
    windows = [[sample[1] for sample in run] for run in (ref, candidate)]
    for key, values in zip(("Reference", "Candidate"), windows):
        print(f"{key} sampling window min/median/max  {min(values):.2f} / {median(values):.2f} / {max(values):.2f}")
    comparable = all(99 <= value <= 110 for values in windows for value in values)
    if not comparable:
        print("Window outside 99–110 ms. CPU comparison withheld. Repeat both runs.")
    print("Group   n     callback median      reduction      callback p95       mean CPU     reduction")
    for i, tab in enumerate(("All", *TABS)):
        groups = [list(zip(*(run if i == 0 else run[i-1::3]))) for run in (ref, candidate)]
        tick_a, tick_b = [g[0] for g in groups]
        ma, mb = median(tick_a), median(tick_b)
        ca, cb = [mean(g[2]) for g in groups]
        print(f"{tab:6} {len(tick_a):2}  {ma:7.2f} -> {mb:7.2f}   {reduction(ma, mb):>7}"
              f"    {p95(tick_a):7.2f} -> {p95(tick_b):7.2f}  {ca:6.2f} -> {cb:6.2f}  "
              f"{reduction(ca, cb) if comparable else 'n/a':>7}")
    return comparable


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    try:
        if not compare(args.reference, args.candidate):
            raise SystemExit(1)
    except (OSError, ValueError, TypeError, csv.Error) as error:
        parser.error(str(error))
