"""Validate and summarize matching Swift probe runs, including missing scores."""
from argparse import ArgumentParser
from pathlib import Path
from statistics import median
import csv
import math

here = Path(__file__).resolve().parent
parser = ArgumentParser()
parser.add_argument('--scratch', type=Path, help='Load compare.py outputs instead of the checked in CSV files')
parser.add_argument('--save', action='store_true', help='Save the validated scratch outputs here')
parser.add_argument('--runs', type=int, default=4, help='Number of full daily runs per model')
args = parser.parse_args()
models = ['old', 'ryan', 'draft', 'new']
clock = {'wallMS', 'cpuMS'}


def read(path):
    with path.open(newline='') as source:
        yield from csv.DictReader(source)


def load(suite, runs):
    if args.scratch is None:
        return list(read(here / (suite + '.csv')))
    return [dict(model=model, run=str(i), **row)
            for i in range(1, runs+1) for model in models
            for row in read(args.scratch / f'{suite}-{model}-{i}.csv')]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def summarize(suite, runs, count):
    data = load(suite, runs)
    require(len(data) == count * len(models) * runs, 'Unexpected row count')
    index = {(r['model'], int(r['run']), int(r['day'])): r for r in data}
    require(len(index) == len(data), 'Duplicate rows')
    labels = ['seconds'] if suite == 'probe' else ['date', 'kind', 'samples', 'daySeconds']
    fields = [c for c in data[0] if c not in labels + ['model', 'run', 'day'] and c not in clock]
    for r in data:
        day = int(r['day'])
        reference = index['old', 1, day]
        first = index[r['model'], 1, day]
        require(all(r[c] == reference[c] for c in labels), 'Fixture mismatch')
        require(all(r[c] == first[c] for c in fields), f'Non-determinism {r}')
        require(all(not r[c] or math.isfinite(float(r[c])) for c in fields), f'Bad number {r}')
        require(all(0 <= float(r[c]) < math.inf for c in clock), f'Bad timing {r}')
    if suite == 'probe':
        for day in range(count):
            row = index['new', 1, day]
            require(bool(row['recovery']) == (day >= 4), 'Recovery calibration mismatch')
            require(bool(row['lowerBound']) == (day >= 5), 'Forecast calibration mismatch')
            require(all(row[c] == index['old', 1, day][c] for c in fields), f'Controlled parity drift {row}')
            for model in models:
                for c in ['projection', 'lowerBound']:
                    require(row[c] == index[model, 1, day][c], f'Forecast drift {row}')
    else:
        for i in [24, 25, 26, 27]:
            row = index['new', 1, i]
            require(not any(row[c] for c in ['sleepScore', 'recovery', 'asleepMin']), f'Unverified night {row}')
            if i <= 25:
                require(not any(row[c] for c in fields), f'Invalid data scored {row}')
        for i, n in [(28, 82800), (29, 90000)]:
            require(index['new', 1, i]['daySeconds'] == str(n), 'Bad DST span')
    print(f'{suite} | absolute difference against old, 24 regular days | n / median / max')
    for model in models[1:]:
        print(model, end=' | ')
        for field in fields:
            pairs = [(index[model, 1, i][field], index['old', 1, i][field]) for i in range(24)]
            deltas = [abs(float(a) - float(b)) for a, b in pairs if a and b]
            missing = sum(bool(a) != bool(b) for a, b in pairs)
            if missing:
                print(f'{field} unpaired {missing}', end=' | ')
            if deltas:
                print(f'{field} {len(deltas)}/{median(deltas):.3f}/{max(deltas):.3f}', end=' | ')
        print()
    if suite == 'replay':
        for field in ['wallMS', 'cpuMS']:
            for model in models:
                xs = sorted(float(r[field]) for r in data if r['model'] == model and r['kind'] == 'regular')
                mid = median(xs)
                if model == 'old':
                    baseline = mid
                print(f'{model} {field} n={len(xs)} median={mid:.3f} p95={xs[math.ceil(.95 * len(xs)) - 1]:.3f} '
                      f'reduction={100 * (1 - mid / baseline):.2f}%')
    if args.scratch and args.save:
        with (here / (suite + '.csv')).open('w', newline='') as out:
            writer = csv.DictWriter(out, fieldnames=list(data[0]), lineterminator='\n')
            writer.writeheader()
            writer.writerows(data)


summarize('probe', 1, 24)
summarize('replay', args.runs, 30)
