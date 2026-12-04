import html,io,os,re,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2];APP=ROOT/'ashell-port-installer/app'
sys.path[:0]=[str(APP),str(APP/'vendor')]
import mirsa_progress as ui
OUT=ROOT/'docs/reviews/ashell-terminal-dec4';OUT.mkdir(parents=True,exist_ok=True)
class Terminal(io.StringIO):
 encoding='utf-8'
 def isatty(self):return True

def svg(lines,path):
 # Exact SGR text fragments from renderer, not a re-created design/mockup.
 # Native terminal Arabic shaping can differ from this SVG viewer rendering.
 parts=['<svg xmlns="http://www.w3.org/2000/svg" width="620" height="%d">' % (len(lines)*23+36),'<rect width="100%" height="100%" fill="#08070d"/>','<g font-family="Liberation Mono, monospace" font-size="18" xml:space="preserve">']
 for y,line in enumerate(lines):
  color='#eeeeee';frags=[];pos=0;cell=0
  for m in re.finditer(r'\x1b\[([0-9;]*)m',line):
   text=line[pos:m.start()]
   if text:
    frags.append('<tspan x="%s" fill="%s">%s</tspan>' % (18+cell*10.8,color,html.escape(text)))
    cell+=ui.visible_width(text)
   codes=m.group(1).split(';')
   if codes[:2]==['38','2'] and len(codes)==5: color='#%02x%02x%02x'%tuple(map(int,codes[2:]))
   elif codes==['0']:color='#eeeeee'
   pos=m.end()
  if line[pos:]:frags.append('<tspan x="%s" fill="%s">%s</tspan>'%(18+cell*10.8,color,html.escape(line[pos:])))
  parts.append('<text x="18" y="%d">%s</text>'%(26+y*23,''.join(frags)))
 parts+=['</g></svg>'];path.write_text('\n'.join(parts))
for lang in ('en','ar','de','ku','ckb'):
 for scenario in ('upload68','waiting','failed','success'):
  os.environ['MIRSA_LANG']=lang
  b=ui.Dashboard(out=Terminal(),size=lambda:os.terminal_size((39,80)),mode='true',unicode=True,clock=lambda:10)
  for s in b.steps[:6]:s.state='done';s.started=1;s.ended=2
  s=b.find('upload');s.state='current';s.started=2;s.fraction=.68;b.current=s
  if scenario=='waiting':s.fraction=None;s.estimated=True
  if scenario=='failed':s.state='failed';s.fraction=None;b.closed=True
  if scenario=='success':
   for s in b.steps:s.state='done';s.started=1;s.ended=2
   b.closed=True;b.current=None
  lines=b.logo()+b.box()
  name=OUT/(lang+'-'+scenario)
  name.with_suffix('.ans').write_text('\n'.join(lines)+'\n')
  name.with_suffix('.txt').write_text(ui._ANSI.sub('','\n'.join(lines))+'\n')
  svg(lines,name.with_suffix('.svg'))
print(OUT)
