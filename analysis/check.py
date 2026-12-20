"""Integrity checks and regression values for the supplied September snapshot."""
from pathlib import Path
import csv
import re
from source import OUT, ROOT

def rows(name):
    with (OUT / f'{name}.csv').open(encoding='utf-8') as file:
        return list(csv.DictReader(file))

def one(name, **filters):
    result, = [r for r in rows(name) if all(r[k]==v for k,v in filters.items())]
    return result

def total(name, field):
    return sum(int(r[field]) for r in rows(name))

def check():
    expected = set()
    for path in (ROOT / 'analysis').glob('*.sql'):
        expected.update(re.findall('^-- export (\\w+)', path.read_text(), re.M))
    assert expected == {path.stem for path in OUT.glob('*.csv')}
    for name in expected:
        data = rows(name)
        assert not set(data[0]).intersection({'id','uid','user_id','ip_address','token','device_id','email'})
        assert not re.search(r'[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-',str(data))
    q = one('quality')
    assert int(q['paid_orders']) == int(q['confirmed'])+int(q['excluded']) == 69942
    assert total('coverage','events') == int(one('joins',src='links')['events']) == 22750410
    assert total('coverage','events')-total('coverage','no_subscription')-total('coverage','sub_matched') == 38
    assert total('plans','first_buyers') == int(one('purchase_paths',route='total')['buyers']) == 19283
    assert total('purchase_paths','buyers') == 2*19283
    assert int(one('purchase_paths',route='no_trial')['buyers']) == 6701
    assert total('free_split','observed') == int(one('free_days',route='total')['observed']) == 4835
    assert int(one('trial_peak')['after_trial']) == total('plans','following_trial') == 12437
    assert int(one('trial_risk')['strict_pairs']) == 45
    for r in rows('lite_followup'):
        assert sum(int(r[k]) for k in ['repeat_buyers','no_next_order','failed_no_success','other_no_success']) == int(r['buyers'])
        assert int(r['only_pending_no_tx']) <= int(r['other_no_success'])
    assert int(one('lite_followup',ym='2026-05')['only_pending_no_tx']) == 864
    assert one('incidents')['matched'] == one('incidents')['folders'] == '787'
    assert total('outcomes','attempts') == total('retries','attempts') == total('ad_delay','attempts') == 59030
    assert total('retries','success') == int(one('outcomes',outcome='ok')['attempts'])
    assert total('retries','error_400') == int(one('outcomes',outcome='config400')['attempts'])
    assert total('retries','timeouts') == int(one('outcomes',outcome='timeout')['attempts'])
    assert int(one('retries',context='after_400')['error_400']) == 1230
    assert int(one('retries',context='after_timeout')['timeouts']) == 209
    assert int(one('traffic_days')['accounts']) == int(one('traffic_coverage')['never_paid']) == 78
    assert all(int(r['user_days'])==421 for r in rows('limits'))
    counts = [int(r['reached']) for r in rows('limits')]
    assert counts==sorted(counts,reverse=True) and counts[2]==142
    assert total('months','covered_28')==0
    print(f'OK · {len(expected)} aggregate files checked')

if __name__ == '__main__':
    check()
