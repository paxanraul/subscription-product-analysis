"""Read nested ZIP files locally. Keep only allowlisted event types and counters."""
from collections import Counter, defaultdict
from datetime import datetime
import io
import re
from zipfile import ZipFile, BadZipFile
from source import DB

EVENTS = {
    b'Starting vpn': 'start', b'VPN successfully turned on in': 'ok',
    b'Error getting server config:': 'config',
    b'Exception occurred while starting the VPN': 'exception',
    b'connect failed: WebSocketChannelException: SocketException: Failed host lookup': 'dns',
    b'[RewardedAdManager.listener] Ad shown': 'ad',
    b'[TrafficLimitBloc] Ad reward granted: true': 'reward',
    b'[TrafficLimitBloc] Failed to complete rewarded flow': 'reward_error',
    b'[TrafficLimitBloc] Traffic info changed:': 'traffic',
    b'User logged out successfully': 'logout',
    b'[UiEventQueueCubit] Processing event: TrialSubPage': 'trial_page',
    b'Running on Os.': 'os',
}
# Filter bytes before decoding. A capture can contain months of unrelated messages.
FILTER = re.compile(b'|'.join(map(re.escape, EVENTS)))
STAMP = re.compile(rb'(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?)  \[[IEWD]\]  ')
TRAFFIC = re.compile(rb'(\d+) bytes limit, (\d+) bytes used')

def events(file):
    for line in file:
        match = FILTER.search(line)
        if not match:
            continue
        stamp = STAMP.search(line, 0, 130)
        if not stamp or stamp.end()!=match.start():
            continue
        kind = EVENTS[match[0]]
        if kind == 'start' and not line.startswith(b'[Main]'):
            continue  # second, lower-level Starting vpn in VpnBloc
        if kind == 'traffic':
            pair = TRAFFIC.search(line)
            if not pair or int(pair[1]) == 0:
                continue
            kind = (int(pair[1]), int(pair[2]))
        elif kind == 'config' and b'status=400,' in line:
            kind = 'config400'
        elif kind == 'exception' and b'vpn_worker exited' in line:
            kind = 'worker'
        elif kind == 'exception' and b'TimeoutException' in line:
            kind = 'timeout'
        elif kind == 'os':
            kind = 'os_' + line[match.end():].split(b';')[0].decode('ascii','ignore')[:15]
        yield datetime.fromisoformat(stamp[1].decode()), kind

def parse():
    counts = Counter()
    captures = defaultdict(list)
    with ZipFile(DB/'logs.zip') as archive:
        for member in archive.infolist():
            if member.filename.endswith('.zip'):
                captures[int(member.filename.split('/')[1])].append(member)
        for uid, members in captures.items():
            runs = defaultdict(set)
            seen = set()
            for member in members:
                counts['archives'] += 1
                try:
                    with ZipFile(io.BytesIO(archive.read(member))) as inner:
                        for f in inner.infolist():
                            if not f.filename.endswith('.log'):
                                continue
                            counts['log_files'] += 1
                            key = f.filename, f.CRC, f.file_size
                            if key in seen:
                                continue
                            seen.add(key)
                            with inner.open(f) as stream:
                                runs[f.filename].update(events(stream))
                except BadZipFile:
                    counts['broken_archives'] += 1
            counts['unique_files'] += len(seen)
            yield uid, runs
    print(dict(counts), flush=True)
    return counts

def collect(con):
    folders, attempts, samples = [], [], []
    source = parse()
    while True:
        try:
            uid, runs = next(source)
        except StopIteration as stop:
            stats = stop.value
            break
        tags = Counter()
        last_logout = None
        for run in runs.values():
            dns = previous = started = last_logout = None
            for ts, kind in sorted(run, key=lambda x:x[0]):
                if isinstance(kind, tuple):
                    samples.append((uid, ts, *kind))
                    continue
                tags[kind] += 1
                if kind == 'logout':
                    last_logout = ts
                if kind == 'trial_page' and last_logout and (ts-last_logout).total_seconds()<=3600:
                    tags['switch'] += 1
                if kind == 'dns':
                    dns = ts
                if kind == 'start':
                    if started is not None:
                        attempts.append((*started,'unknown',None))
                    retry = previous[1] if previous and (ts-previous[0]).total_seconds()<=60 else 'none'
                    started = [uid, ts, dns is not None and (ts-dns).total_seconds()<=60, retry, False]
                    previous = None
                if started is None:
                    continue
                elapsed = (ts-started[1]).total_seconds()
                if kind == 'ad' and elapsed <= 120:
                    started[-1] = True
                if kind in ('ok','config','config400','worker','timeout','exception'):
                    if elapsed <= 120:
                        attempts.append((*started,kind,elapsed))
                        previous = ts,kind
                    else:
                        attempts.append((*started,'unknown',None))
                    started = None
            if started is not None:
                attempts.append((*started,'unknown',None))
        folders.append((uid,len(runs),tags['os_android']>0,tags['os_ios']>0,
                        tags['dns'],tags['reward'],tags['reward_error'],tags['logout'],tags['trial_page'],tags['switch']))
    tables = [
        ('zip_stats','metric varchar, n int',list(stats.items())),
        ('folders','uid int, logs int, android bool, ios bool, dns int, rewards int, reward_errors int, logouts int, trial_pages int, switches int',folders),
        ('attempts','uid int, ts timestamp, dns bool, retry varchar, ad bool, outcome varchar, seconds double',attempts),
        ('samples','uid int, ts timestamp, lim bigint, used bigint',samples),
    ]
    for name, schema, rows in tables:
        con.execute(f'create table {name} ({schema})')
        if rows:
            fields = ','.join(['unnest(?)'] * len(rows[0]))
            con.execute(f"insert into {name} select {fields}", [list(col) for col in zip(*rows)])
        print(name,len(rows),flush=True)
