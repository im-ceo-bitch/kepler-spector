"""Spector Comfort. Lofted in pixel space from the side elevation.
 +X passenger side, +Y forward, Z up. Rescale to metres on export.
 Run with Python 3 + numpy. No modelling package required.
"""
import math as m, numpy as np, pathlib, struct
from math import sin,cos,sqrt,pi,atan2,exp
V=[];I=[];K=.00356
white='eaeaeb'; ink='101317'; tire='191c20'; black='0a0b0e'; alloy='bdc0c5'; glass='17212c'
def col(c):
 return [v/255 for v in bytes.fromhex(c)]
def lin(x,ctrl):
 for i,(t,y) in enumerate(ctrl):
  if t>=x:
   if not i:return y
   a,b=ctrl[i-1];return b+(y-b)*((x-a)/(t-a))
 return ctrl[-1][1]
def seq(a,b,n):return [a+(b-a)*i/n for i in range(n+1)]
def sat(x):return min(1,max(x,0))
def spline(x,pts):
 if x<=pts[0][0]:return pts[0][1]
 if x>=pts[-1][0]:return pts[-1][1]
 for i in range(len(pts)-1):
  t,y=pts[i];t2,y2=pts[i+1]
  if t<=x<t2:
   a,b=pts[max(i-1,0)];c,d=pts[min(i+2,len(pts)-1)]
   u=(x-t)/(t2-t)
   return y+(y2-y)*u*u*(3-2*u)+(u*(1-u)*(t2-t))*((1-u)*(y2-b)/(t2-a)-u*(d-y)/(c-t))
def normalize(a):return a/np.maximum(np.linalg.norm(a,axis=-1,keepdims=True),1e-12)
def patch(points,c=white,k=1,orient=None,uv=None,norms=None):
 A=np.array(points,dtype=float)
 nr,nc,_=A.shape
 dy,dx=np.gradient(A,axis=(0,1));cr=np.cross(dx,dy)
 n=normalize(cr)
 if norms is not None:n=normalize(np.array(norms))
 elif orient is not None and (cr*np.array(orient)).sum()<0:n=-n
 mask=np.linalg.norm(n,axis=2)<1e-7
 if mask.any():n[mask]=normalize(n.sum((0,1)))
 rgb=col(c)
 base=len(V)
 for j,row in enumerate(A):
  for i,p in enumerate(row):
   V.append([*p,*n[j,i],*rgb,k,*(uv[j][i] if uv is not None else (0,0))])
   if j and i:
    a=base+(j-1)*nc+i-1;b=a+1;d=a+nc;e=d+1
    I.extend([a,b,e,a,e,d] if np.dot(n[j,i],cr[j,i])>=0 else [a,e,b,a,d,e])
def surf(f,us,vs,c=white,k=1,o=None,uv=False):
 patch([[f(u,v) for u in us] for v in vs],c,k,o,[[[i/(len(us)-1),j/(len(vs)-1)] for i in range(len(us))] for j in range(len(vs))] if uv else None)
def tube(pts,r,c=ink,k=0,n=6):
 a=np.array(pts,float)
 d=normalize(np.gradient(a,axis=0));u=np.eye(3)[np.argmin(np.abs(d[0]))];ns=[]
 for i,t in enumerate(d):
  u=normalize(u-t*np.dot(u,t));v=np.cross(t,u)
  ns.append([u*cos(x)+v*sin(x) for x in seq(0,2*pi,n)])
 patch(a[:,None,:]+np.array(ns)*r,c,k,norms=ns)
def oval(p,r,c=white,k=1,n=16,h=8):
 ns=np.array([[(sin(a)*cos(b),cos(a)*cos(b),sin(b)) for a in seq(0,2*pi,n)] for b in seq(-1.569,1.569,h)])
 patch(np.array(p)+ns*np.array(r),c,k,norms=ns/np.array(r))
def sign(x):return -1 if x<0 else 1
def pt(x,t,z):return x,760-t,z
# Lower skin: rocker, waist crease and sculpted door indentation.
def breadth(t,z):
 w=spline(t,[(199,252),(298,260),(396,260),(574,257),(882,256),(1130,261),(1238,262),(1368,255)])
 h=z-.031*(t-777)
 w+=lin(h,[(40,-12),(57,-6),(63,-5),(69,-5),(76,-5),(78,-4),(96,-1),(101,-1),(106,-2),(129,-2),(185,1),(235,1),(243,2),(245,2),(250,1),(262,-2),(295,-14),(330,-23)])
 w-=4*exp(-((t-789)/175)**2-((h-142)/55)**2)
 for a in (344,1176):
  d=m.hypot(t-a,max(z-98,0))
  w+=lin(d,[(105,5),(115,5),(119,4),(123,2),(127,1),(143,0)])
 return w
def base(t):
 return spline(t,[(199,190),(335,235),(477,255),(535,263),(745,273),(1017,279),(1110,284),(1188,298),(1290,285),(1368,278)])
def top(t):
 return spline(t,[(199,237),(274,260),(393,279),(490,288),(537,310),(634,367),(715,399),(802,411),(902,413),(1000,408),(1093,392),(1197,354),(1307,311),(1368,300)])
def roof(t,u,s,d=0):
 # u from roof centre to shoulder. The form fans toward the pillars.
 b=base(t);h=top(t);l=h-b
 f=sat(l/97);w=breadth(t,b)
 cw=w-29-41*f
 x=spline(u,[(0,0),(.42,cw*.63),(.61,cw*.9),(.7,cw),(.74,cw+6),(.79,cw+(w-cw)*.35),(.89,cw+(w-cw)*.76),(.96,w-2.9),(1,w)])
 z=spline(u,[(0,h),(.42,h-4),(.61,h-8),(.7,h-min(12,.47*l)),(.74,h-min(15,.51*l)),(.79,h-min(17+.075*l,.56*l)),(.89,b+.38*l),(.96,b+.15*l),(1,b)])
 # Soft twin bonnet creases
 if t<495:z+=exp(-((u-.62)/.065)**2)*sat((t-199)/50)*sat((495-t)/40)*4.5
 return pt(s*(x+d*sat((u-.7)/.1)),t,z+d*(1-sat((u-.75)/.15)))
def side(t,z,s,d=0):return pt(s*(breadth(t,z)+d),t,z)
sides=(-1,1)
T=seq(199,1368,95)
U=seq(0,.61,10)+[.66,.70,.72,.74,.76,.79,.83,.86,.89,.925,.96,.98,1]
def sill(t):return lin(t,[(199,58),(239,49),(1040,49),(1307,61),(1368,69)])
def arch(t):
 d=min(abs(t-344),abs(t-1176))
 return 98+sqrt(max(0,114**2-d*d)) if d<=114 else sill(t)
for s in sides:
 surf(lambda u,t:roof(t,u,s),U,T,o=(s,0,1))
 ts=sorted(set(T+[a+114*cos(r) for a in (344,1176) for r in seq(0,pi,30)]+[229.99,458.01,1061.99,1290.01]))
 surf(lambda t,v:side(t,arch(t)+(base(t)-arch(t))*v,s),ts,seq(0,1,17),o=(s,0,0))
 # wheels wells, black insides and edge returns
 for a in (344,1176):
  arc=[(a+114,sill(a+114))]+[(a+114*cos(r),98+114*sin(r)) for r in seq(0,pi,30)]+[(a-114,sill(a-114))]
  patch([[side(t,z,s,d) for t,z in arc] for d in [0,-8,-72]],ink,0,(s,0,-1))
  patch([[pt(s*183,t,z) for t,z in arc],[pt(s*184,t,50) for t,z in arc]],ink,0,(s,0,0))
  tube([side(t,z,s,0) for t,z in arc],1.1,white,1)
 for t0,t1 in [(199,230),(458,1062),(1290,1368)]:
  surf(lambda t,v:pt(s*(breadth(t,sill(t))-v*85),t,sill(t)-min(6,v*50)),seq(t0,t1,18),[0,.06,.15,1],o=(s,0,-1))
 tube([side(t,68,s,0) for t in seq(462,1059,25)],3.1,alloy,3)
 tube([side(t,76,s,.1) for t in seq(462,1059,25)],.9,'434348')
 # Window line, chromed trim, B pillar and quarter windows.
 def sw(t,v,d=0):
  a=spline(t,[(541,.946),(573,.896),(660,.810),(740,.777),(872,.759),(975,.759),(1048,.775),(1134,.805),(1157,.839),(1163,.874)])
  b=spline(t,[(541,.958),(673,.954),(900,.955),(1044,.944),(1146,.907),(1163,.889)])
  return roof(t,a+(b-a)*v,s,d)
 def surround(a,b,depth,r,c,k):
  for v in (0,1):tube([sw(t,v,depth) for t in seq(a,b,51)],r,c,k)
  for t in (a,b):tube([sw(t,v,depth) for v in seq(0,1,4)],r,c,k)
 surf(lambda t,v:sw(t,v,1.45),seq(541,1163,64),seq(0,1,9),ink,0,(s,0,.4))
 surround(541,1163,1.6,2.2,'606369',3)
 surround(542,1162,2.9,1.65,black,0)
 for a,b in [(557,823),(883,1051),(1063,1158)]:
  surf(lambda u,v:sw(a+(b-a)*u-(v-.5)*18*(u if a==557 else (1-u) if a==883 else 0),v,2.9),seq(0,1,21),seq(.046,.948,8),glass,2,(s,0,.4))
 tube([sw(853-18*v,v,3) for v in seq(0,1,8)],1.4,black,0)
 # conformal SPECTOR transfer, from supplied wordmark
 surf(lambda u,v:side(772-s*(u-.5)*328,203-v*48,s,1.4),seq(0,1,35),seq(0,1,8),white,11,(s,0,0),True)
 for line in [[(76,531),(111,526),(205,525),(244,529),(265,539)],[(76,831),(112,828),(171,833),(229,839),(271,848)],[(76,1003),(79,1024),(93,1041),(155,1067),(190,1092),(228,1129),(274,1143)]]:
  tube([side(spline(z,line),z,s,1.6) for z in seq(line[0][0],line[-1][0],24)],.9,'424447',0)
 # Join each door opening to the glazing trim along the shoulder.
 for t0,z0,u0 in [(539,265,.956),(848,271,.954),(1143,274,.899)]:
  tube([side(t0,z,s,1.25) for z in seq(z0,base(t0),5)]+[roof(t0,u,s,1.15) for u in seq(.995,u0,6)],.89,'4d4e4f',0)
 if s==-1:
  # Flush access panel above the rear arch
  tube([side(1210+35*sign(cos(a))*abs(cos(a))**.55,258+18*sign(sin(a))*abs(sin(a))**.55,s,1.) for a in seq(0,2*pi,36)],.76,'777777')
 tube([side(t,76,s,.4) for t in seq(532,1006,28)],.85,'424447',0)
 for t,z in [(778,250),(1074,257)]:
  x=breadth(t,z)
  oval(pt(s*(x+1),t,z-2),(3,34,8),'818180',0)
  oval(pt(s*(x+4),t,z),(6,33,6),white)
  oval(pt(s*(x+8),t,z+1),(2.5,28,2.3),alloy,3)
 # Mirrors, support, two-tone cap and signal light
 tube([side(607,261,s),pt(s*271,608,282),pt(s*288,608,286)],10,ink,0,12)
 oval(pt(s*286,605,291),(33,21,11),ink)
 oval(pt(s*286,604,301),(32.8,20,17),white)
 oval(pt(s*286,616,299),(31,11,16),ink,0)
 oval(pt(s*286,619,299),(29,9.9,14),glass,2)
 tube([pt(s*(286+33*sin(r)),605-21*cos(r),293) for r in seq(.25,2.24,14)],1.8,'ffe7ce',8 if s<0 else 9)
 # roof gutter, bonnet split and boot panel split
 tube([roof(t,.698,s,.35) for t in seq(485,1100,46)],1.35,'353638')
 tube([roof(t,.78,s,.4) for t in seq(199,484,29)],.84,'717279')
 tube([roof(t,.629,s,.5) for t in seq(1243,1368,15)],.84,'717279')
patch([[pt(x,t,50) for x in (-184,184)] for t in (242,1303)],black,0,(0,0,-1))
# Windscreens run all the way to their rubber borders.
for rear in [False,True]:
 def screen(u,v,d=2.3):
  t=1074+v*228+(18-39*v)*u*u if rear else 489+v*208+(28-13*v)*u*u
  f=.715-.059*v if rear else .671+.041*v
  edge=1-.039*(1-sat(v/.102))**2-.055*(1-sat((1-v)/.12))**2
  return roof(t,abs(u)*f*edge,sign(u),d)
 surf(lambda u,v:screen(u,v,1.5),seq(-1,1,32),seq(0,1,21),black,0,(0,-1 if rear else 1,1))
 surf(screen,seq(-.97,.97,32),seq(.044,.951,19),glass,2,(0,-1 if rear else 1,1))
 for v in [0,1]:tube([screen(u,v) for u in seq(-1,1,31)],1.4,ink)
 if rear:
  
  for r,d,c,k in [(6,3,ink,0),(2.45,8,'952238',7)]:
   tube([screen(u,.93,d) for u in seq(-.29,.29,16)],r,c,k)
 else:
  for s in sides:tube([screen(s*(u-.11),.066+u*.042,5) for u in seq(0,.93,14)],2.6,ink)
surf(lambda u,t:roof(t,abs(u),sign(u),1.8),seq(-.56,.56,36),seq(789,949,18),white,11,(0,0,1),True)
oval(pt(0,1038,401),(9,27,8),white)
oval(pt(0,1050,404),(4.9,14,12),white)
# Bumper ends sweep around a graduated quarter ellipse. q is arc address.
for rear in (False,True):
 t=1368 if rear else 199;sg=1 if rear else -1;axis=(0,-sg,0)
 def polar(q):
  if q<166:return q,1
  a=(q-166)*pi/228
  return 166+(252-166)*sin(a),cos(a)
 def cap(q,z,d=0):
  x,f=polar(abs(q));xn=x/252
  dist=lin(z,[(65,60),(88,69),(101,72),(145,72),(156,70),(163,63),(171,48),(187,45),(216,47),(257,50),(275,56),(283,57),(300,48)]) if rear else lin(z,[(58,49),(76,62),(85,64),(90,56),(128,55),(150,58),(156,54),(174,59),(206,58),(215,55),(223,49),(241,34)])
  if rear and z>164:
   dist-=sat((z-164)/22)*sat((252-z)/17)*sat((178-abs(q))/14)*7
  return pt(sign(q)*(xn*breadth(t,z)+sat((abs(q)-166)/114)*d),t+sg*(f*(dist-11*xn*xn)+d),z)
 ref=[roof(t,u,1) for u in U]
 def endZ(q):
  return lin(polar(abs(q))[0]*breadth(t,base(t))/252,[(x,z) for x,_,z in ref])
 def endFloor(q):return sill(t)+(23 if rear else -2)*cos(q*pi/560)**3
 def fascia(q,v):return cap(q,endFloor(q)+(endZ(q)-endFloor(q))*v)
 qs=seq(-280,280,60)
 surf(fascia,qs,seq(0,1,30),o=axis)
 def topEdge(q,v):
  x,y,z=cap(q,endZ(q))
  X=polar(abs(q))[0]*breadth(t,base(t))/252*sign(q)
  return (x*v+X*(1-v),y*v+(760-t)*(1-v),z-((4 if rear else 11)*v*v-3*v)*(1-abs(q/280)**8))
 # fill deck top to bumper, retaining hood lip line
 def deck(q,v):
  x,y,z=topEdge(q,v)
  return x,y,z+(1 if rear else 8)*v**3*(1-abs(q/280)**8)
 surf(deck,qs,[0,.18,.45,.72,.90,1],o=(0,0,1))
 for s in sides:
  q=abs(roof(t,.629 if rear else .78,s)[0])*252/breadth(t,base(t))
  if q>166:q=166+228/pi*m.asin(sat((q-166)/86))
  tube([deck(s*q,v) for v in seq(0,1,9)],.84,'717279',0)
 surf(lambda q,u:(cap(q,endFloor(q))[0],(1-u)*cap(q,endFloor(q))[1]+u*(760-t),endFloor(q)-u*11),qs,[0,1],ink,0,(0,0,-1))
 def ribbon(l,h,bot,top,d,c=ink,k=0,n=14,rows=2):
  def f(q,v):
   a=lin(q,bot) if isinstance(bot,list) else bot;b=lin(q,top) if isinstance(top,list) else top
   return cap(q,a+(b-a)*v,d)
  surf(f,seq(l,h,n),seq(0,1,rows),c,k,axis)
 def seam(points,d=1,r=.95,c=ink,k=0,n=6):
  pts=[cap(q,z,d) for q,z in points]
  tube(pts,r,c,k,n)
 def path(pts,s=1):
  return [(s*u,v) for (a,b),(c,d) in zip(pts,pts[1:]) for u,v in zip(seq(a,c,1+int(m.hypot(a-c,b-d)/8))[:-1],seq(b,d,1+int(m.hypot(a-c,b-d)/8))[:-1])]+[(s*pts[-1][0],pts[-1][1])]
 if rear:
  # Floating deck lip, diffuser and pressed tailgate cut
  seam([(q,endZ(q)-6) for q in seq(-245,245,61)],1.0,1,'5f6063')
  seam(path([(-165,262),(-158,235),(-152,205),(-145,187),(-134,184),(134,184),(145,187),(152,205),(158,235),(165,262)]),2,1.3,'292830')
  seam([(q,162+5*(q/253)**2)for q in seq(-253,253,55)],2,.81,'737278')
  ribbon(-226,226,[(-226,85),(-152,79),(-120,80),(0,93),(120,80),(152,79),(226,85)],[(-226,89),(-184,118),(-154,124),(0,128),(154,124),(184,118),(226,89)],3,ink,0,46,8)
  seam(path([(-219,91),(-187,116),(-161,121),(0,126),(161,121),(187,116),(219,91)]),4,2,'898991',3)
  # small brand detail and plate recess
  seam([(q,253) for q in seq(-85,85,24)],4,2.3,alloy,3)
  seam([(q,248) for q in seq(-70,70,14)],3,1.8,'19191c',0)
  ribbon(-74,74,201,239,2.4,ink,0,15)
  ribbon(-71,71,204,236,3.4,'f2f2e9',0,16)
  surf(lambda u,v:cap(u*115-57.5,229-v*17,5.3),seq(0,1,24),[0,1],white,11,axis,True)
  for s in sides:
   # Rear clusters, black surround, garnet lens, broad LED perimeter, light guide.
   def lens(a,b,z0,z1,d,c,k=0):
    surf(lambda q,v:cap(q*s,lin(q,z0)*(1-v)+lin(q,z1)*v,d),seq(a,b,27),seq(0,1,6),c,k,axis)
   for d,e,c,k in [(2,0,black,0),(3.7,3,'720c18',5)]:
    lens(98+e,279-e,[(98,259+e),(112,249+e),(159,247+e),(166,201+e),(205,201+e),(251,207+e),(280,214+e)],[(98,261-e),(113,266-e),(206,271-e),(248,271-e),(280,261-e)],d,c,k)
   seam(path([(111,259),(193,262),(216,262),(221,255),(227,218),(220,213),(169,213)],s),6,5.65,'a6131a',6,8)
   seam(path([(111,259),(193,262),(216,262),(221,255),(227,218),(220,213),(169,213)],s),10,2.25,'ee3237',7)
   seam(path([(229,260),(253,257),(275,254)],s),6,3.5,'a31722',6)
   seam(path([(230,216),(252,219),(273,224)],s),6,2,'9f2020',7)
   for z0 in (225,231,237):
    seam(path([(171,z0),(209,z0+1)],s),6,2.2,'ab1419',7)
   seam(path([(168,245),(212,245)],s),5,3.6,'73291c',8 if s<0 else 9)
   seam(path([(156,201),(206,197),(252,204)],s),1.5,1,'69696a')
   # rear fog reflector
   seam(path([(163,137),(202,137),(218,135)],s),3,3.2,'8e1b22',5)
   # Exhaust bezels
   seam(path([(121,96),(165,96),(174,109),(171,112),(130,112),(121,96)],s),7,2.1,"8f9396",3)
   ribbon(s*129,s*168,97,109,4,'07080a',0,7)
 else:
  # Top grille and slatted lower air intake
  ribbon(-131,131,[(-131,197),(-117,170),(-97,168),(97,168),(117,170),(131,197)],211,3,ink,0,32,7)
  seam(path([(-131,210),(-127,179),(-118,169),(-98,167),(98,167),(118,169),(127,179),(131,210),(-131,210)]),6,2.5,alloy,3)
  for z in (178,188,198):seam([(q,z) for q in seq(-121,121,27)],5,1.25,'999da1',3)
  ribbon(-148,148,81,[(-148,82),(-118,124),(-100,129),(100,129),(118,124),(148,82)],3,ink,0,36,7)
  for z in (91,101,113):
   seam([(q,z) for q in seq(-125,125,23)],6,1.45,'42464a',3)
  oval(cap(0,190,10),(16,3,16),alloy,3)
  oval(cap(0,190,12),(13,2,13),black,0)
  seam(path([(-7,183),(6,198)]),14,2,alloy,3)
  for s in sides:
   for d,e,c,k in [(2,0,black,0),(4,3,'38404a',2)]:
    surf(lambda q,v:cap(s*q,lin(q,[(136,191),(149,179),(208,175),(238,183),(275,190)])*(1-v)+lin(q,[(136,201),(149,206),(204,216),(231,218),(275,195)])*v+e*(1-2*v),d),seq(136+e,275-e,30),seq(0,1,6),c,k,axis)
   seam(path([(143,190),(210,190),(231,193),(257,202)],s),7,3,'e9f4ff',10)
   seam(path([(205,204),(213,189),(205,182)],s),7,3,'e9f4ff',10)
   seam(path([(240,189),(264,194)],s),7,2.7,'b8965d',8 if s<0 else 9)
   surf(lambda q,v:cap(s*q,lin(q,[(167,101),(177,89),(223,86),(236,95)])*(1-v)+lin(q,[(167,106),(179,130),(222,144),(236,134)])*v,3),seq(167,236,13),seq(0,1,6),ink,0,axis)
   for z in [97,108,119,130]:
    seam(path([(179+max(0,z-115)*.65,z),(231,z)],s),5,1.45,'393e41',3)
  seam([(q,80) for q in seq(-225,225,35)],4,3.1,ink)
# Ten-spoke dual finish wheels. Keep brake caliper independent of wheel rotation.
for s in sides:
 for t in (344,1176):
  def wheel(a,r,d):return pt(s*(231+d),t+r*cos(a),98+r*sin(a))
  def lathe(profile,c,k,n=52):
   # profile travels from inner sidewall, over the tread, to outer lip
   angles=np.array(seq(0,2*pi,n)); dr,dd=np.gradient(np.array(profile,float),axis=0).T
   ns=[[(s*-rr,-cos(a)*d,sin(a)*d)for a in angles]for rr,d in zip(dr,dd)]
   patch([[wheel(a,r,d)for a in angles]for r,d in profile],c,k+100,norms=ns)
  lathe([(76,-29),(87,-34),(93,-32),(97,-26),(98,-23),(98,23),(97,26),(95,29),(92,32),(84,34),(80,33),(77,31)],tire,4)
  lathe([(91,32),(90,33.1),(89,33),(89,32)],'262729',4)
  for x in [-19,-6,6,19]:lathe([(98.15,x-1),(98.15,x+1)],'101113',4,40)
  lathe([(80,-27),(80,31),(77,32),(75,30),(75,-25)],'686e74',3,56)
  lathe([(79,31.8),(78,32.8),(76,32.4)],alloy,3,56)
  lathe([(75,31),(72,29),(70,8),(70,-25)],'0e1113',0)
  lathe([(68,9),(66,12),(59,12),(25,12),(24,18)],'505457',3,44)
  lathe([(71,4),(68,8),(65,10)],ink,0)
  lathe([(22,15),(22,25),(19,29),(11,30),(.01,30)],ink,0,32)
  lathe([(11,30),(10,31),(8.5,30)],alloy,3,32)
  oval(pt(s*247,t+54,108),(7,13,27),'555861',0,10,6)
  for j in range(10):
   a=(j+.25)*pi/5
   def spoke(r,w,d):
    u=a+(-1 if j%2 else 1)*.036*(1-r/76)+w/r
    return wheel(u,r,d)
   # Swept edges and machined front
   prof=[(14,6.1,29),(25,6.7,31),(52,6.1,32),(73,7.5,31),(77,8.5,30)]
   patch([[spoke(r,w*f,d-h) for f,h in [(-.9,8),(-1,1),(-.69,0),(.64,0),(1,1),(.9,8)]]for r,w,d in prof],'22262a',103,(s,0,0))
   patch([[spoke(r,w*f,d+.87)for f in [-.93,-.64,.23 if j%2 else .51]]for r,w,d in prof],alloy,103,(s,0,0))
   if j%2:
    oval(wheel(a,15,29),(2,2.6,2.6),'a7a8aa',103,7,4)
  for a in seq(0,2*pi,17)[:-1]:
   oval(wheel(a,59,12),(1.03,1.56,1.56),ink,100,5,3)
# Baked local cavity gradients around glazing, seams, wheel wells and sill.
for vertex in V:
 x,y,z,nx,ny,nz,r,g,b,k,u,v=vertex
 x=abs(x);t=760-y
 shade=1
 if k in (1,11):
  shade-=.053*exp(-((abs(y)-416)/110)**2-((z-198)/51)**2)*sat((x-193)/45)
  shade-=.11*exp(-((t-605)/28)**2-((z-249)/22)**2)*sat((x-217)/29)
  shade-=.038*exp(-((z-128)/30)**2)*sat((x-215)/45)
  if t>1345:
   shade-=.056*exp(-((z-190)/16)**2)*sat((t-1345)/57)
   shade-=.080*exp(-((z-237)/32)**2)*sat((x-120)/60)*sat((t-1345)/39)
  shade-=.05*exp(-((z-66)/19)**2)
  for ty,tz in [(778,250),(1074,257)]:
   shade-=.093*exp(-((t-ty)/36)**2-((z-tz+6)/6)**2)*sat((x-218)/27)
 if k>=100:shade-=.12*exp(-((z-192)/50)**2)
 vertex[6:9]=[r*shade,g*shade,b*shade]
v=np.asarray(V,dtype='<f4');v[:,:3]*=K;v[:,3:6]=normalize(v[:,3:6])
assert np.all(np.isfinite(v))
i=np.asarray(I,dtype='<u4').reshape(-1,3)
a,b,c=v[i,:3].transpose(1,0,2)
face=np.cross(b-a,c-a)
i=i[np.linalg.norm(face,axis=1)>1e-11]
print(len(v),len(i),'triangles',v[:,:3].min(0),v[:,:3].max(0))
with pathlib.Path(__file__).with_name('car.bin').open('wb') as f:
 f.write(struct.pack('<II',len(v),i.size));v.tofile(f);i.tofile(f)
