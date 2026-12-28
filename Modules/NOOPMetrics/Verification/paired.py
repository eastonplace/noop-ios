"""Check repeated synthetic cross-engine observations including absence, before saving raw rows."""
from argparse import ArgumentParser
import csv
from math import ceil, isfinite
from pathlib import Path
from statistics import median

p = ArgumentParser()
p.add_argument('--scratch', type=Path, required=True)
p.add_argument('--save', action='store_true')
args = p.parse_args()
here = Path(__file__).parent
models = ['old', 'ryan', 'new', 'prior']


def check(passed, message):
    if not passed:
        raise ValueError(message)


def untimed(rows):
    return [{k: v for k, v in row.items() if k not in ('wallMS', 'cpuMS')} for row in rows]


def inputs(suite, size):
    out = []
    data = {}
    for m in models:
        for run in (1, 2):
            with (args.scratch / f'{suite}-{m}-{run}.csv').open() as f:
                rows = list(csv.DictReader(f))
            check([int(row['day']) for row in rows] == list(range(size)), f'{suite} incomplete {m}')
            if run == 2:
                check(untimed(rows) == untimed(data[m]), f'{suite} non-repeating {m}')
            if run == 1 or suite == 'cadence':
                out.extend(dict(model=m, run=str(run), **row) for row in rows)
            if run == 1:
                data[m] = rows
        if suite == 'cadence':
            regular = [row for row in out if row['model'] == m and row['kind'] == 'regular']
            for key in ['wallMS', 'cpuMS']:
                series = sorted(float(r[key]) for r in regular)
                check(len(series) == 48 and all(isfinite(x) and x > 0 for x in series), 'invalid timing')
                print(m, key, 'median/p95', round(median(series), 3), series[ceil(.95 * len(series))-1])
    return data, out


def export(suite, out):
    path = here / f'{suite}.csv'
    if args.save:
        with path.open('w', newline='') as f:
            writer = csv.DictWriter(f, fieldnames=list(out[0]), lineterminator='\n')
            writer.writeheader()
            writer.writerows(out)
    with path.open() as f:
        check(untimed(list(csv.DictReader(f))) == untimed(out), f'{suite} differs from pinned values')


def deltas(data, fields):
    for m in ['ryan', 'new', 'prior']:
        for k in fields:
            values = [abs(float(a[k])-float(b[k])) for a, b in zip(data['old'][:24], data[m][:24])
                      if a[k] and b[k]]
            print(m, k, len(values), 'median/max abs', round(median(values), 6), round(max(values), 6))


daily, daily_rows = inputs('cadence', 30)
for readings in zip(*(daily[m][:24] for m in models)):
    check(len({(r['samples'], r['beats'], r['date'], r['overnightCoverage']) for r in readings}) == 1,
          'unmatched daily inputs')
    for r in readings:
        check(.9999 <= float(r['overnightCoverage']) <= 1.0001, 'beat occupancy')
        check(r['hrv'] and r['restingHR'] and r['strain'] and r['sleepScore'], 'unexpected missing metric')
        check(bool(r['recovery']) == (int(r['day']) >= 4), 'recovery calibration')
for r in daily['new'][24:28]:
    check(not any(r[k] for k in ('hrv', 'recovery', 'sleepScore', 'asleepMin')), 'unsafe night')
deltas(daily, ['hrv', 'restingHR', 'asleepMin', 'deepMin', 'remMin', 'sleepScore', 'recovery', 'strain'])
stages, stage_rows = inputs('staging', 24)
deltas(stages, ['deep', 'rem', 'noRRDeep', 'noRRRem', 'need', 'hrv', 'restingHR', 'sleepScore', 'recovery'])
for old, new in zip(stages['old'], stages['new']):
    check(old['hrv'] == new['hrv'] and old['restingHR'] == new['restingHR'], 'fixed-night physiology changed')
    check(all(old[k] == new[k] for k in ('debt', 'need', 'sleepScore', 'recovery', 'deep', 'rem')),
          'fixed-night V2 disagreement')
for metric in ['deep', 'rem']:
    def differences(model):
        return [abs(float(a[metric]) - float(b[metric])) for a, b in zip(stages['old'], stages[model])]
    before, after = differences('prior'), differences('new')
    check(median(after) < median(before) and max(after) < max(before), f'{metric} stage regression')
for previous, current in zip(stages['prior'], stages['new']):
    check(all(previous[k] == current[k] for k in ('noRRDeep', 'noRRRem')), 'RR-free control changed')
for previous, current in zip(daily['prior'], daily['new']):
    check(all(previous[k] == current[k] for k in ('hrv', 'restingHR', 'kcal')), 'unexpected vital change')
daytime, day_rows = inputs('daytime', 33)
hours = [f'hour{h}' for h in range(6, 22)]
for old, ryan, new, prior in zip(*(daytime[m] for m in models)):
    check(old['kind'] == new['kind'] == ryan['kind'] and old['loadCase'] == new['loadCase'] == ryan['loadCase'],
          'unmatched daytime fixture')
    for key in ['acute', 'chronic']:
        check(old[key] == new[key], f'load mismatch {key} {new["day"]}')
        missing = new['loadCase'] in ('threeMissing', 'thirteen', 'missingTarget')
        check(bool(new[key]) != missing, 'load eligibility')
        check(bool(ryan[key]) != (missing or new['loadCase'] in ('oneMissing', 'twoMissing')), 'Ryan gap')
        if new['loadCase'] == 'missingTarget':
            check(prior[key], 'expected prior carry-forward')
        else:
            check(prior[key] == new[key], 'unexpected change in measured load')
    check(all(prior[k] == new[k] for k in hours), 'unintended stress change')
    if int(new['day']) < 24:
        check(all(old[k] == ryan[k] == new[k] and new[k] for k in hours), 'clean stress changed')
    else:
        print(new['kind'], 'scored hours', [sum(bool(r[k]) for k in hours) for r in (old, ryan, new)])
        if new['kind'] in ('empty', 'single', 'sparse'):
            check(not any(new[k] for k in hours), 'sparse stress')
        if new['kind'] == 'exercise':
            check(not new['hour13'], 'recorded exercise affected stress')
        if new['kind'] == 'invalid':
            check(not new['hour9'], 'invalid HR affected stress')
for name, rows in [('cadence', daily_rows), ('staging', stage_rows), ('daytime', day_rows)]:
    export(name, rows)
