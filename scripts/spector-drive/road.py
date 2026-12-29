"""AlUla roadside. Coordinates in metres. +Y follows the route, +Z up."""
import numpy as np, math, random, struct
from math import sin,cos,pi,sqrt
from pathlib import Path
from scipy.ndimage import gaussian_filter
R=random.Random(739)
rnd=R.uniform
V=[]; I=[]
def center(y):return 22*(1-cos(y/73))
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
def surface():
 for side in [-1,1]:
  prev=[]
  ds=[8.13,8.56,9,9.4]+list(np.arange(10,24,.85))+list(range(25,50,3))+[54,64,78,100,130,180,260,400,720]
  for y in np.arange(-48,485,1.05):
   row=[]
   for d in ds:
    x=center(y)+side*d;z=terrain(x,y)
    if d<8.56:z=-.017
    n=unit(((terrain(x-.15,y)-terrain(x+.15,y))/.30,(terrain(x,y-.15)-terrain(x,y+.15))/.30,1))
    row.append(add((x,y,z),n,(.85,.635,.416),24,(d,y)))
   if prev:
    for j in range(len(ds)-1):quad(prev[j],prev[j+1],row[j+1],row[j])
   prev=row
 prev=[]
 for y in np.arange(-50,483,.75):
  row=[]
  for d,z in [(-8.52,-.101),(-8.33,0),(8.33,0),(8.52,-.101)]:
   row.append(add((center(y)+d,y,z),(0,0,1),(.305,.297,.30),23,(d,y)))
  if prev:
   for j in range(3):quad(prev[j],prev[j+1],row[j+1],row[j])
  prev=row
def marker(y,side):
 x=center(y)+side*9.21;q=-math.atan(22/73*sin(y/73))
 box((x,y,-.16),.122,.092,1.01,(.84,.82,.77),q)
 box((x,y,.584),.128,.097,.199,(.074,.07,.073),q)
 box((x,y,.62),.055,.101,.106,(1,.38,.052) if side<0 else (1,.94,.78),q)
def sign(y):
 a=math.atan(22/73*sin(y/73));x=center(y)+12.3
 def loc(t,v,z):return (x+t*cos(a)+v*sin(a),y-t*sin(a)+v*cos(a),z)
 for t in [-1.45,1.45]:
  box(loc(t,.11,-.75),.135,.16,5.02,(.41,.4,.39),-a)
  box(loc(t,.11,-.35),.52,.52,.64,(.62,.54,.48),-a)
 box(loc(0,0,1.88),5.8,.13,2.9,(.36,.39,.419),-a)
 face([loc(-2.9,-.068,1.88),loc(2.9,-.068,1.88),loc(2.9,-.068,4.78),loc(-2.9,-.068,4.78)],(1,1,1),25,[(0,1),(1,1),(1,0),(0,0)])
 for z in [2.1,3.1,4.15]:box(loc(0,.137,z),5.73,.08,.055,(.48,.47,.43),-a)
def stones():
 # Angular rubble in small fans. Bury the irregular perimeters into the sand.
 for i in range(437):
  y0=rnd(-16,314);side=R.choice([-1,1]);edge=8.67+R.random()**1.46*20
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
 for text,yy,size in [('العلا',148,149),('AlUla',369,147)]:
  g.text((591,yy),text,fill='#fffdf6',font=ImageFont.truetype(font,size),anchor='mm')
 g.polygon([(150,397),(150,204),(80,204),(177,86),(275,204),(204,204),(204,397)],fill='#fffef8')
 img.save('sign.png')
if __name__=='__main__':
 surface()
 for y in range(-42,350,18):
  for s in [-1,1]:marker(y,s)
 sign(48);stones();textures()
 with open('road.bin','wb') as f:
  f.write(struct.pack('<2I',len(V),len(I)));np.asarray(V,'<f4').tofile(f);np.asarray(I,'<u4').tofile(f)
 print('road',len(V),len(I)//3)
