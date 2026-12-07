"""R24v2 clock evaluation. usage: evaluate_r24.py windows.json base.json candidate.json out.json"""
import json, sys
W = json.load(open(sys.argv[1])); B = json.load(open(sys.argv[2])); C = json.load(open(sys.argv[3]))
res = []; ok = True
def chk(name, cond, detail=None):
    global ok; ok &= bool(cond); res.append({'check': name, 'passed': bool(cond), 'detail': detail})
CORE = ['a2ClockOffsetMs', 'a2ClockResidualSpanMs', 'a2ClockResidualP95Ms', 'a2ClockDeviceAtQueryMs', 'a2ClockWindowCount', 'a2ClockHandlerLagMaxMs', 'a2ClockDistinctAgeMs']
def ref(w):
    o = w['originHost']; off = [s['device'] - (s['callbackHost'] - o) * 1000 for s in w['samples']]
    s = sorted(off); n = len(s); m = n // 2; med = (s[m - 1] + s[m]) / 2 if n % 2 == 0 else s[m]
    late = [i for i, x in enumerate(off) if med - x > 10.0]
    adj = any(b - a == 1 for a, b in zip(late, late[1:]))
    newest = bool(late) and late[-1] == n - 1
    deep = any(med - off[i] > 50.0 for i in late)
    ex = bool(late) and not adj and not newest and not deep and len(late) <= n // 4
    keep = sorted(x for i, x in enumerate(off) if not (ex and i in late))
    k = len(keep) // 2; center = (keep[k - 1] + keep[k]) / 2 if len(keep) % 2 == 0 else keep[k]
    return {'late': late, 'adjacent': adj, 'newest': newest, 'deep': deep, 'depths': [med - off[i] for i in late], 'excluded': len(late) if ex else 0, 'spread': keep[-1] - keep[0], 'center': center}
assert len(W) == len(B['replay']) == len(C['replay'])
trans = {'base_usable': 0, 'cand_usable': 0, 'fixed': 0, 'regressed': 0, 'identical_when_nothing_excluded': 0, 'excluded_windows': 0}
bad = {'regressed': [], 'ref_mismatch': [], 'not_identical': [], 'structure': []}
for w, b, c in zip(W, B['replay'], C['replay']):
    bv, cv = b['values'], c['values']; r = ref(w); n = len(w['samples'])
    bu, cu = b['status'] == 'usable', c['status'] == 'usable'
    trans['base_usable'] += bu; trans['cand_usable'] += cu; trans['fixed'] += (not bu) and cu
    if bu and not cu: trans['regressed'] += 1; bad['regressed'].append(w['label'])
    ex = int(cv.get('a2ClockDelayedDeliveryExcluded', -1))
    if ex != r['excluded'] or ('a2ClockResidualSpanMs' in cv and cv['a2ClockResidualSpanMs'] != r['spread']) or ('a2ClockOffsetMs' in cv and cv['a2ClockOffsetMs'] != r['center']):
        bad['ref_mismatch'].append({'label': w['label'], 'swift': [ex, cv.get('a2ClockResidualSpanMs'), cv.get('a2ClockOffsetMs')], 'ref': [r['excluded'], r['spread'], r['center']]})
    if ex > 0:
        trans['excluded_windows'] += 1
        if r['adjacent'] or r['newest'] or r['deep'] or ex > n // 4: bad['structure'].append(w['label'])
        if n - ex < 10 and c['status'] in ('usable',): bad['structure'].append(('usable-with-<10-remaining', w['label']))
    if ex == 0 and int(bv.get('a2ClockDelayedDeliveryExcluded', 0)) == 0:
        same = b['status'] == c['status'] and all(bv.get(k) == cv.get(k) for k in CORE)
        trans['identical_when_nothing_excluded'] += same
        if not same: bad['not_identical'].append(w['label'])
chk('replay: no window usable in R23 becomes unusable in R24', not bad['regressed'], bad['regressed'][:5])
chk('replay: Swift R24 == independent Python reference (excluded count, spread, center; exact)', not bad['ref_mismatch'], bad['ref_mismatch'][:5])
chk('replay: every exclusion is non-adjacent, never the newest, <= 50 ms deep, <= n/4; <10 remaining never usable', not bad['structure'], bad['structure'][:5])
chk('replay: windows with nothing excluded (R23 and R24) are identical in status and core values', not bad['not_identical'], bad['not_identical'][:5])
chk('replay: R24 fixes recorded refusals', trans['fixed'] > 0, trans)
exp = {'clean': 'usable', 'one-interior-delay': 'usable', 'two-delays': 'usable', 'delay-last-sample': 'unstableResidual', 'delay-first-sample': 'usable',
       'delay-30ms': 'usable', 'eight-isolated-delays': 'usable', 'nine-isolated-delays': 'unstableResidual', 'two-adjacent-delays': 'unstableResidual',
       'step-tail-6': 'unstableResidual', 'upward-15': 'unstableResidual', 'delay-9ms-not-candidate': 'usable', 'lag60ms-delayedHandler': 'delayedHandler',
       'ten-samples-one-delay': 'warming', 'second-newest-late': 'usable', 'pause-500-newest': 'unstableResidual',
       'interior-45ms-cadence100': 'usable', 'interior-60ms-cadence100-too-deep': 'unstableResidual', 'newest-late-plus-interior': 'unstableResidual'}
cs = {x['case']: x for x in C['synthetic']}; bs = {x['case']: x for x in B['synthetic']}
for k, e in exp.items():
    chk(f'synthetic {k} == {e}', cs[k]['status'] == e, {'candidate': cs[k]['status'], 'base': bs[k]['status'], 'excluded': cs[k]['values'].get('a2ClockDelayedDeliveryExcluded')})
wj = cs['delays-plus-wide-jitter']
chk('synthetic delays-plus-wide-jitter: usable only if remaining spread <= 10', (wj['status'] == 'usable') == (wj['values']['a2ClockResidualSpanMs'] <= 10.0), {'status': wj['status'], 'spread': wj['values']['a2ClockResidualSpanMs']})
chk('synthetic clean: identical to R23', cs['clean']['status'] == bs['clean']['status'] and all(cs['clean']['values'].get(k) == bs['clean']['values'].get(k) for k in CORE))
pc, pb = C['property'], B['property']
chk('property: 1..8 isolated late samples (13-18 ms) -> usable 500/500', pc.get('isolated-usable') == 500, pc)
chk('property: runs of 2..6 consecutive low samples never usable', pc.get('run-usable', 0) == 0, pc)
chk('property: upward excursion never usable', pc.get('up-usable', 0) == 0, pc)
chk('property: late newest sample never usable', pc.get('newest-usable', 0) == 0 and sum(v for k, v in pc.items() if k.startswith('newest-')) == 500, pc)
chk('property: clean windows usable 500/500 in both', pc.get('clean-usable') == pb.get('clean-usable') == 500, pb)
json.dump({'passed': ok, 'transitions': trans, 'checks': res}, open(sys.argv[4], 'x'), indent=1)
print('PASSED' if ok else 'FAILED', sum(r['passed'] for r in res), '/', len(res)); print('transitions', trans)
for r in res:
    if not r['passed']: print('FAIL', r)
