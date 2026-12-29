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
# Lower skin. The station t is the source coordinate in SpectorWhite.jpeg.
# One design pixel is 3.56 mm. Heights are measured up from image row 729.
# The unobserved cross-sections and cabin are a reconstruction.
def breadth(t,z):
 w=spline(t,[(199,252),(298,260),(396,260),(574,257),(882,256),(1130,261),(1238,262),(1368,255)])
 # Follow the rocker and door swage with separate height guides. Keeping
 # the lower return level avoids a kink where the quarter panel rolls down.
 rise=t-777
 h=lin(z,[(0,0),(53,53),(74+.013*(t-460),76),
          (110+.035*rise,110),(240+.031*rise,240),(340+.031*rise,340)])
 flare=0
 for a in (344,1176):
  d=m.hypot(t-a,max(z-98,0))
  flare+=spline(d,[(110,4.7),(114,5),(118,4.75),(123,2.45),(130,.83),(147,0),(153,0)])
 fade=sat((t-448)/42)*sat((1084-t)/49)
 w+=spline(h,[(35,-17),(48,-11),(56,-7),(63,-5),(72,-4.5),
              (88,-3.2),(109,.03),(128,-.35),(153,.38),(185,1),(222,1.3),
              (240,1.9),(244,2.28),(248,1.72),(254,.55),(262,-2),(295,-14),(330,-23)])
 w+=fade*lin(h,[(41,-5),(53,-2),(57,.3),(63,.91),(70,1.23),(74,.88),
                (76,-.2),(79,-.16),(104,.25),(110,.68),(114,-1.22),(123,-1.09),(151,0)])
 w-=3.65*exp(-((t-789)/175)**2-((h-146)/50)**2)
 return w+flare
def base(t):
 return spline(t,[(199,190),(335,235),(477,255),(535,263),(745,273),(1017,279),(1110,284),(1188,298),(1290,285),(1368,278)])
def top(t):
 return spline(t,[(199,237),(230,251),(290,266),(350,277),(399,283),(461,288),(493,290),(510,296),(550,320),(610,354),(650,374),(690,387),(730,398),(770,406),(810,410),(850,413),(910,414),(950,413),(990,410),(1030,405),(1070,397),(1110,388),(1150,376),(1210,355),(1270,330),(1310,314),(1350,305),(1368,300)])
def side(t,z,s,d=0):return pt(s*(breadth(t,z)+d),t,z)
def cross_section(t):
 b=base(t);h=top(t);w=breadth(t,b)
 # Vary the shoulder width gradually as the glasshouse narrows.
 fraction=spline(sat((h-b-20)/105),[(0,0),(.31,.25),(.72,.88),(1,1)])
 return b,h,w,w-31-40*fraction,min(8.,(h-b)*.31)
def shoulder(t,z,s,d=0):
 b,h,w,cw,f=cross_section(t)
 u=sat((h-f-z)/(h-f-b))
 x=cw+(w-cw)*(.54*sqrt(u*(2-u))+.46*u)
 return pt(s*(x+d),t,z)
def roof(t,u,s,d=0):
 b,h,w,cw,f=cross_section(t)
 if u>.70:
  a=(u-.7)/.3
  return shoulder(t,h-f-(h-f-b)*a*a,s,d)
 p=u/.70; z=h-f*(.76*p*p+.24*p**5)
 if t<495:z+=exp(-((u-.595)/.049)**2)*sat((t-199)/50)*sat((495-t)/42)*3.9
 return pt(s*cw*p,t,z+d)
sides=(-1,1)
U=seq(0,.70,17)+[.716,.729,.753,.78,.81,.85,.89,.93,.96,.98,1]
def sill(t):
 return spline(t,[(199,58),(229,56),(458,59),(470,56),(637,57),
                  (953,58),(1051,57),(1062,59),(1290,65),(1368,69)])
def pan(t):return lin(t,[(230,52),(458,54),(1062,54),(1222,55),(1290,61)])
def shutline(t):return 74+.013*(t-460)
def arch(t):
 d=min(abs(t-344),abs(t-1176))
 return 98+sqrt(max(0,114**2-d*d)) if d<=114 else sill(t)
def caplimit(t):
 b,h,w,cw,f=cross_section(t)
 return h-f
def winupper(t):
 return spline(t,[(541,276),(550,285),(590,313),(630,338),(670,359),(710,376),(750,387),(790,393),(830,396),(870,398),(910,398),(950,396),(990,392),(1030,386),(1070,376),(1110,363),(1130,354),(1150,344),(1159,338),(1163,330),(1163.5,325)])
def winlower(t):
 return spline(t,[(541,274),(570,276),(650,280),(750,284),(830,287),(910,289),(1010,292),(1050,294),(1090,301),(1130,311),(1150,317),(1160,321),(1163.5,324)])
def windEdge(u,rear,end):
 # Distinct crown arcs at the roof and the cowl, common to glazing and metal.
 if rear:return (1310-35*u*u) if end else (1099+16*u*u)
 return (693+22*u*u) if end else (489+38*u*u)
# The shoulder and opening share stations, so no triangles cross a window.
A,B=541.,1163.5
W=seq(A,575,5)+seq(575,1115,52)[1:]+seq(1115,1151,6)[1:]+seq(1151,B,7)[1:]
T=seq(199,A,34)[:-1]+W+seq(B,1368,21)[1:]
def signed_power(x,p):return sign(x)*abs(x)**p
def body_norm(t,z,s):
 # Derivative of the stamped skin averaged over a short arc to keep
 # the reflection straight across the wheel shoulders.
 r=1.68+3.8*sat((abs(t-760)-247)/59)
 return (s,(breadth(t+r,z)-breadth(t-r,z))/(2*r),-(breadth(t,z+r)-breadth(t,z-r))/(2*r))
def belt(t,s):
 # Keep the fine grid around the fender on the exact shoulder polyline.
 def axis(i):return lin(t,[(r,p[i]) for r,p in belt_nodes])
 return s*axis(0),760-t,axis(2)
belt_nodes=[(r,side(r,base(r),1)) for r in T]
for s in sides:
 # Build sides with real wheel cutouts, independent of steering angle.
 ts=sorted(set(T+[a+114*cos(r) for a in (344,1176) for r in seq(0,pi,30)]+[229.99,458.01,1061.99,1290.01]))
 skin=[]; normals=[]
 for k0 in range(28):
  row=[]; nn=[]
  for t in ts:
   rise=t-777
   guides=[53,55,58,61,64,68,70,74,76,79,85,95,104,110,114,123,144,165,188,209,225,232,240,244,248,254,258,271]
   guide=guides[k0]
   z=arch(t)+(base(t)-arch(t))*k0/27
   focus=sat((t-458)/22)*sat((1062-t)/22)
   if 0<k0<27:
    lower=lin(guide,[(53,sill(t)),(76,shutline(t)),(110,110+rise*.035),
                     (240,240+rise*.031),(258,min(258+rise*.031,base(t)-3)),(271,base(t))])
    z+=focus*(lower-z)
   row.append(belt(t,s) if k0==27 else side(t,z,s))
   nn.append(body_norm(t,z,s))
  skin.append(row); normals.append(nn)
 patch(skin,white,1,norms=normals)

 for a in (344,1176):
  # The wheel well shares the actual lower perimeter of the outer skin.
  # Stitch it directly to the inner splash shield, even at full lock.
  arc=[(t,arch(t)) for t in reversed(ts) if abs(t-a)<=114.011]
  shield=[pt(s*183,t,z) for t,z in arc]
  patch([[side(t,z,s,d) for t,z in arc] for d in [0,-8]]+[shield],ink,0,(s,0,-1))
  patch([shield,[pt(s*184,t,pan(t)) for t,z in arc]],ink,0,(s,0,0))
  tube([side(t,z,s,0) for t,z in arc],1.1,white,1)
 for t0,t1 in [(199,230),(458,1062),(1290,1368)]:
  sub=[t for t in ts if t0-.011<=t<=t1+.011 and arch(t)<80]
  # Rounded lower hem follows the same edge samples as the painted body.
  patch([[pt(s*(breadth(t,sill(t))-dx),t,sill(t)-dz) for t in sub]
         for dx,dz in [(0,0),(1.6,1.9),(4.1,3.25),(9,3.9),(19,4.25),(85,4.6)]],white,1,(s,0,-1))
 tube([side(t,shutline(t)-3.7,s,.36) for t in seq(463,1058,49)],1.08,alloy,3)
 tube([side(t,shutline(t),s,.64) for t in seq(463,1058,49)],.74,'797a7c')
 # Roof rails and actual cut-outs. No proxy shell is left under transparent glass.
 for part in [seq(199,A,34),seq(B,1368,21)]:
  surf(lambda u,t:roof(t,u,s),[.7]+[u for u in U if u>.7],part,o=(s,0,1))
 surf(lambda t,v:shoulder(t,caplimit(t)+(winupper(t)-caplimit(t))*v*v,s),W,[0,.17,.38,.61,.83,1],o=(s,0,1))
 surf(lambda t,v:shoulder(t,base(t)+(winlower(t)-base(t))*v,s),W,[0,.33,.67,1],o=(s,0,.2))
 def opening(t,v,d=0):
  return shoulder(t,winupper(t)*(1-v)+winlower(t)*v,s,d)
 def skew(t,v):return t+(1-v)*lin(t,[(A,0),(726,0),(820,19),(850,17),(881,7),(1055,2),(B,0)])
 def pane(t,v,d=0):return opening(skew(t,v),v,d)
 patch([[opening(t,1,-8) for t in W],
        [pt(s*221,t,244) for t in W],
        [pt(s*218,t,128) for t in W]],'373739',15,(-s,0,1))
 patch([[opening(t,0,-8) for t in W],
        [pt(s*(cross_section(t)[3]-8),t,caplimit(t)-11) for t in W]],'242529',15,(-s,0,-1))
 for v in (0,1):
  # Thick inner moulding facing the seats, outer brushed trim, black gasket.
  patch([[opening(t,v,d) for t in W] for d in (0,-9)],'2c2c30',15,(0,0,-1 if v==0 else 1))
  tube([opening(t,v,.24) for t in W],2.0,'505255',3)
  tube([opening(t,v,.58) for t in W],1.86,black,0)
 for t0,t1 in [(A,558),(820,881),(1054,1063),(1145,B)]:
  surf(lambda t,v:pane(t,v,.1),seq(t0,t1,6),seq(0,1,7),'1c1e20',0,(s,0,.35))
  for t in (t0,t1):
   tube([pane(t,v,.2) for v in seq(0,1,9)],1.3,black,0)
 for t0,t1 in [(558,820),(881,1054),(1063,1145)]:
  surf(lambda t,v:pane(t,v,-1.65),seq(t0,t1,22),seq(0,1,8),glass,12,(s,0,.35),True)
  for t in (t0,t1):
   patch([[pane(t,v,d) for v in seq(0,1,9)] for d in (0,-8)],ink,0,(s,0,.25))
 tube([pane(849,v,.89) for v in seq(0,1,9)],1.1,'020305',0)
 # Calibrated from the source lettering's alpha bounds (1613 x 217 in 1640 x 244).
 surf(lambda u,v:side(774.7-s*(u-.5)*326,201.6-v*47.7,s,1.1),seq(0,1,38),seq(0,1,8),white,11,(s,0,0),True)
 # Pressed door gaps sweep smoothly into the sill and align with the pillars.
 for line in [[(shutline(531),531),(111,526),(205,525),(244,529),(265,539)],
              [(shutline(831),831),(112,828),(171,833),(229,839),(271,848)],
              [(shutline(1003),1003),(83,1024),(87,1035),(94,1042),(110,1049),
               (155,1067),(190,1092),(228,1129),(251,1139),(274,1143)]]:
  z0,t=line[-1]
  steps=[z for (a,_),(b,_) in zip(line,line[1:]) for z in seq(a,b,max(4,int((b-a)/6)))[:-1]]
  tube([side(spline(z,line),z,s,.69) for z in steps]+
       [side(t,z,s,.69) for z in seq(z0,base(t),4)[:-1]]+
       [shoulder(t,z,s,.69) for z in seq(base(t),winlower(t),5)],.78,'5d5e61',0)
 if s==-1:
  tube([side(1210+37*signed_power(cos(a),.52),268+19*signed_power(sin(a),.52),s,.82) for a in seq(0,2*pi,40)],.51,'848486')
 for t,z in [(778,250),(1074,257)]:
  x=breadth(t,z)
  oval(pt(s*(x+1),t,z-2),(2,34,7.9),'babbbd',0)
  oval(pt(s*(x+2),t,z-3),(1.6,27,4.6),'8c8d90',0)
  def pull(u,v):
   a=sin(u); b=cos(u)
   q=v*(1.5-.5*v*v)
   r=1-v*v
   return pt(s*(x+2+4*r+4.4*a*sqrt(r)),t+34*q,z+2.4*r+4.95*b*sqrt(r))
  surf(pull,seq(s*pi,-s*pi,12),seq(-.995,.995,12),white,1)
  tube([pull(2.18,v) for v in seq(-.84,.84,12)],.98,'909397',3)
 # Painted wing, swept black foot and mirror insert facing the driver.
 # Elliptical mounting foot transitions into a single swept pedestal.
 profile=[(250,610,263,16,10),(254,609,264,17,10),(261,609,266,16,9),
          (269,613,270,14,8),(276,618,275,13,8),(281,620,280,13,7),
          (285,621,288,15,8)]
 patch([[pt(s*(x-rz*sin(u)*.48),t+rt*signed_power(cos(u),.66),z+rz*signed_power(sin(u),.78)) for u in seq(0,2*pi,15)] for x,t,z,rt,rz in profile],ink,0,(0,0,1))
 # Superelliptic glass and painted cap share the rear lip contour.
 # Parallel cut lines keep the integrated repeater below the paint.
 def wing(u,r,depth):
  a=signed_power(cos(u),.77)*r;b=signed_power(sin(u),.69)*r
  return pt(s*(288+35.5*a),639-3*a+depth,299+20.75*b-1.65*a+.9*a*b+depth*.023)
 def mirror(u,v,d=0):return wing(u,v,d)
 def bonnet(u,v):
  return wing(u,cos(v)**.71,-54.1*sin(v)**1.1)
 arcs=[seq(-.35,pi+.35,22),seq(pi+.35,2*pi-.35,12)]
 angles=arcs[0]+arcs[1][1:]
 for i,arc in enumerate(arcs):
  surf(bonnet,arc,[0,.065,.16,.32,.56,.79,1.03,1.24,1.39,1.51,pi/2],
       white if not i else ink,1 if not i else 0,(0,1,0))
 surf(lambda a,v:mirror(a,v,.09),angles,[.001,.7,1],black,0,(0,-1,0))
 surf(lambda a,v:mirror(a,v,1.1+.91*(1-v*v)),angles,[.001,.5,.88],glass,2,(0,-1,0))
 tube([mirror(a,.956,.87) for a in angles],1.48,ink,0)
 tube([bonnet(-.35,v) for v in seq(.08,1.5,17)],1.56,'222427',0)
 tube([bonnet(-.316,v) for v in seq(.17,1.44,16)],1.07,'b7bcbe',8 if s<0 else 9)
 tube([roof(t,.703,s,.32) for t in seq(528,1114,48)],1.,'313234')
 tube([roof(t,.78,s,.4) for t in seq(199,484,29)],.79,'636669')
 tube([roof(t,.629,s,.5) for t in seq(1284,1368,10)],.79,'636669')
patch([[pt(x,t,pan(t)) for x in (-184,184)] for t in (230,458,1062,1222,1290)],black,0,(0,0,-1))
def dome(u,t,d=0):
 return roof(t,abs(u)*.70,sign(u),d)
def border(u,k):
 if k<0:return 199.
 if k>3:return 1368.
 return windEdge(abs(u),k>=2,k%2)
us=seq(-1,1,36)
for start,steps in [(-1,30),(1,34),(3,10)]:
 def panel(u,v):
  return dome(u,border(u,start)*(1-v)+border(u,start+1)*v)
 surf(panel,us,seq(0,1,steps),white,1,(0,0,1))
for rear in [False,True]:
 def screen(u,v,d=0):
  t=windEdge(abs(u),rear,False)*(1-v)+windEdge(abs(u),rear,True)*v
  return dome(u,t,d)
 def inset(u,v,d=-1):
  trim=(.057 if rear else .065)+.046*(1-sat(v/.135))**2+.063*(1-sat((1-v)/.14))**2
  return screen(u*(1-trim),.041+v*.91,d)
 def frame(u,v,d=0):return screen(u,v,d)
 axis=(0,-1 if rear else 1,1)
 surf(inset,us,seq(0,1,22),glass,13 if rear else 14,axis,True)
 for a in (0,1):
  pts=[(u,a) for u in us]
  patch([[frame(*p) for p in pts],[inset(*p) for p in pts]],ink,0,axis)
  tube([frame(*p) for p in pts],1.35,ink,0)
 for s in sides:
  pts=[(s,v) for v in seq(0,1,22)]
  patch([[frame(*p) for p in pts],[inset(*p) for p in pts]],ink,0,axis)
  tube([frame(*p) for p in pts],1.26,ink,0)
 if rear:
  # High-mounted rear stop lamp sits just under the glass, not on the paint.
  for r,v,d,c,k in [(4.6,.865,-9.45,ink,0),(2.35,.878,-5.95,'851728',7)]:
   tube([screen(u,v,d) for u in seq(-.27,.27,16)],r,c,k,8)
 else:
  for s in sides:
   tube([screen(s*(u-.11),.066+u*.052,2.5) for u in seq(0,.93,14)],2.2,ink)
   tube([screen(s*(u-.19),.052+u*.102,2.7) for u in seq(0,.52,7)],1.23,ink)
# Transfer faces the trailing camera. Height compensates for foreshortening.
surf(lambda u,t:dome(u,t,1.15),seq(-.83,.83,36),seq(787,943,18),white,11,(0,0,1),True)
# Sculpted shark-fin antenna.
for s in sides:
 patch([[pt(s*w*f,t,z0+(z-z0)*(1-f*f)) for t,w,z,z0 in [(1032,.2,406,402),(1043,5,406,400),(1056,7,408,397),(1073,5,406,394),(1079,4,401,392),(1083,.2,394,391)]] for f in (0,.5,.87,1)],white,1,(s,0,1))
# Detailed cockpit. Rounded upholstery has panel seams and adjustable headrests.
def pad(x,t,z,width,depth,height,c='3b3c40',lean=0,material=15):
 def section(a,b):
  zz=signed_power(sin(b),.48);f=signed_power(cos(b),.48)
  return pt(x+width*f*signed_power(sin(a),.58),t+depth*f*signed_power(cos(a),.58)+lean*zz,z+height*zz)
 surf(section,seq(0,2*pi,16),seq(-1.57,1.57,8),c,material,None)
pad(0,835,93,212,335,14,'151719')
for s in sides:
 pad(s*223,846,177,12,292,80,'212326')
 pad(s*216,851,237,13,273,13,'4e4f54')
 pad(s*214,690,242,3,63,2,'999995')
 # Front seating, side bolsters and piping.
 x=s*108
 pad(x,744,142,75,73,26,'33343a')
 pad(x,808,215,75,21,84,'42444b',24)
 for e in (-1,1):
  pad(x+e*59,792,213,17,21,79,'393b3e',25)
  tube([pt(x+e*51,800+q*21,210+q*74) for q in [-1,0,1]],1,'747579',15)
  tube([pt(x+e*23,829,288),pt(x+e*23,840,320)],2.22,'979799',3)
 pad(x,839,326,45,18,28,'414248',4)
 pad(x,857,326,37,1,21,'38393b',4)
 # Rear bench and separate head restraints.
 for e in (-1,1):tube([pt(s*120+17*e,1089,272),pt(s*120+17*e,1096,298)],2.2,'626469',3)
 pad(s*120,1097,301,42,20,28,'37393b',6)
 pad(s*120,1115,301,34,3,22,'292a2c',6)
pad(0,1050,205,201,27,82,'333537',33)
pad(0,985,142,200,62,27,'424349')
pad(0,1094,290,35,21,22,'393b3e',7)
# Rear shelf, speaker grilles, brake-light housing.
pad(0,1182,279,202,105,11,'292b30')
for s in sides:oval(pt(s*126,1184,291),(36,24,3),'16191c',15,16,5)
pad(0,1250,298,58,34,15,'1c1e22')
# Lower dashboard, instrument cowl, steering wheel, passenger shelf and vents.
pad(0,550,229,222,61,42,'272a30')
pad(0,557,261,217,51,12,'393b3e')
pad(-108,593,270,64,28,15,'1e2024')
pad(0,610,252,46,6,29,'13151a')
pad(0,617,253,42,1,25,'282f38')
pad(0,712,158,28,103,17,'303238')
pad(0,775,186,28,48,17,'45474b')
tube([pt(-108,581,219),pt(-108,657,237)],14,'282b2f',15,10)
def rim(a):return pt(-108+51*cos(a),657-15*sin(a),237+48*sin(a))
tube([rim(a) for a in seq(0,2*pi,40)],5.5,'1b1e22',15,8)
for a in (0,pi,1.5*pi):tube([pt(-108,657,237),rim(a)],4,'58595c',15)
pad(-108,659,237,20,8,14,'2d3135')
# Interior mirror and headlining.
tube([pt(0,679,367),pt(0,704,339)],4,ink,15)
pad(0,705,337,36,6,11,'26282b')
pad(0,711,338,33,1,8,'555b60')
surf(lambda u,v:dome(u,border(u,1)*(1-v)+border(u,2)*v,-10),seq(-1,1,12),seq(0,1,11),'2e3034',15,(0,0,-1))
# Bumper ends, lamp assemblies and pressed rear wall. The signed address q
# continues around the bumper and onto the fender at |q| > 280. Positive d is
# always outward, including the side-facing portion of the lamp.
for rear in (False,True):
 t=1368 if rear else 199;sg=1 if rear else -1;axis=(0,-sg,0)
 ref=[roof(t,u,1) for u in U]
 def polar(q):
  if q<166:return q,1
  a=(min(280,q)-166)*pi/228
  return 166+86*sin(a),cos(a)
 def deckRoot(q):
  return polar(abs(q))[0]*breadth(t,base(t))/252
 def rootZ(q):
  return lin(deckRoot(q),[(x,z) for x,_,z in ref])
 def endZ(q):
  return rootZ(q)-(.9 if rear else 20.8)*polar(abs(q))[1]**1.55
 def endFloor(q):
  return sill(t)+(21 if rear else -4)*cos(q*pi/560)**3
 def outerEdge(tt,z):
  if z<=base(tt):return breadth(tt,z)
  # Evaluate the actual roof/shoulder line under the tapered headlamp.
  rim=[roof(tt,u,1) for u in U[::-1]]
  return lin(z,[(h,x) for x,_,h in rim])
 def cap(q,z,d=0):
  u=abs(q);s=sign(q)
  # The sealed optics taper into the wing instead of standing proud of it.
  d*=1-.31*sat((u-210)/64)*sat((z-165)/12)
  if u>=280:
   tt=t-sg*(u-280)
   return pt(s*(outerEdge(tt,z)+d),tt,z)
  x,f=polar(u);xn=x/252
  a=sqrt(max(0,1-f*f))
  dist=spline(z,[(58,54),(76,61),(85,66),(96,69),(115,71),(145,71),(161,71),(167,69),(178,55),(189,47),(207,46),(235,46),(253,47),(263,49),(273,50),(282,55),(287,55),(299,45)]) if rear else spline(z,[(50,5),(56,12),(64,39),(73,55),(80,61),(89,56),(126,53),(141,55),(151,54),(162,57),(180,58),(203,57),(211,53),(219,45),(230,35)])
  # Recess the central plate and grille, soften the shoulder roll at the sides.
  if rear:
   dist-=sat((z-187)/14)*sat((252-z)/12)*sat((149-u)/24)*6
   dist-=sat((158-z)/29)*sat((233-u)/28)*4
   dist-=sat((u-76)/45)*sat((z-203)/13)*sat((286-z)/14)*8.4
   dist-=sat((u-94)/23)*sat((163-z)/16)*5.7
  else:
   dist-=sat((z-159)/12)*sat((214-z)/8)*sat((150-u)/20)*5
   dist-=sat((z-76)/12)*sat((139-z)/12)*sat((157-u)/23)*6
   # Shape the pockets *under* the optics and outer ducts, keeping the
   # bezels flush with the silhouette of the center face.
   dist-=sat((u-106)/31)*sat((z-160)/17)*sat((221-z)/16)*10.6
   dist-=sat((u-136)/34)*sat((z-77)/16)*sat((160-z)/17)*16.4
   dist-=sat((z-60)/18)*sat((103-z)/20)*3.9
  return pt(s*(xn*outerEdge(t,z)+a*d),t+sg*f*(dist-(8 if rear else 5)*xn*xn+d),z)
 def fascia(q,v):return cap(q,endFloor(q)+(endZ(q)-endFloor(q))*v)
 qs=sorted(set(seq(-280,280,72)+[-166,166]))
 surf(fascia,qs,seq(0,1,35),o=axis)
 def deck(q,v):
  x,y,z=cap(q,endZ(q));h=rootZ(q)
  w=polar(abs(q))[1]**1.55
  arc=(1.1 if rear else 10.6)*v*(1-v)*w
  return (x*v+deckRoot(q)*sign(q)*(1-v),y*v+(760-t)*(1-v),z*v+h*(1-v)+arc)
 surf(deck,qs,[0,.2,.45,.72,.91,1],o=(0,0,1))
 for s in sides:
  q=abs(roof(t,.629 if rear else .78,s)[0])*252/breadth(t,base(t))
  if q>166:q=166+228/pi*m.asin(sat((q-166)/86))
  tube([deck(s*q,v) for v in seq(0,1,9)],.69,'777779',0,5)
 surf(lambda q,u:(cap(q,endFloor(q))[0],(1-u)*cap(q,endFloor(q))[1]+u*(760-t),endFloor(q)-u*7),qs,[0,1],ink,0,(0,0,-1))
 def ribbon(l,h,bot,upper,d,c=ink,k=0,n=14,rows=2):
  def f(q,v):
   z0=lin(abs(q),bot) if isinstance(bot,list) else bot
   z1=lin(abs(q),upper) if isinstance(upper,list) else upper
   return cap(q,z0+(z1-z0)*v,d)
  surf(f,seq(l,h,n),seq(0,1,rows),c,k,axis)
 def seam(points,d=1,r=.95,c=ink,k=0,n=5):
  tube([cap(q,z,d) for q,z in points],r,c,k,n)
 def path(pts,s=1):
  return [(s*u,v) for (a,b),(c,d) in zip(pts,pts[1:]) for u,v in zip(seq(a,c,1+int(m.hypot(a-c,b-d)/10))[:-1],seq(b,d,1+int(m.hypot(a-c,b-d)/10))[:-1])]+[(s*pts[-1][0],pts[-1][1])]
 def lightbed(sideSign,shape,trim,c,k,depth,n=35,rows=5,bulge=0):
  keys=[(a,b) for a,b,_ in shape]
  tops=[(a,b) for a,_,b in shape]
  q0=keys[0][0]+trim;q1=keys[-1][0]-trim
  def point(q,v,w=1):
   lo=lin(q,keys);hi=lin(q,tops)
   f=sat((hi-lo)/12)*trim
   z=lo+f+(hi-lo-2*f)*v+1.35*(v-.5)*sin(w*pi)
   return cap(sideSign*q,z,(depth+bulge*4*v*(1-v)+.6)*w-.6)
  knots=sorted(set(seq(q0,q1,n)+[a for a,_ in keys if q0<a<q1]))
  surf(point,knots,seq(0,1,rows),c,k,(sideSign*.7,axis[1],.06))
  if k in (17,18):
   # Close all four sides of the lens against its gasket and the fender.
   edge='300810' if rear else '15191d'
   for v in (0,1):
    surf(lambda q,w:point(q,v,w),knots,[0,.74,1],edge,0,(0,0,2*v-1))
   for q,o in ((q0,(-sideSign,0,0)),(q1,(0,sg,0))):
    surf(lambda v,w:point(q,v,w),seq(0,1,rows),[0,.74,1],edge,0,o)
 def plate(z,q,depth):
  # Inset ivory plate, graphite backing, four domed screw heads, mark reads
  # correctly from both ends. The deployed application supplies the logo.
  # Return the frame into the stamped recess. A single flat decal
  # would be suspended off the bumper at a grazing angle.
  for sideSign in (-1,1):
   surf(lambda y,h:cap((q+2)*sideSign,y,h),seq(z-19,z+19,8),[-1,depth],ink,0,(sideSign,0,0))
   surf(lambda x,h:cap(x,z+sideSign*19,h),seq(-q-2,q+2,16),[-1,depth],ink,0,(0,0,sideSign))
  ribbon(-q-2,q+2,z-19,z+19,depth,ink,0,16,4)
  ribbon(-q,q,z-16,z+16,depth+1.3,'f4f2e9',0,16,4)
  surf(lambda u,v:cap(sg*(u-.5)*q*1.52,z+q*.113*(1-2*v),depth+2.0),seq(0,1,16),[0,.5,1],white,11,axis,True)
  for a in sides:
   for b in sides:oval(cap(a*(q-5),z+10*b,depth+2.1),(1.5,1.1,1.5),'65646a',3,6,3)
 if rear:
  # Pressed trunk face, shaped lip, lower bumper break and the number plate.
  seam([(q,endZ(q)-4.6) for q in seq(-208,208,41)],.75,.74,'6b6766')
  seam(path([(-160,276),(-157,246),(-151,208),(-144,194),(-135,189),(135,189),(144,194),(151,208),(157,246),(160,276)]),.98,.94,'393534')
  seam([(q,169+6*(abs(q)/281)**2)for q in seq(-280,280,46)],.94,.68,'898782')
  ribbon(-208,208,[(0,78),(180,82),(208,102)],[(0,119),(125,121),(193,133),(208,129)],2.6,ink,0,40,6)
  for s in sides:
   seam(path([(280,175),(288,174.2),(301,171),(323,168),(348,165),(376,162)],s),.68,.58,'8b8886')
   # Black diffuser returns up the corners, as in the side reference.
   ribbon(s*189,s*266,[(189,85),(231,78),(266,78)],[(189,132),(209,140),(220,137),(242,113),(266,78.5)],2.9,ink,0,20,5)
   seam(path([(0,117),(124,119),(166,124),(204,136),(215,136),(225,131),(240,114)],s),4,1.4,'969999',3)
   # Recessed exhaust outlet, dark inner rim, polished trapezoidal edge.
   ribbon(s*116,s*183,[(116,102),(124,91),(173,91),(183,106)],[(116,108),(139,111),(178,116),(183,113)],4.7,'040506',0,10,3)
   seam(path([(116,107),(118,100),(124,91),(170,91),(177,97),(183,112),(178,115),(122,110),(116,107)],s),6,2.3,'b6b7b8',3,6)
   seam(path([(123,105),(129,96),(169,96),(175,110),(123,105)],s),5.8,.85,'4b4d52',3)
   # Park assist sensors and ruby reflector above the return.
   for q in (71,192):
    oval(cap(q*s,157,1.45),(3.3,1.4,3.3),'71706e',0,10,4)
    oval(cap(q*s,157,2.2),(2.6,1.2,2.6),white,1,10,4)
   seam(path([(157,145),(185,146),(208,148)],s),2.4,3.1,'450914',5)
   seam(path([(158,145),(186,146),(207,148)],s),4,1.9,'9e1b25',5)
  for q in (-75,-47,-19,19,47,75):
   seam([(q,87),(q,104),(q,117)],4,1.15,'383a3e',0)
  seam([(q,253+2*sat(abs(q)/148)) for q in seq(-105,105,22)],2.9,2.3,'b9b4ae',3)
  seam([(q,249) for q in seq(-84,84,17)],3,1.45,'2f3032',0)
  oval(cap(0,247,5),(4.6,1.8,3.6),black,0,10,5)
  oval(cap(0,247,6.6),(2,1.5,2),'788f9b',16,8,4)
  plate(220,70,2.9)
  for s in sides:
   # Three levels behind a single curved red cover. All emission parts use the
   # car's brake, tail-light and indicator channels, including the rear sides.
   shape=[(104,258,264),(119,250,267),(150,248,270),(158,246,271),(165,221,271),(171,214,271),(205,214,271),(235,215,270),(263,216,270),(266,219,270),(284,261,269),(285,264,267)]
   lightbed(s,shape,0,black,0,1.45)
   lightbed(s,shape,1.7,'590b15',5,2.6)
   lightbed(s,shape,2.8,'460912',5,3.25)
   guide=[(113,259),(154,260),(197,260),(221,259),(226,256),(228,251),(228,229),(223,224),(218,223),(171,223)]
   seam(path(guide,s),4.9,4.15,'80171c',6,7)
   seam(path(guide,s),8.05,1.65,'b8302b',7,5)
   seam(path([(113,264),(180,266),(224,265),(239,263),(263,263)],s),5.1,.84,'bc4242',5)
   for z in (231,236,241):
    seam(path([(171,z),(202,z+.6),(219,z+1.6)],s),5.5,1.86,'a91c23',7)
   ribbon(169*s,219*s,246,253,4.7,'230e0b',0,12)
   for i in range(8):
    q=170+i*6
    ribbon(q*s,(q+4.9)*s,247.5,251.5,5.8,'924120',8 if s<0 else 9,1,1)
   # Internal flutes under the side return and rear-facing vertical light blade.
   for i in range(7):
    q=236+i*5
    seam([(s*q,226),(s*(q+4),244),(s*(q+5),259)],4,1.0,'882329',5,4)
   seam(path([(234,224),(236,251),(239,260)],s),5.7,1.5,'951619',6)
   seam(path([(239,222),(256,222),(264,224)],s),4.2,1.35,'8c1620',5)
   lightbed(s,shape,.8,'9f222b',18,9.4,39,6,1.85)
 else:
  # Twin grille openings, blade-like satin edge and black vanes.
  ribbon(-136,136,[(0,162),(102,163),(116,168),(130,188),(136,208)],210,2.3,black,0,38,9)
  seam(path([(-136,210),(-132,191),(-121,173),(-112,166),(-98,163),(98,163),(112,166),(121,173),(132,191),(136,210),(-136,210)]),4.5,1.92,'a9abaa',3)
  for q in range(-118,119,10):
   a=165+12*(abs(q)/118)**6
   ribbon(q-1.05,q+1.05,a,207,4,'35393b',0,1,4)
   ribbon(q+.5,q+1.25,a+1,206,4.7,'6b6b69',3,1,4)
  for z in (174,189,202):
   seam([(q,z) for q in seq(-115,115,17)],3.2,.75,'35393a',0,4)
  ribbon(-150,150,81,[(0,134),(108,132),(125,127),(150,85)],3,black,0,40,6)
  for ksign in (-1,1):
   # Seal the side ends of the stacked slats with a swept outer bezel.
   def lower_return(z,d):
    return cap(ksign*(146-(z-85)*.55),z,d)
   surf(lower_return,seq(84,128,16),[-.6,3.,6.7],ink,0,(ksign,0,.4))
   tube([lower_return(z,6.5) for z in seq(84,128,16)],1.35,'212326',0,6)
  for z in (88,97,106,115,124):
   span=145-(z-85)*.55
   seam([(q,z)for q in seq(-span,span,19)],5.5,1.52,'373b3f',0,5)
  plate(148,65,6)
  for s in sides:
   seam(path([(325,204),(348,208),(366,210),(374,207),(381,202)],s),.78,.62,'858589')
   # Headlight extends over the fender to t = 258. Side view derives from
   # the original photograph, with the outboard tip tapering into the shoulder.
   shape=[(133,187,206),(145,179,210),(168,178,212),(205,178,212),(225,178,211),(247,178,207),(266,178,204),(280,179,204),(296,180,206),(304,182,208),(334,215,220),(339,218,219.8)]
   lightbed(s,shape,0,ink,0,1.75,45)
   lightbed(s,shape,1.8,'343b41',3,2.72,45)
   ribbon(151*s,220*s,192,207,3.5,'090e16',0,17,3)
   for q in (166,195):
    # Projector shroud and convex projector lens.
    seam([(s*(q+10*cos(a)),199.7+6.85*sin(a)) for a in seq(0,2*pi,17)],4.62,1.6,'9fa3a5',16,5)
    oval(cap(s*q,199.7,5.35),(7.1,2.55,5.1),'516579',2,12,6)
    seam([(s*(q+j),202.75) for j in (-5,0,5)],7.5,.95,'afcddf',16)
    oval(cap(s*q,199.7,8.1),(3.5,1.08,2.75),'708896',10,10,4)
   seam(path([(142,189),(196,190),(244,192),(280,195),(303,197),(312,200)],s),6,3.35,'78818a',16,6)
   seam(path([(141,189),(196,190),(244,192),(280,195),(303,197),(312,200)],s),8.52,2.13,'e0f3ff',10,6)
   seam(path([(160,183),(243,183),(282,184),(300,187)],s),5,.92,'d0d4ce',16)
   # Repeat the amber return on the front face below the running light.
   for q in range(168,225,8):
    ribbon(s*q,s*(q+6.7),181,184.5,7.7,'7c6c58',8 if s<0 else 9,1,1)
   seam(path([(248,190),(256,199),(264,201),(286,202),(301,204)],s),4.8,1.6,'bac8d1',16)
   seam(path([(300,189),(313,200),(325,211),(331,215)],s),5,1.65,'dfe9ec',10)
   seam(path([(311,204),(323,211),(332,217)],s),7.6,1.35,'997e55',8 if s<0 else 9)
   for q in (260,272,284,296):
    seam(path([(q,186),(q+2,189)],s),4,.75,'666669',16,4)
   lightbed(s,shape,.92,'a5becd',17,10.45,51,6,2)
   # Bumper intakes run into hooked corners like the side reference.
   inlet=[(169,104,108),(176,91,133),(193,88,142),(238,90,145),(258,92,147),(267,98,145),(274,106,133),(279,111,116)]
   lightbed(s,inlet,0,'3a3c3d',0,2.1,21,4)
   lightbed(s,inlet,2.2,black,0,3.4,21,4)
   for q in range(184,267,8):
    seam(path([(q+6,96),(q+2,112),(q-4,137)],s),4.6,1.5,'363638',0)
   seam(path([(157,80),(215,79),(254,79),(271,78),(278,81),(281,87),(278,107),(269,135),(264,145)],s),3,2.72,'151719',0)
  seam([(q,80) for q in seq(-157,157,33)],4,2.9,ink)

# Ten-spoke dual finish wheels. Each outer face follows the visible milling
# bands in the Comfort reference, measured about the two wheel centres.
for s in sides:
 for t in (344,1176):
  front=t==344
  def wheel(a,r,d):return pt(s*(231+d),t+r*cos(a),98+r*sin(a))
  def lathe(profile,c,k,n=72):
   # Profile progresses from the tyre's inner bead to its outer sidewall.
   # Using identical angular samples at joined edges keeps the seams closed.
   angles=seq(0,2*pi,n)
   dr,dd=np.gradient(np.asarray(profile,float),axis=0).T
   ns=[[(s*-rr,-cos(a)*d,sin(a)*d) for a in angles] for rr,d in zip(dr,dd)]
   uv=[[((d+34)/68,i/n) for i in range(n+1)] for r,d in profile] if k==4 else None
   patch([[wheel(a,r,d) for a in angles] for r,d in profile],c,k+100,uv=uv,norms=ns)
  # Rounded shoulders, four sunken longitudinal channels, bead and raised
  # protecting ribs. Keep the rolling radius equal to the physics datum.
  lathe([(76,-28),(83,-32.4),(91,-32.2),(95,-29.3),(97,-25),(98,-20)],'18191c',4)
  start=-20
  for d in (-16,-5,5,16):
   lathe([(98 if start==-20 else 97.85,start),(98,d-1.6),(97.85,d-1.3)],'18191c',4)
   lathe([(97.85,d-1.3),(96.25,d-.88),(96.25,d+.88),(97.85,d+1.3)],'090a0c',4)
   start=d+1.3
  lathe([(97.85,start),(97.77,18),(97.82,20),(97.7,23.5),(96.6,27),
         (95,29.3),(92.1,32.35),(90.4,33.22),(89.6,33.24),
         (89.3,33.56),(88.9,33.63),(88.3,33.29),(84.1,33.5),
         (83.6,33.88),(83.1,33.9),(82.6,33.46),(81,33.08),(80,32.1),(77,30.4)],'19191c',4)
  # Shoulder cuts extend to the outer edge, following the rounded tread.
  for j in range(72):
   a=2*pi*j/72.
   groove=[(97.97,18.15,0),(98,20,.33),(97.88,23.5,1.25),
           (96.77,27,2.10),(95.16,29.3,2.65),(92.22,32.4,2.93)]
   patch([[wheel(a+(u+x)/r,r,d) for x in (-.54,.54)] for r,d,u in groove],'090a0c',104,(s,0,0),
         uv=[[(d/68+.5,(a+(u+x)/r)/(2*pi)) for x in (-.54,.54)] for r,d,u in groove])
   # Staggered transverse cuts join the drainage channels, with opposing
   # slopes across the crown. Place them on the tyre tangent, not a billboard.
   for l,h,turn in [(-14.65,-6.35,-1),(-3.65,3.65,1),(6.35,14.65,1)]:
    def sipe(v,x):
     d=l+(h-l)*v
     phi=a+(turn*(2.4*v+1.95*sin(v*1.8))+x+.3*d)/98
     return phi,d,98.-.12*(2*v-1)**2
    grid=[[sipe(v,x) for x in (-.42,.42)] for v in (0,.37,.67,1)]
    patch([[wheel(p,r,d) for p,d,r in row] for row in grid],'0b0b0d',104,
          (0,-cos(a),sin(a)),uv=[[(d/68+.5,p/(2*pi)) for p,d,r in row] for row in grid])
   if j%18<7:
    for offset in (0,.025,.05,.075):
     stripe=[(84.5,33.56,0),(87,33.53,.016),(88.05,33.39,.02)]
     patch([[wheel(a+offset+b+o,r,d) for o in (0,.009)] for r,d,b in stripe],
           '202125',104,(s,0,0),uv=[[(d/68+.5,(a+offset+b+o)/(2*pi)) for o in (0,.009)] for r,d,b in stripe])
  # Gloss-black barrel with a narrow, turned silver lip and inner reveal.
  lathe([(80,-29),(80,30.8),(79.95,32.6),(79.15,33.55)],'242427',3)
  lathe([(79.15,33.55),(78.7,33.96),(77.35,33.92),(77,33.47)],'f1f2f2',3)
  lathe([(77,33.47),(76.4,31.2),(75.7,30.7),(73.7,29.7),(72.3,24),
         (71,8),(71,-27),(77,-29),(80,-29)],'131418',3)
  lathe([(74.65,30.2),(74.32,30.6),(73.92,30.2)],'545459',3)
  # Vented disc, concentric swept annulus and hat.
  lathe([(58,-3),(60,1),(60,8.5),(59,10),(30,10),(24,19),(17,19)],'353537',3,48)
  lathe([(58.4,10.03),(57,10.53),(54,10.57),(42.5,10.62),(37.5,10.45),(36.9,10.06)],'5a5f68',3,56)
  lathe([(60,3.6),(60.15,4.15),(60.15,6),(60,6.5)],'121317',0,48)
  # Fixed graphite caliper. Shader and QA recognize its material, bounds and colour.
  oval(pt(s*247,t+54,108),(7,13,27),'555861',0,10,6)
  # Convex five-lug carrier and recessed centre cap.
  lathe([(23,15),(23,22),(21,24.1),(18,25.3),(12,25.7),(9.7,26)],'1a1b1d',3,40)
  lathe([(9.7,26),(9.4,27.25),(8.15,27.3),(7.96,26.9)],'e7e7e7',3,36)
  lathe([(7.96,26.9),(6.97,27.24),(.003,27.58)],'151519',3,30)
  # Small bright sweep in the hub medallion.
  patch([[pt(s*(231+27.83),t+x,98+1.16*sin((x-1.1)*.59)+h) for x in seq(-5.6,5.6,11)]
         for h in [-.56,.56]],'d0d1d2',103,(s,0,0))
  for k in range(5):
   phi=m.radians(16+72*k if not front else 14+72*k)
   def bolt(a,r,d):
    return pt(s*(231+d),t+15.1*cos(phi)+r*cos(a),98+15.1*sin(phi)+r*sin(a))
   patch([[bolt(a,r,d) for a in seq(0,2*pi,12)] for r,d in
          [(4.53,24.84),(4.06,26.31),(3.32,26.64),(2.87,25.8),(.005,25.9)]],'0a0b0c',103,(s,0,0))
   patch([[bolt(a,r,d) for a in seq(0,2*pi,6)] for r,d in
          [(2.53,25.8),(2.5,26.9),(2.18,27.53),(1.86,27.58)]],'aaa9aa',103,(s,0,0))
   patch([[bolt(a,r,d) for a in seq(0,2*pi,6)] for r,d in
          [(1.86,27.58),(1.29,27.17),(.01,27.19)]],'393b40',103,(s,0,0))
  # Individual spoke centreline angles at the hub, midspan and rim. The black
  # blade continues behind the diamond-cut face, including the shadowed blades.
  spokes=[
   (33,28.5,23.75,1.),(49,48,48,0.),(66,72,73.5,.91),(114,111,105,1.14),
   (143,150,155,1.18),(195,191,188,1.),(220,224,227,1.12),
   (260,259,261,.99),(297,300,301.5,1.12),(340,346,349.5,1.)
  ] if front else [
   (14,11,10,.20),(49,49.5,50.25,1.33),(82,81,81,0.),
   (114,112.5,114,1.16),(141,141,141,0.),(175,178,179,1.27),
   (208,208,208,.18),(250,249,245,1.34),(289,292,295,.10),
   (347,346,346,1.3)]
  for j,(a0,a1,a2,mill) in enumerate(spokes):
   # Profile radius, half-width, crown depth, width of machined strip.
   prof=[(12.9,4.3,25.1,1.32),(16.5,5.,26.45,1.54),(22,5.2,28.5,1.26),
         (37,5.55,31.9,1.53),(53,6.39,33.43,2.26),(70,7.45,33.8,3.21),
         (75,8.32,33.41,3.6),(77.6,8.97,33.02,3.93)]
   flip=-1 if j%2 else 1
   def spoke(r,w,d):
    phase=m.radians(spline(r,[(16,a0),(40,a1),(76,a2)]))
    return wheel(phase+w/r,r,d)
   # Deep return under the chamfer is visible from oblique game cameras.
   patch([[spoke(r,w*(f+.23)*flip,d-h) for f,h in
           [(-.77,6),(-1,1.4),(-.86,.36),(-.4,0),(.62,.22),(.93,1.02),(1,2.2),(.82,7.6)]]
          for r,w,d,b in prof],'151619',103,(s,0,0))
   if mill>0:
    patch([[spoke(r,flip*f*b*mill,d+h) for f,h in
           [(-1,.16),(-.84,.63),(.58,.78),(1,.30)]] for r,w,d,b in prof],
           'edefef' if mill>.3 else '909397',103,(s,0,0))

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
import sys
target=pathlib.Path(sys.argv[1]) if len(sys.argv)>1 else pathlib.Path(__file__).with_name('car.bin')
with target.open('wb') as f:
 f.write(struct.pack('<II',len(v),i.size));v.tofile(f);i.tofile(f)
