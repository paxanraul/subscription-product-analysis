"""Build a self-contained, offline reader with the supporting aggregate tables."""
from html import escape
import csv
import re
import markdown
from source import OUT, ROOT
from check import check

labels = ['Покупка без триала','Бесплатный период','Граница триала','Повторные триалы',
          'Дневной лимит','Месячный лимит','Повтор HTTP 400','Тайм-аут запуска',
          'Задержка при рекламе','Возврат после рекламы','Неудачная оплата','Продления Lite','Методика']
topics = {1:'Путь к подписке',5:'Трафик',7:'Клиентский опыт',11:'Платежи',13:'Источники'}

def embed(match):
    path = OUT / match[1]
    with path.open(encoding='utf-8') as file:
        header, *rows = list(csv.reader(file))
    head = ''.join(f'<th>{escape(col)}</th>' for col in header)
    lines = ''.join('<tr>'+''.join(f'<td>{escape(v) or "—"}</td>' for v in row)+'</tr>' for row in rows)
    # Narrow tables with numerous fields are easier to inspect vertically.
    if len(header)>5 and len(rows)<=5:
        head = '<th>Поле</th>'+''.join(f'<th>{i+1}</th>' for i in range(len(rows)))
        lines = ''.join(f'<tr><td>{escape(key)}</td>'+''.join(f'<td>{escape(r[i]) or "—"}</td>' for r in rows)+'</tr>' for i,key in enumerate(header))
    return f'<details><summary>{match[2]}</summary><div class="scroll"><table><thead><tr>{head}</tr></thead><tbody>{lines}</tbody></table></div><small>{path.name}</small></details>'

def mark_rate(match):
    value=float(match[2].replace(',','.'))
    return f'<td class="rate" style="text-align:right;--pct:{value}%">{match[2]}%</td>'

def render():
    check()
    raw = (ROOT/'REPORT.md').read_text(encoding='utf-8')
    content = markdown.markdown(raw, extensions=['tables'])
    content = re.sub(r'<td([^>]*)>([0-9]+,[0-9]+)%</td>',mark_rate, content)
    content = content.replace('<table>', '<div class="scroll"><table>').replace('</table>', '</table></div>')
    parts = content.split('<h2>')
    parts[0] = parts[0].replace('class="scroll"','class="scroll overview"')
    assert len(parts)==len(labels)+1
    lead, intro = parts[0].split('</h1>')
    nav, sections = '', ''
    for i, (name, part) in enumerate(zip(labels,parts[1:]),1):
        if i in topics:
            nav += f'<small>{topics[i]}</small>'
        nav += f'<a href="#h{i}"><span>{i:02}</span>{name}</a>'
        title,body = part.split('</h2>')
        title = re.sub(r'^\d+\. ', '', title)
        body, refs = body.rsplit('<p><a href=',1)
        links = re.sub(r'<a href="results/([\w]+\.csv)">([^<]+)</a>',embed,'<a href='+refs.strip()[:-4]).replace(' · ','')
        assert 'href=' not in links
        sections+=f'<section id="h{i}"><div class="num">{"Гипотеза " + str(i).zfill(2) if i<13 else "Приложение"}</div><h2>{title}</h2>{body}<aside><small>Проверить расчёты</small>{links}</aside></section>'
    template = (ROOT/'analysis'/'template.html').read_text(encoding='utf-8')
    page = template.replace('@@NAV@@',nav).replace('@@LEAD@@',lead+'</h1>').replace('@@INTRO@@',intro).replace('@@MAIN@@',sections)
    assert page.count('<details>')==raw.count('](results/') and '@@' not in page
    (ROOT/'report.html').write_text(page, encoding='utf-8')
    print('report.html ·',page.count('<details>'),'supporting tables')

if __name__ == '__main__':
    render()
