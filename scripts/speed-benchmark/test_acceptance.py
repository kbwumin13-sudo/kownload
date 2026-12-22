import unittest
from acceptance import score


def fixture(kind='bt'):
    bt = kind == 'bt'
    plan = dict(kind=kind, variants=['old', 'new'] if bt else ['new'], route='r', cases=[])
    rows = []
    for group in (['popular', 'weak', 'multi'] if bt else
                  ['small', 'medium', 'large', 'folder', 'authorization']):
        for i in range(4):
            key = group + str(i)
            plan['cases'].append(dict(caseId=key, group=group, deadlineMs=120000, bytes=1 << 30,
                                      input='torrent' if i else 'magnet', windows=[0, 1] if bt else [0]))
            for window in plan['cases'][-1]['windows']:
                order = plan['variants'][::-1] if window else plan['variants']
                for n, v in enumerate(order):
                    rows.append(dict(caseId=key, variant=v, window=window, order=n, route='r',
                                     elapsedMs=80000 if v == 'new' else 100000, firstMs=1000,
                                     outcome='done', verifiedBytes=1 << 30, integrity=True,
                                     allMembers=True, unexpectedWrites=0, manualActions=0,
                                     date='2026-12-2' + str(i % 2)))
    return plan, rows


class MatrixTests(unittest.TestCase):
    def test_pairs(self):
        p, rows = fixture()
        self.assertEqual(score(p, rows)['status'], 'pass')
        self.assertEqual(score(p, rows[:-1])['status'], 'insufficient')
        rows[1]['integrity'] = False
        result = score(p, rows)
        self.assertEqual(result['status'], 'fail')
        self.assertEqual(result['failures']['candidate'], 1)
        for row in rows[:10]:
            row['outcome'] = 'timeout'
        self.assertEqual(score(p, rows)['status'], 'insufficient')

    def test_safety_overrides_success_rate(self):
        p, rows = fixture('quark')
        rows[1]['unexpectedWrites'] = 1
        self.assertEqual(score(p, rows)['status'], 'fail')
        p, rows = fixture('bt')
        for row in rows[:2]:
            row['integrity'] = False
        self.assertEqual(score(p, rows)['status'], 'fail')

    def test_no_replacement(self):
        p, rows = fixture()
        with self.assertRaises(ValueError):
            score(p, rows + rows[:1])
        rows[-1]['order'] = 0
        with self.assertRaises(ValueError):
            score(p, rows)

    def test_one_intent_per_batch(self):
        p, rows = fixture('baidu')
        rows[0]['manualActions'] = 1
        self.assertEqual(score(p, rows)['status'], 'pass')
        rows[1]['allMembers'] = False
        self.assertEqual(score(p, rows)['status'], 'fail')
        for r in rows:
            r['date'] = '2026-12-20'
        self.assertEqual(score(p, rows)['status'], 'insufficient')

    def test_day_waiver_preserves_observed_sample_and_safety_gates(self):
        p, rows = fixture('quark')
        for row in rows:
            row['date'] = '2026-12-22'
        p['acceptSingleDay'] = True
        report = score(p, rows)
        self.assertEqual(report['status'], 'pass')
        self.assertEqual(report['observedDays'], 1)
        self.assertEqual(report['dayRequirement'], 'waived')
        self.assertEqual(score(p, rows[:-1])['status'], 'insufficient')
        rows[0]['unexpectedWrites'] = 1
        self.assertEqual(score(p, rows)['status'], 'fail')
        p, rows = fixture()
        p['acceptSingleDay'] = True
        self.assertEqual(score(p, rows[::2])['status'], 'insufficient')
