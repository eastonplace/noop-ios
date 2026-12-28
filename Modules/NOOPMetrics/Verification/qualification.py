"""Check deterministic runs and compact the 120-day and interrupted-history comparisons."""
from argparse import ArgumentParser
import csv
from datetime import date, timedelta
from pathlib import Path
from statistics import median

parser = ArgumentParser()
parser.add_argument('--scratch', type=Path, required=True)
parser.add_argument('--save', action='store_true')
args = parser.parse_args()
models = ['old', 'ryan', 'new']


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def load(suite, models, length):
    for model in models:
        first = args.scratch / f'{suite}-{model}-1.csv'
        second = args.scratch / f'{suite}-{model}-2.csv'
        require(first.read_bytes() == second.read_bytes(), f'Non-deterministic {suite} {model}')
        with first.open() as data:
            rows = list(csv.DictReader(data))
        require([int(r['day']) for r in rows] == list(range(length)), f'Incomplete {suite} {model}')
        yield rows


def check(suite, fields, results):
    output = Path(__file__).parent / f'{suite}.csv'
    if args.save:
        with output.open('w', newline='') as file:
            writer = csv.writer(file, lineterminator='\n')
            writer.writerow(fields)
            writer.writerows(results)
    with output.open() as file:
        require(list(csv.reader(file)) == [fields] + results, f'{suite} changed')


days, deltas = [], []
for index, group in enumerate(zip(*load('demo', models, 120))):
    old, ryan, new = group
    require(old['date'] == (date(2026, 8, 30) + timedelta(days=index)).isoformat(), 'Unexpected date')
    labels = ['date', 'dayHR', 'dayRR']
    for row in group:
        require(all(row[key] == old[key] for key in labels), 'Inconsistent synthetic input')
        require(not any(row[key] for key in ('asleepMin', 'restingHR', 'hrv', 'recovery')), 'Unverified night')
        require(row['strain'] == row['fixedStrain'], 'Unexpected baseline or additional load')
        require(bool(row['strain']) == bool(int(row['dayHR'])), 'Missing or invented strain')
    require(new['strain'] == old['strain'], 'V2 mismatch')
    if old['strain']:
        deltas.append(abs(float(old['strain']) - float(ryan['strain'])))
    days.append([old[k] for k in labels] + [r['strain'] for r in group])
require(sum(int(row[1]) for row in days) == 40389 and sum(int(row[2]) for row in days) == 3738, 'Input drift')
check('demo', labels + models, days)
print(f'V2 matched on {len(deltas)} days. Ryan differed on {sum(d > 0 for d in deltas)}. '
      f'Median absolute delta {median(deltas):.6f}, maximum {max(deltas):.6f}.')

cold = []
for group in zip(*load('cold', models, 11)):
    row = group[0]
    require(all(r == row for r in group), f'Cold start divergence {group}')
    eligible = int(row['valid']) >= 4 and int(row['missing']) <= 14
    require(bool(row['recovery']) == eligible, 'Cold start gate changed')
    cold.append(list(row.values()))
check('cold', list(row.keys()), cold)
print('All 11 controlled Recovery results match. Blank denotes unavailable.')
