from pathlib import Path
import duckdb

ROOT = Path(__file__).resolve().parents[1]
DB = ROOT/'db'
OUT = ROOT/'results'

def connect():
    con = duckdb.connect(config={'threads':4, 'memory_limit':'4GB','max_temp_directory_size':'0B'})
    con.execute("set timezone='UTC'")
    for name in ['orders','users','subscribe','devices','adv_view_history','sessions','user_connection_logs','transactions','product','product_trial','mobile_version','advertising_ids']:
        header = name=='user_connection_logs'
        path = DB / (name + ('_*' if header else '') + '.csv')
        with (DB/'db_structure'/f'{name}.csv').open(encoding='utf-8-sig') as f:
            names = f.readline().strip().split(';')
        con.execute(f"""create view {name} as select * from read_csv('{str(path).replace("'","''")}',
                    delim=';', auto_detect=false, header={header}, columns={dict.fromkeys(names,'VARCHAR')},
                    quote='"', escape='"', filename=true, max_line_size=2000000)""")
    return con
