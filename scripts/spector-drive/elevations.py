"""Editable technical views. C++17, Python, NumPy, SciPy, Matplotlib and ContourPy.
Run from the repository root with: python3 scripts/spector-drive/elevations.py output.svg
"""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory
import sys
import numpy as np
from contourpy import contour_generator
from matplotlib.path import Path as Curve
from scipy.ndimage import gaussian_filter, binary_fill_holes
from asset_layout import unpack

D=Path(__file__).resolve().parent
R=D.parents[1]/'Spector/Resources/SpectorDrive'
raw=unpack('car.bin',(R/'car.bin').read_bytes())
raw+=(R/'logo.rgba').read_bytes()[3::4]
lines=[]
add=lines.append
add("""<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="1150" viewBox="0 0 1600 1150">
<title>SPECTOR Comfort · Проекции игровой модели</title>
<desc>Ортографические виды кузова в одном масштабе. Габариты вычислены по модели Comfort 03. Единицы — миллиметры.</desc>
<rect width="1600" height="1150" fill="#F3F5F7"/>
<style>text{font-family:Inter,Arial,sans-serif;fill:#192737;font-variant-numeric:tabular-nums} .number{font-size:19px;font-weight:500} .small{font-size:17px;letter-spacing:1.7px;fill:#526579} .guide{stroke:#8394A3;stroke-width:1;fill:none} .dim{stroke:#334456;stroke-width:1.25;fill:none}</style>
<text x="59" y="65" font-size="29" font-weight="700" letter-spacing="3">SPECTOR</text>
<text x="262" y="65" font-size="29" font-weight="400">Comfort</text>
<text x="1540" text-anchor="end" y="62" class="small">DRIVE   /   03     •     ПРОЕКЦИИ 3D-МОДЕЛИ</text>
<path d="M60 94H1540 M60 1074H1540" stroke="#B6C1CB"/>
<text x="60" y="1116" class="number">Размеры игровой модели в мм. Ширина указана с зеркалами.</text>
<text x="1540" y="1116" text-anchor="end" class="small">1 М</text>
<path d="M1282 1108h200 M1282 1099v18 M1482 1099v18 M1382 1104v8" fill="none" stroke="#192737" stroke-width="2"/>
""")
def dimension(left,right,y,label,guide,top=False):
    add(f'<path class="guide" d="M{left} {guide}V{y+(-8 if top else 8)}M{right} {guide}V{y+(-8 if top else 8)}"/>')
    add(f'<path class="dim" d="M{left} {y}H{right}M{left-4} {y+5}l8 -10 M{right-4} {y+5}l8 -10"/>')
    mid=(left+right)*.5
    add(f'<rect x="{mid-39}" y="{y-13}" width="78" height="26" fill="#F3F5F7"/><text x="{mid}" y="{y+6}" text-anchor="middle" class="number">{label}</text>')
def paths(mask,sigma,minArea):
    blurred=gaussian_filter(mask.astype('f'),sigma)
    output=contour_generator(z=blurred).lines(.5)
    pieces=[]
    for ring in output:
        x,y=ring.T
        if len(x)<6 or abs(np.dot(x,np.roll(y,1))-np.dot(y,np.roll(x,1)))<2*minArea:continue
        c=Curve(ring/4.)
        c.simplify_threshold=.19
        pts=c.cleaned(simplify=True).vertices[:-2]
        if len(pts)>2:pieces.append('M'+' '.join(f'{a:.2f},{b:.2f}' for a,b in pts)+'Z')
    return ''.join(pieces)
with TemporaryDirectory() as tmp:
    exe=Path(tmp)/'project'
    run(['c++','-std=c++17','-O3',D/'elevation.cpp','-o',exe],check=True)
    for i,(name,title,cx,cy) in enumerate([('side','ПРОФИЛЬ',540,335),('top','СВЕРХУ',540,812),('front','СПЕРЕДИ',1308,335),('rear','СЗАДИ',1308,812)]):
        w=3904 if i<2 else 1920
        h=1920 if i==1 else 1280
        out=run([exe,str(i),str(w),str(h),'800'],input=raw,capture_output=True,check=True).stdout
        tags=np.frombuffer(out,'u1').reshape(h,w)
        assert tags.any() and not (tags[[0,-1]].any() or tags[:,[0,-1]].any())
        add(f'<g id="{name}" transform="translate({cx-w/8} {cy-h/8})" fill-rule="evenodd" stroke-linejoin="round">')
        silhouette=paths(binary_fill_holes(tags>0),1.42,8)
        add(f'<path id="{name}-silhouette" fill="#fff" stroke="#172634" stroke-width="2.7" d="{silhouette}"/>')
        for k,color in [(7,'#283644'),(2,'#96A9BC'),(3,'#172634'),(4,'#ABBBC8'),(5,'#A64439'),(6,'#5191AF')]:
            d=paths(tags==k,.68,4.2)
            if d:add(f'<path fill="{color}" d="{d}"/>')
        add('</g>')
        print(name, 'projection',w,h,'contour characters',len(silhouette))
dimension(74.5,1005.5,143,'4 655',328,True)
dimension(1077.67,1538.33,143,'2 303',326,True)
dimension(223.8,816.2,527,'2 962',494)
add("""<path d="M59 483H1014 M1063 483H1550 M1063 960H1550" class="guide"/>
<path class="dim" d="M1042 187.4V483 M1037 192l10 -10M1037 488l10 -10"/>
<rect x="1024" y="300" width="35" height="70" fill="#F3F5F7"/>
<text transform="translate(1049 335) rotate(-90)" class="number" text-anchor="middle">1 478</text>
<text x="72" y="540" class="small">СЛЕВА</text><text x="1078" y="540" class="small">СПЕРЕДИ</text>
<text x="72" y="1036" class="small">СВЕРХУ</text><text x="1078" y="1036" class="small">СЗАДИ</text>
</svg>""")
Path(sys.argv[1]).write_text('\n'.join(lines),encoding='utf8')
