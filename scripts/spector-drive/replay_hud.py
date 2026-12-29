"""Generate the diagnostic video overlay. It is not a SwiftUI capture."""
import csv,sys
print("""[Script Info]
ScriptType: v4.00+
PlayResX: 720
PlayResY: 1280
ScaledBorderAndShadow: yes
WrapStyle: 2

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Label,DejaVu Sans,24,&H00FFFFFF,&H00FFFFFF,&H00000000,&H82000000,0,0,0,0,100,100,0,0,1,0,0,7,0,0,0,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text""")
def stamp(i):
 n=round(i*100/30)
 return f'0:00:{n//100:02d}.{n%100:02d}'
def event(layer,start,end,attrs,value):
 print(f'Dialogue: {layer},{stamp(start)},{stamp(end)},Label,,0,0,0,,{{{attrs}}}{value}')
def box(x,y,w,h,c='171B20',a='00',i=0,j=480):
 event(0,i,j,fr'\pos({x},{y})\p1\1c&H{c}&\1a&H{a}&',f'm 0 0 l {w} 0 {w} {h} 0 {h} 0 0')
def label(x,y,s,value,i=0,j=480,anchor=7,c='FFFFFF',b=0):
 event(1,i,j,fr'\an{anchor}\pos({x},{y})\fs{s}\b{b}\1c&H{c}&',value)
for k in range(75):
 box(0,1120+k*2,720,2,'120D09',f'{round(255-210*(k/74)**.57):02X}')
for k in range(55):
 box(0,k*2,720,2,'160D08',f'{round(255-145*(1-k/54)**1.3):02X}')
box(0,1270,720,10,'120D09','2D')
label(37,28,29,'S P E C T O R    /    DRIVE',b=1)
label(683,30,24,'ALULA    01',anchor=9)
label(38,1222,23,'км/ч',c='D1D4D5')
label(212,1222,23,'передача',c='D1D4D5')
label(682,1222,23,'об/мин',anchor=9,c='D1D4D5')
box(38,1258,644,4,'D1D4D5','A0')
with open(sys.argv[1],encoding='utf8') as f: rows=list(csv.DictReader(f))
for i,raw in enumerate(rows[::2]):
 r={k:float(x)for k,x in raw.items()}
 label(36,1150,68,round(r['kmh']),i,i+1,b=1)
 label(210,1150,68,'D'+raw['gear'],i,i+1,b=1)
 label(685,1150,68,str(round(r['rpm']/10)*10),i,i+1,9,b=1)
 box(38,1258,round(644*r['rpm']/7000),4,'82E8FE' if r['rpm']>5200 else 'FFFFFF','00',i,i+1)
