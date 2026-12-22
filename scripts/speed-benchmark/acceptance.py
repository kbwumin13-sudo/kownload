"""Score the frozen Kownload public BT and drive matrices without collecting URLs."""
import argparse
from collections import Counter, defaultdict
from datetime import date
import json
import math
from pathlib import Path
import random
from statistics import median


def require(condition, message):
    if not condition:
        raise ValueError(message)


def positive(value):
    return type(value) in (int, float) and math.isfinite(value) and value > 0


def percentile(values, q):
    return sorted(values)[math.ceil(len(values) * q) - 1]


def interval(groups):
    # Keep both time windows for a resource together during resampling.
    rng = random.Random(73)
    samples = []
    for _ in range(4000):
        sample = [v for group in rng.choices(groups, k=len(groups)) for v in group]
        if sample:
            samples.append(median(sample))
    return [percentile(samples, q) for q in (.025, .975)] if samples else None


def score(plan, runs):
    cases = {c['caseId']: c for c in plan['cases']}
    require(len(cases) == len(plan['cases']) and cases, 'duplicate or missing case')
    bt = plan['kind'] == 'bt'
    require(bt or plan['kind'] in ('baidu', 'quark'), 'unsupported matrix')
    variants = plan['variants']
    require(len(set(variants)) == len(variants) == (2 if bt else 1), 'wrong variants')
    slots = {}
    for key, case in cases.items():
        require(positive(case['deadlineMs']) and positive(case['bytes']), 'invalid target')
        require(len(case['windows']) == (2 if bt else 1) and
                len(set(case['windows'])) == len(case['windows']), 'invalid windows')
        for i, window in enumerate(case['windows']):
            order = variants if i == 0 else variants[::-1]
            for pos, variant in enumerate(order):
                slots[key, window, variant] = pos
    rows = {}
    dates = set()
    violations = Counter()
    counts = {v: Counter() for v in variants}
    times = defaultdict(list)
    for r in runs:
        v = r['variant']
        k = r['caseId'], r['window'], v
        require(k in slots and k not in rows, 'unexpected or repeated attempt')
        c = cases[k[0]]
        require(r['route'] == plan['route'] and r['order'] == slots[k], 'route/order mismatch')
        require(positive(r['elapsedMs']), 'invalid time')
        first = r.get('firstMs')
        require(first is None or (positive(first) and first <= r['elapsedMs']), 'invalid first payload')
        intact = r['verifiedBytes'] == c['bytes'] and r['integrity'] is True
        if r['outcome'] == 'done' and not intact:
            violations[v] += 1
        verified = r['outcome'] == 'done' and intact and r['elapsedMs'] <= c['deadlineMs']
        rows[k] = verified, r['elapsedMs']
        counts[v]['attempted'] += 1
        counts[v]['verified'] += int(verified)
        counts[v]['started60'] += int(first is not None and first <= 60000)
        times[v].append(r['elapsedMs'] if verified else c['deadlineMs'])
        if not bt:
            dates.add(date.fromisoformat(r['date']))
            if r['unexpectedWrites'] != 0:
                violations[v] += 1
            counts[v]['automatic'] += int(verified and r['manualActions'] == 0
                                           and r['allMembers'] is True and r['unexpectedWrites'] == 0)
    result = dict(expected=len(slots), missing=len(slots) - len(rows), variants=counts,
                  violations=violations, status='insufficient')
    # A single false success or unexpected drive write stops release even
    # if the remaining attempts would yield an acceptable success rate.
    if violations[variants[-1]]:
        result['status'] = 'fail'
    groups = Counter(c['group'] for c in cases.values())
    if not bt:
        accepted = plan.get('acceptSingleDay') is True
        result.update(observedDays=len(dates), dayRequirement=(
            'observed' if len(dates) >= 2 else 'waived' if accepted else 'insufficient'))
        full = (groups == {g: 4 for g in ('small', 'medium', 'large', 'folder', 'authorization')}
                and sum(c['group'] == 'large' and c['bytes'] >= 1 << 30 for c in cases.values()) >= 2
                and (accepted or len(dates) >= 2))
        if full and not result['missing'] and not violations[variants[0]]:
            result['status'] = 'pass' if counts[variants[0]]['automatic'] >= 19 else 'fail'
        return result
    a, b = variants
    paired, missed = [], Counter()
    for key, c in cases.items():
        gains = []
        for w in c['windows']:
            if (key, w, a) not in rows or (key, w, b) not in rows:
                continue
            (ok_a, ta), (ok_b, tb) = (rows[key, w, v] for v in variants)
            if ok_a and ok_b:
                gains.append(1 - tb / ta)
            else:
                missed['both' if not (ok_a or ok_b) else 'candidate' if ok_a else 'baseline'] += 1
        paired.append(gains)
    gains = [v for group in paired for v in group]
    result.update(pairs=len(gains), failures=missed, medianGain=median(gains) if gains else None,
                  ci95=interval(paired) if gains else None,
                  deadlineP90Ms={v: percentile(x, .9) for v, x in times.items()},
                  deadlineMedianMs={v: median(x) for v, x in times.items()})
    if (not violations[b] and groups == {'popular': 4, 'weak': 4, 'multi': 4} and not result['missing']
            and len(gains) >= 20 and {'magnet', 'torrent'} <= {c['input'] for c in cases.values()}):
        passes = (result['medianGain'] >= .15 and result['ci95'][0] > 0
                  and counts[b]['verified'] >= counts[a]['verified']
                  and counts[b]['started60'] >= counts[a]['started60']
                  and result['deadlineP90Ms'][b] <= 1.1 * result['deadlineP90Ms'][a])
        result['status'] = 'pass' if passes else 'fail'
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifest', type=Path)
    parser.add_argument('runs', type=Path)
    args = parser.parse_args()
    print(json.dumps(score(json.loads(args.manifest.read_text()),
                           [json.loads(line) for line in args.runs.read_text().splitlines()]), indent=2))
