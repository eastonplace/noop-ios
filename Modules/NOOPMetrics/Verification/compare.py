"""Rebuild pinned reference engines out-of-tree and run the same generated history."""
from pathlib import Path
from argparse import ArgumentParser
import csv
import json
import subprocess
import sqlite3
from hashlib import sha256

here = Path(__file__).resolve().parent
pkg = here.parent
parser = ArgumentParser()
parser.add_argument('--ios', type=Path, default=pkg.parents[1])
parser.add_argument('--ryan', type=Path, required=True)
parser.add_argument('--scratch', type=Path, required=True)
parser.add_argument('--only', choices=['old', 'ryan', 'draft', 'new', 'prior'])
parser.add_argument('--suite', choices=['probe','replay','demo','cold','cadence','daytime','staging','strain','sleepgates','boundary'], default='replay')
parser.add_argument('--runs', type=int, default=1)
parser.add_argument('--demo', type=Path, help='Pinned synthetic SQLite fixture for --suite demo')
args = parser.parse_args()
root = args.scratch.resolve()
if root.is_relative_to(args.ios.resolve()) or root.is_relative_to(args.ryan.resolve()):
    parser.error('Use a dedicated scratch directory outside both repositories')
if args.runs < 1:
    parser.error('At least one run is required')
root.mkdir(parents=True, exist_ok=True)
versions = {
    'old': (args.ios, '7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf'),
    'ryan': (args.ryan, '2a1de7609843b095505274ad6fc811757210be80'),
    'draft': (args.ios, '37aa30a8c2cf47975134838b152d4a7710fbc568'),
    'new': (pkg, None)
}
# Keep the three-way boundary baseline reproducible as the app adopts a new model.
if args.suite == 'boundary':
    versions['new'] = (args.ios, '47b0f07d841564aca7f24a342e6b35ac83f49279')
parameters = []
if args.suite in ('cold', 'cadence', 'daytime', 'staging', 'strain', 'sleepgates', 'boundary'):
    versions.pop('draft')
if args.suite in ('cadence', 'daytime', 'staging'):
    versions['prior'] = (args.ios, '421564a8fab616347e17a94feb9408f6d66c997c')
if args.suite in ('cadence', 'staging'):
    parameters.append('--cadence')
if args.suite == 'staging':
    parameters.append('--staging')
if args.suite == 'demo':
    if not args.demo or args.only == 'draft':
        parser.error('Demo requires --demo and supports old, ryan and new')
    versions.pop('draft')
    # Reject everything except the known 120-day synthetic fixture before querying.
    contents = args.demo.read_bytes()
    if sha256(contents).hexdigest() != '0af56026de27c0875fd61379c206a3f5a0d3078490d911bdd44313ff35918a92':
        parser.error('Only the exact synthetic 2.0.4 demo backup is supported')
    copy = root / 'synthetic.sqlite'
    copy.write_bytes(contents)
    db = sqlite3.connect(copy.as_uri() + '?mode=ro&immutable=1', uri=True)
    stream = root / 'synthetic.csv'
    try:
        with stream.open('w') as output:
            writer = csv.writer(output, lineterminator="\n")
            for query in (
                "SELECT 'D', day FROM dailyMetric WHERE deviceId='my-whoop' ORDER BY day",
                "SELECT 'H', ts, bpm FROM hrSample WHERE deviceId='my-whoop' ORDER BY ts",
                "SELECT 'R', ts, rrMs FROM rrInterval WHERE deviceId='my-whoop' ORDER BY ts, seq"
            ):
                writer.writerows(db.execute(query))
    finally:
        db.close()
    parameters.append(str(stream))
if args.only and args.only not in versions:
    parser.error('Unsupported model for this suite')
for name, (repo, rev) in versions.items():
    if args.only and args.only != name:
        continue
    target = root / name
    (target / 'Sources').mkdir(parents=True, exist_ok=True)
    if name == 'prior' or (name == 'new' and rev):
        module = 'Modules/NOOPMetrics'
        subprocess.run(['git','-C',str(repo),'archive','-o',str(target/'source.tar'),rev,module], check=True)
        subprocess.run(['tar','xf','source.tar'], cwd=target, check=True)
        names, paths = ['NOOPMetrics'], [module]
    elif rev:
        contents = ['Packages/' + p for p in ['WhoopProtocol', 'OuraProtocol', 'WhoopStore', 'StrandAnalytics']]
        if name != 'ryan':
            contents.append('Packages/NoopPhase34Core')
        subprocess.run(['git','-C',str(repo),'archive','-o',str(target/'source.tar'),rev,*contents], check=True)
        subprocess.run(['tar','xf','source.tar'], cwd=target, check=True)
        names = ['StrandAnalytics','WhoopProtocol']
        paths = ['Packages/' + n for n in names]
    else:
        names, paths = ['NOOPMetrics'], [str(pkg)]
    flag = 'NEW' if name == 'prior' else name.upper()
    deps = ', '.join('.package(path: '+json.dumps(p)+')' for p in paths)
    (target / 'Package.swift').write_text(f'''// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "Comparison", platforms: [.macOS(.v13)],
    dependencies: [{deps}],
    targets: [.executableTarget(name: "Comparison", dependencies: {json.dumps(names)},path:"Sources",
        swiftSettings: [.define("{flag}")])])
''')
    source = here / ('Replay.swift' if args.suite in ('cadence', 'staging') else args.suite.title() + '.swift')
    (target / 'Sources/main.swift').write_text(source.read_text())
    print(f'Running {name} {rev or pkg}', flush=True)
    subprocess.run(['swift','build','--jobs','2','-c','release'], cwd=target, check=True)
for run in range(args.runs):
    for name in (list(versions)[::1 if run % 2 == 0 else -1]):
        if args.only and args.only != name:
            continue
        target = root / name
        result = subprocess.check_output([str(target / '.build/release/Comparison'), *parameters], cwd=target, text=True)
        rows = list(csv.DictReader(result.splitlines()))
        assert len(rows) == {'replay': 30, 'probe': 24, 'demo': 120, 'cold': 11, 'cadence': 30, 'daytime': 33, 'staging': 24, 'strain': 128, 'sleepgates': 14, 'boundary': 56}[args.suite]
        assert all(r['day'] == str(i) for i,r in enumerate(rows))
        (root / f'{args.suite}-{name}-{run+1}.csv').write_text(result)
        print(name, run+1, result.splitlines()[-1], flush=True)
