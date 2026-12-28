"""Compare genuine candidate.3 to candidate.4. Both Swift engines compile into a throwaway host executable."""
import argparse
import csv
from pathlib import Path
from statistics import median
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('--save', action='store_true')
args = parser.parse_args()
here = Path(__file__).resolve().parent
version = "47b0f07d841564aca7f24a342e6b35ac83f49279"
prior = subprocess.check_output(["git","show",version+":Modules/NOOPMetrics/Sources/NOOPMetrics/MetricsEngine.swift"],
                                cwd=here, text=True)
# Freeze the original shared sources as well as both entry points. Future
# sleep models must not silently change either arm of this historical replay.
civil = "de86da47ce2e8841e233885db85ac74d6cdd98be"
prefix = "Modules/NOOPMetrics/Sources/NOOPMetrics/"
def original(name):
    return subprocess.check_output(["git", "show", civil + ":" + prefix + name], cwd=here, text=True)
current = original("MetricsEngine.swift")
# Both engines share the same source-compatible window and signal types.
# Rename only the current namespace so both can run in one test binary.
variant = current.replace("public enum MetricsEngine {", "enum CivilEngine {")
shared = [name for name in subprocess.check_output(
    ["git", "ls-tree", "--full-tree", "--name-only", civil + ":" + prefix.rstrip("/")], cwd=here, text=True
).splitlines() if name.endswith(".swift") and name != "MetricsEngine.swift"]
with tempfile.TemporaryDirectory() as temporary:
    temp = Path(temporary)
    for name in shared:
        (temp/name).write_text(original(name))
    (temp/'Prior.swift').write_text(prior)
    (temp/'Civil.swift').write_text(variant)
    (temp/'main.swift').write_text((here/'Boundary.swift').read_text())
    subprocess.run(['swiftc','-O','-j','2','-D','NEW','-D','DAILY',*shared,'Prior.swift',
                    'Civil.swift','main.swift','-o','compare'], cwd=temp, check=True)
    result = subprocess.check_output([temp/'compare'], text=True)
    if result != subprocess.check_output([temp/'compare'], text=True):
        raise ValueError('unstable replay')
rows = list(csv.DictReader(result.splitlines()))
expected = list(csv.DictReader((here/'boundary.csv').read_text().splitlines()))
if len(rows) != 56 or len(expected) != 56:
    raise ValueError('incomplete replay')
for a,b in zip(rows,expected):
    if any(a[key] != b[key] for key in ('day','kind','date','hours','witness')) or a['current'] != b['currentDaily']:
        raise ValueError('unmatched candidate.3 fixture')
path = here/'boundary_daily.csv'
if args.save:
    path.write_text(result)
if path.read_text() != result:
    raise ValueError('shadow output changed')
for suffix in ('','Noon'):
    changes = [float(r['civil'+suffix])-float(r['current'+suffix]) for r in rows]
    print(suffix or 'closed', 'positive negative zero medianAbs min max', sum(d>0 for d in changes),
          sum(d<0 for d in changes), changes.count(0), median(map(abs,changes)), min(changes), max(changes))
print('HRV and recovery present',sum(bool(r['hrv']) for r in rows),sum(bool(r['recovery']) for r in rows))
for kind in dict.fromkeys(r['kind'] for r in rows):
    print(kind, round(median(float(r['civil'])-float(r['current']) for r in rows if r['kind']==kind),2))
