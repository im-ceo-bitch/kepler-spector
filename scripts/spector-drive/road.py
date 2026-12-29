"""AlUla roadside. Coordinates in metres. +Y follows the route, +Z up."""
import numpy as np, math, random, struct
from math import sin,cos,pi,sqrt
from pathlib import Path
from scipy.ndimage import gaussian_filter
R=random.Random(739)
rnd=R.uniform
V=[]; I=[]
from corridor import center, slope
def terrain(x,y):
 d=abs(x-center(y));f=min(1,max(0,(d-9)/10))
 return -.09+min(5,max(0,d-20)*.065)+f*(.48*sin(.28*x+.15*y)+.42*sin(.13*x-.27*y)+.14*cos(.7*x+.21*y)+.11*sin(.6*x-.45*y))
def unit(n):
 r=sqrt(sum(k*k for k in n)) or 1
 return tuple(k/r for k in n)
def add(p,n,c,k,uv=(0,0)):
 V.append((*p,*n,*c,k,*uv));return len(V)-1
def quad(a,b,c,d):I.extend([a,b,c,c,d,a])
def face(p,c,k=22,uv=None):
 n=unit(np.cross(np.subtract(p[1],p[0]),np.subtract(p[2],p[0])))
 quad(*(add(t,n,c,k,(0,0) if uv is None else uv[i]) for i,t in enumerate(p)))
def box(p,w,h,d,c,q=0):
 x,y,z=p
 def pos(a,b,t):return (x+cos(q)*a-sin(q)*b,y+sin(q)*a+cos(q)*b,z+t)
 pts=[pos(a*w*.5,b*h*.5,t) for t in [0,d] for a,b in [(-1,-1),(1,-1),(1,1),(-1,1)]]
 for i in range(4):
  j=(i+1)%4
  face([pts[k] for k in [i,j,j+4,i+4]],c)
 face(pts[4:],c)
def tangent(y):return math.atan(slope(y))
def tint(c,a):return tuple(min(1,max(0,x*a)) for x in c)
def smooth(x):
 t=max(0,min(1,x))
 return t*t*(3-2*t)
def surface():
 # The edge of the gravel track rises to meet the sealed shoulder in small
 # wind-blown tongues. The drivable road, including the lane markers, is planar.
 for side in [-1,1]:
  prev=[]
  ds=[7.46,7.97,8.36,8.73,9.05,9.6,11,13,16,19,24,32,45,64,95,150,230,370,680]
  for y in np.arange(-305,4080,2.12):
   row=[]
   surge=.6*sin(y*.18+side*2.3)+.32*sin(y*.66+side)+.24*sin(y*1.23+side)
   apron=8.34-.64*smooth(surge)
   for d in ds:
    x=center(y)+side*d;z=terrain(x,y)
    c=(.85,.635,.416)
    if d<=9.:
     z=min(.019,.10*(d-apron))-.115*smooth((d-8.35)/.57)
     z+=.006*sin(2.5*y+side*.66)*smooth((d-7.65)/.45)
     c=tint((.816,.616,.453),.89+.08*sin(.89*y+d*3)+.05*sin(2.37*y))
    elif d<=9.4:
     c=(.738,.544,.368)
    n=unit(((terrain(x-.15,y)-terrain(x+.15,y))/.30,(terrain(x,y-.15)-terrain(x,y+.15))/.30,1))
    row.append(add((x,y,z),n,c,24,(d,y)))
   if prev:
    for j in range(len(ds)-1):quad(prev[j],prev[j+1],row[j+1],row[j])
   prev=row
 prev=[]
 for y in np.arange(-300,4070,1.20):
  row=[]
  for d,z in [(-8.52,-.101),(-8.33,0),(8.33,0),(8.52,-.101)]:
   row.append(add((center(y)+d,y,z),(0,0,1),(.295,.292,.304),23,(d,y)))
  if prev:
   for j in range(3):quad(prev[j],prev[j+1],row[j+1],row[j])
  prev=row

def barrier(side,first,last):
 # Flared W-beam with returned ends. Each pass through the cross-section uses
 # two-sided steel, modelled highlight ridges, mounting blocks and reflector tabs.
 prev=[]
 profile=[(.037,.328,.73),(.006,.344,1.06),(-.05,.401,1.08),(-.05,.431,1.02),(.008,.49,.65),(.008,.521,.78),(-.05,.589,1.1),(-.05,.617,.97),(.017,.675,1.08),(.054,.682,.9)]
 for j in range(last-first+1):
  y=first+j; q=tangent(y)
  shoulder=smooth(1-min(y-first,last-y)/4.5)
  x=center(y)+side*(10.12+1.18*shoulder)
  drop=.83*shoulder
  c=(.569,.573,.575)
  row=[]
  for i,(delta,h,value) in enumerate(profile):
   a,lo,_=profile[max(0,i-1)];b,hi,_=profile[min(i+1,len(profile)-1)]
   n=unit((-side*cos(q)*(hi-lo),side*sin(q)*(hi-lo),b-a))
   wear=.995+.014*sin(j*.695)+.008*sin(j*.11)
   if j%8==0:wear*=.92
   row.append(add((x+side*delta,y,h-drop),n,tint(c,value*wear),22))
  if prev:
   for i in range(len(row)-1):quad(prev[i],prev[i+1],row[i+1],row[i])
  prev=row
  if j%6!=0 or shoulder>.25:continue
  box((x+side*.162,y,-.32),.13,.146,.944-drop,(.351,.343,.316),-q)
  box((x+side*.072,y,.386-drop),.144,.14,.242,(.506,.515,.506),-q)
  box((x-side*.011,y,.472-drop),.05,.040,.046,(.62,.61,.58),-q)
  if j%18==6:
   box((x+side*.05,y,.602-drop),.092,.043,.211,(.22,.21,.193),-q)
   box((x+side*.05,y,.684-drop),.068,.052,.105,(1.,.57,.097) if side<0 else (1.,.959,.837),-q)

def chevron(y,side):
 # Weathered black arrow on a yellow square, oriented toward approaching traffic.
 # Angle of the support is offset for legibility at the oblique approach.
 q=tangent(y)-side*.19
 x=center(y)+side*10.43
 def at(u,z,b=-.03):
  return x+u*cos(q)+b*sin(q),y-u*sin(q)+b*cos(q),z
 box(at(0,-.42,.089),.085,.085,2.16,(.525,.544,.541),-q)
 box(at(0,1.01,0),.824,.052,.824,(.245,.225,.186),-q)
 face([at(-.4,1.02),at(.4,1.02),at(.4,1.82),at(-.4,1.82)],(.972,.682,.116))
 for s in (-1,1):
  points=[(-.277,1.42+s*.374),(-.019,1.42+s*.374),(.288,1.42),(.034,1.42)]
  verts=[at(-side*u,z,-.036) for u,z in points]
  if s*side<0:verts.reverse()
  face(verts,(.059,.054,.047))
def marker(y,side):
 x=center(y)+side*9.92;q=-tangent(y)
 box((x,y,-.16),.115,.077,1.04,(.829,.809,.764),q)
 box((x,y,.594),.119,.082,.223,(.074,.07,.073),q)
 box((x,y,.624),.058,.086,.138,(1,.43,.052) if side<0 else (1,.94,.78),q)
 box((x,y,-.16),.14,.131,.263,(.649,.562,.457),q)

def stud(y,offset):
 # A low trapezoidal raised pavement marker seated in the paint gap.
 q=tangent(y)
 x=center(y)+offset
 def at(a,b,h):return x+a*cos(q)+b*sin(q),y-a*sin(q)+b*cos(q),h
 bright=(1.,.792,.222) if abs(offset)>6 else (.946,.917,.852)
 low=[at(a*.061,b*.055,.001) for a,b in [(-1,-1),(1,-1),(1,1),(-1,1)]]
 high=[at(a*.047,b*.026,.016) for a,b in [(-1,-1),(1,-1),(1,1),(-1,1)]]
 for i in range(4):
  j=(i+1)%4
  face([low[i],low[j],high[j],high[i]],bright if i%2==0 else tint(bright,.41))
 face(high,tint(bright,.692))

def verges():
 spans=[(-1,-10,68),(1,215,315),(1,490,565),(-1,653,772),(-1,1170,1280),(1,1540,1650),(-1,1840,1930),(1,2180,2285),(-1,2495,2590),(1,2830,2925),(-1,3220,3320),(1,3480,3550)]
 for side,a,b in spans:
  barrier(side,a,b)
  for y in range(a+12,b-8,21):chevron(y,side)
 for y in range(-102,3810,22):
  for side in (-1,1):
   if not any(s==side and a-4<=y<=b+4 for s,a,b in spans):marker(y,side)
 for y in np.arange(-20.5,3670,9):
  for offset in [-3.6,0,3.6]:stud(y,offset)
 # Fine chips, concentrated where wind pushes across the shoulder, and a
 # smaller number in the depression between the paved track and the desert.
 rng=random.Random(5442)
 for j in range(920):
  side=rng.choice((-1,1))
  y0=rng.uniform(-12,3660)
  d0=rng.uniform(7.59,8.31)
  for i in range(rng.randint(2,5)):
   y=y0+rng.uniform(-.682,.682)
   d=d0+rng.uniform(-.138,.154)
   x=center(y)+side*d
   r=rng.uniform(.009,.051)
   h=.47*r
   color=tint((.68,.505,.32),rng.uniform(.46,1.22))
   a=rng.random()*pi
   apex=add((x,y,h),(0,0,1),color,22)
   rim=[add((x+r*cos(a+k*2*pi/3),y+r*sin(a+k*2*pi/3),-.002),(0,0,1),tint(color,.72),22) for k in range(3)]
   for k in range(3):I.extend([apex,rim[k-1],rim[k]])

def sign(y):
 a=math.atan(slope(y));x=center(y)+13.15
 def loc(t,v,z):return (x+t*cos(a)+v*sin(a),y-t*sin(a)+v*cos(a),z)
 for t in [-1.45,1.45]:
  box(loc(t,.11,-.75),.135,.16,5.02,(.41,.4,.39),-a)
  box(loc(t,.11,-.35),.52,.52,.64,(.62,.54,.48),-a)
 box(loc(0,0,1.88),5.8,.13,2.9,(.36,.39,.419),-a)
 face([loc(-2.9,-.068,1.88),loc(2.9,-.068,1.88),loc(2.9,-.068,4.78),loc(-2.9,-.068,4.78)],(1,1,1),25,[(0,1),(1,1),(1,0),(0,0)])
 for z in [2.1,3.1,4.15]:box(loc(0,.137,z),5.73,.08,.055,(.48,.47,.43),-a)
def stones():
 # Angular rubble in small fans. Bury the irregular perimeters into the sand.
 for i in range(1230):
  y0=rnd(-16,3700);side=R.choice([-1,1]);edge=8.67+R.random()**1.46*20
  size=rnd(.081,.48)*min(2.22,.29+(edge-8.4)*.234)
  vein=R.choice([(.585,.339,.22),(.69,.457,.286),(.737,.487,.307),(.49,.309,.204)])
  for j in range(R.randint(2,5)):
   d=edge+rnd(-2.14,2.14)*size
   y=y0+rnd(-3.24,3.24)*size
   s=size if not j else size*rnd(.105,.53)
   if d-s<8.47:continue
   x=center(y)+side*d
   if side>0 and d>13.9 and 110<y<181:s=min(s,.04)
   gradeX=(terrain(x+.085,y)-terrain(x-.085,y))/.17
   gradeY=(terrain(x,y+.085)-terrain(x,y-.085))/.17
   z=terrain(x,y)
   c=np.array(vein)*rnd(.75,1.139)
   a0=rnd(0,2*pi)
   ac=cos(a0);at=sin(a0)
   h=s*rnd(.356,1.005);w=rnd(.46,.93);skew=rnd(-.44,.41)
   rings=[]
   for cap in (0,1):
    ring=[]
    for k in range(5):
     a=k*2*pi/5+rnd(-.22,.22)
     r=rnd(.277,.828) if cap else rnd(.708,1.104)
     u=cos(a)*r+skew*cap
     v=sin(a)*r*w
     dx=s*(u*ac-v*at);dy=s*(u*at+v*ac)
     height=z+gradeX*dx+gradeY*dy+h*(rnd(.53,1.02) if cap else -.28)
     n=unit((cos(a+a0),sin(a+a0),rnd(.78,1.32) if cap else .03))
     ring.append(add((x+dx,y+dy,height),n,c*(rnd(.86,1.05) if cap else .61),20))
    rings.append(ring)
   lo,hi=rings
   for k in range(5):quad(lo[k-1],lo[k],hi[k],hi[k-1])
   I.extend([hi[0],hi[1],hi[2],hi[0],hi[2],hi[3],hi[0],hi[3],hi[4]])
def textures():
 # Four independent periodic material fields
 r=np.random.default_rng(758)
 def field(sig):
  v=r.standard_normal((1024,1024),dtype=np.float32)
  if sig:v=gaussian_filter(v,sig,mode='wrap')
  return (v-v.mean())/v.std()
 data=np.stack([field(0),field(.65)*.54+field(1.9)*.4+field(6)*.34, sum(field(2**i)*a for i,a in enumerate([.09,.15,.215,.28,.39,.52,.67])),field(1.1)*.6+field(4)*.43+field(12)*.42],axis=-1)
 np.clip(127+data*43,0,255).astype('u1').tofile('noise.rgba')
 from PIL import Image,ImageDraw,ImageFont
 img=Image.new('RGBA',(1024,512),'#11554b');g=ImageDraw.Draw(img)
 g.rounded_rectangle((7,7,1016,504),30,fill='#125c4b',outline='#f2f6e7',width=13)
 font='/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'
 for text,yy,size in [('العلا',145,145),('AlUla',360,146)]:
  arabic=Path('/usr/share/fonts/truetype/noto/NotoSansArabic-Bold.ttf')
  style=str(arabic) if yy==145 and arabic.exists() else font
  g.text((595,yy),text,fill='#fffdf6',font=ImageFont.truetype(style,size),anchor='mm')
 g.polygon([(150,397),(150,204),(80,204),(177,86),(275,204),(204,204),(204,397)],fill='#fffef8')
 img.save('sign.png')
