"""Verify deterministic scorer and sleep-detector replays against pinned Swift output."""
import argparse
import csv
import io
import math
from pathlib import Path
from statistics import median

parser = argparse.ArgumentParser()
parser.add_argument("--scratch", type=Path, required=True)
parser.add_argument("--save", action="store_true", help="Refresh the checked-in synthetic observations")
args = parser.parse_args()


def check(valid, message):
    if not valid:
        raise ValueError(message)


def pairs(suite, count, first_result):
    inputs = []
    for engine in ("old", "ryan", "new"):
        path = args.scratch / f"{suite}-{engine}-1.csv"
        repeat = args.scratch / f"{suite}-{engine}-2.csv"
        check(path.read_bytes() == repeat.read_bytes(), f"{engine} changed in the reverse-order run")
        with path.open() as file:
            rows = list(csv.DictReader(file))
        check(len(rows) == count and len({row["kind"] for row in rows}) == count, f"{engine} cases")
        check([int(row["day"]) for row in rows] == list(range(count)), f"{engine} sequence")
        inputs.append(rows)
    for old, ryan, new in zip(*inputs, strict=True):
        keys = list(old)
        for key in keys[:keys.index(first_result)]:
            check(old[key] == ryan[key] == new[key], f"unmatched {old['kind']} input {key}")
        yield old, ryan, new


def export(name, rows):
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=rows[0].keys(), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    path = Path(__file__).with_name(name + ".csv")
    if args.save:
        path.write_text(buf.getvalue())
    check(path.read_text() == buf.getvalue(), f"{path.name} changed")


def strain():
    variants = ("edwards", "banisterM", "banisterF")
    records = []
    for old, ryan, new in pairs("strain", 128, "activity"):
        kind = old["kind"]
        for key in variants:
            check(ryan[key] == new[key], f"{kind} {key}: shadow {new[key]} vs actual {ryan[key]}")
            check(not ryan[key] or math.isfinite(float(ryan[key])), f"{kind} {key} nonfinite")
        for key in ("activity", "daily"):
            if kind == "coincident" or (kind == "littleWear" and key == "daily"):
                check(old[key] and not new[key], f"{kind} {key} distinct reading floor")
            else:
                check(old[key] == new[key], f"{kind} {key}: V2 {old[key]} vs candidate {new[key]}")
        records.append({**{k: old[k] for k in list(old)[:10]},
                        "oldActivity": old["activity"], "newActivity": new["activity"],
                        "oldDaily": old["daily"], "newDaily": new["daily"],
                        **{k: ryan[k] for k in variants}})
    rows = {r["kind"]: r for r in records}
    for label in ("denseCount-600", "coincidentDense", "gap-91", "gap-120", "gap-121"):
        check(not rows[label]["newActivity"] and rows[label]["edwards"], label)
    for label in ("gapAfterPeak", "gapBeforeEnd", "unpairedPeak"):
        check(float(rows[label]["newActivity"]) == 0 < float(rows[label]["edwards"]), label)
    for key in variants:
        check(float(rows["ordinary"][key]) == 21 < float(rows["fall"][key]), key + " day ceiling")
    for key in ("banisterM", "banisterF"):
        check(float(rows["reserve-10"][key]) == 0 < float(rows["reserve-11"][key]), key + " floor")
    check(float(rows["reserve-49"]["edwards"]) == 0 < float(rows["reserve-50"]["edwards"]), "zone 1")
    for cadence in ("dense", "sparse", "mixed"):
        series = [rows[f"{cadence}-{i}"] for i in range(24)]
        for key in variants:
            deltas = [float(row[key]) - float(row["oldDaily"]) for row in series]
            print(cadence, key, "median abs / max abs / signed range / higher",
                  *(round(x, 4) for x in [median(map(abs, deltas)), max(map(abs, deltas)), min(deltas), max(deltas)]),
                  sum(x > 0 for x in deltas))
    for key in ("newDaily", *variants):
        for cadence in ("sparse", "mixed"):
            changes = [abs(float(rows[f"{cadence}-{i}"][key]) - float(rows[f"dense-{i}"][key])) for i in range(24)]
            print(key, cadence, "vs dense median abs / max abs", round(median(changes), 4), round(max(changes), 4))
    return records


def sleep():
    records = []
    expected_review = {key: "overnight/-3600:25200" for key in ("hrDense", "hrSparse", "napHR")}
    for minutes in (20, 60, 90):
        expected_review[f"nap{minutes}"] = f"nap/50400:{50400 + minutes * 60}"
    for old, ryan, new in pairs("sleepgates", 14, "sessions"):
        kind = old["kind"]
        if old["motion"] == "0":
            check(not old["sessions"] and ryan["sessions"], f"{kind} HR-only fallback")
        else:
            check(old["sessions"] == ryan["sessions"], f"{kind} reference motion disagreement")
        complete = old["motion"] == "72000"
        check(new["sessions"] == ("-3600:25200" if complete else ""), f"{kind} automatic window")
        check(new["review"] == expected_review.get(kind, ""), f"{kind} suggestions")
        records.append({**{k: old[k] for k in ("kind", "samples", "motion")},
                        "old": old["sessions"], "ryan": ryan["sessions"],
                        "new": new["sessions"], "optInReview": new["review"]})
    return records


scores, gates = strain(), sleep()
export("strain", scores)
export("sleepgates", gates)
print("Validated all 128 score inputs and 14 detector inputs twice on three engines.")
