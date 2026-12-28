"""Compare only the synthetic boundary fixtures, never a user database."""
import argparse
import csv
import io
from collections import Counter
from pathlib import Path
from statistics import median

parser = argparse.ArgumentParser()
parser.add_argument("--scratch", type=Path, required=True)
parser.add_argument("--save", action="store_true")
args = parser.parse_args()


def check(ok, why):
    if not ok:
        raise ValueError(why)


def load(engine):
    path = args.scratch / f"boundary-{engine}-1.csv"
    check(path.read_bytes() == (args.scratch / f"boundary-{engine}-2.csv").read_bytes(), engine + " nondeterministic")
    rows = list(csv.DictReader(path.read_text().splitlines()))
    check([int(r['day']) for r in rows] == list(range(56)), engine + " missing day")
    return rows


old, ryan, new = map(load, ("old", "ryan", "new"))
check(Counter(r['hours'] for r in new) == {"24": 54, "23": 1, "25": 1}, "DST")
out = io.StringIO()
writer = csv.writer(out, lineterminator="\n")
columns = ['day', 'kind', 'date', 'hours', 'witness']
shared = ['from', 'to', 'steps', 'workouts', 'activity', 'civilSteps', 'civilActivity']
extra = ['currentDaily', 'gate', 'previewFrom', 'previewTo', 'previewActivity']
writer.writerow(columns + [e + "_" + k for e in ('old', 'ryan', 'new') for k in shared] + extra)
for a,b,c in zip(old, ryan, new):
    check(all(a[k] == b[k] == c[k] for k in columns), "input drift")
    check(a['civilActivity'] == c['civilActivity'], "2.0.4/3.0 civil activity drift")
    check(b['civilSteps'] == c['civilSteps'], "civil counter drift")
    check(c['to'] == '0' and c['currentDaily'], "unexpected current window")
    check(bool(b['from']) == (c['kind'] not in ('short','missing','napOnly')), "Ryan attribution")
    if c['gate'] == 'paired':
        check((b['from'], b['to']) == (c['previewFrom'], c['previewTo']), "Ryan accepted anchors")
    if (a['from'], a['to']) == (c['previewFrom'], c['previewTo']):
        check(a['activity'] == c['previewActivity'], "matched physiological activity")
    writer.writerow([a[k] for k in columns] + [r[k] for r in (a,b,c) for k in shared] + [c[k] for k in extra])

path = Path(__file__).with_name("boundary.csv")
if args.save:
    path.write_text(out.getvalue())
check(path.read_text() == out.getvalue(), "checked-in replay changed")
for rows, start, end in [(old,'from','to'),(ryan,'from','to'),(new,'from','to'),(new,'previewFrom','previewTo')]:
    gaps = []
    lengths = []
    for i in (0,28):
        available = [(j,r) for j,r in enumerate(rows[i:i+28]) if r[start]]
        for (j,row),(k,nxt) in zip(available, available[1:]):
            between = sum(int(r['hours'])*60 for r in rows[i+j+1:i+k])
            gaps.append(between + int(nxt[start]) - int(row[end]))
        lengths.extend(int(r['hours'])*60 + int(r[end]) - int(r[start]) for _,r in available)
    print(len(lengths), "windows", min(lengths), max(lengths), "minutes")
    for sign in [-1,1]:
        affected = [g*sign for g in gaps if g*sign > 0]
        print("overlap" if sign < 0 else "gap", len(affected), sum(affected))
    if rows is not new or start == "previewFrom":
        check(not any(gaps), "noncontiguous completed days")
    else:
        check(min(gaps) < 0 < max(gaps), "current seam evidence changed")


def diff(rows, other, key="activity", comparison="activity"):
    return [abs(float(a[key])-float(b[comparison])) for a,b in zip(rows,other) if a[key] and b[comparison]]


paired = [r for r in new if r['gate'] == "paired"]
check(len(paired) == 24, "changed scope of paired eligibility")
print("Gate", Counter(r['gate'] for r in new))
# Test adoption AFTER every interior native day. Never retime its committed
# midnight endpoint. Adjacent windows share the next verified onset.
switches = 0
for i,row in enumerate(new):
    if i % 28 == 0 or row['gate'] != 'paired':
        continue
    prior_end = int(new[i-1]['to'])
    transition = int(row['hours'])*60 + int(row['previewTo']) - prior_end
    check(prior_end == 0 and 18*60 <= transition <= 40*60, "first boundary")
    switches += 1
print("eligible cutovers after native midnight", switches)
print("Ryan workouts changed", sum(r['workouts'] not in ('','3') for r in ryan))
for label, values in [('paired-current',diff(paired,paired,key="previewActivity")),('old-current',diff(old,new)), ('current-civil',diff(new,new,comparison='civilActivity')),
                      ('preview-current',diff(new,new,key='previewActivity')),
                      ('Ryan-civil',diff(ryan,ryan,comparison='civilActivity')),
                      ('Ryan-civil steps',diff(ryan,ryan,'steps','civilSteps'))]:
    print(label, 'n/changed/median/max', len(values), sum(v > 0 for v in values), median(values), max(values))
print("scenario n old/current/Ryan start minutes, median absolute activity shifts (vs local civil)")
for kind in dict.fromkeys(r['kind'] for r in new):
    parts = [[r for r in rows if r['kind'] == kind] for rows in (old,new,ryan)]
    shifts = [diff(rs,rs,comparison='civilActivity') for rs in parts]
    print(kind, len(parts[0]), [rs[0]['from'] for rs in parts], [round(median(x),2) if x else '-' for x in shifts])
