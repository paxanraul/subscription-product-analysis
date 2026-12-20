"""Recompute all aggregates from the local dump. No raw identifiers in exports."""
import csv
import time
from source import connect, OUT, ROOT
from incidents import collect

def run(con, script):
    blocks = (ROOT/'analysis'/script).read_text(encoding='utf-8').split('-- export ')
    con.execute(blocks[0])
    for block in blocks[1:]:
        name, sql = block.strip().split('\n', 1)
        result = con.execute(sql)
        header = [field[0] for field in result.description]
        rows = result.fetchall()
        assert rows and not {'uid','user_id','token','device_id','id'} & set(header), name
        with (OUT/f'{name}.csv').open('w', encoding='utf-8', newline='') as f:
            writer = csv.writer(f,lineterminator='\n')
            writer.writerow(header)
            writer.writerows(rows)
        print(name,len(rows),flush=True)

if __name__ == '__main__':
    OUT.mkdir(exist_ok=True)
    t = time.monotonic()
    con = connect()
    run(con, 'server.sql')
    collect(con)
    run(con, 'incidents.sql')
    print(f'Done in {time.monotonic()-t:.1f} s')
