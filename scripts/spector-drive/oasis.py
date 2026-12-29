"""Procedural courtyard houses, date gardens and sparse roadside scrub.
Metres. +Z up, +Y along the road. Offline geometry only. No asset dependencies.
Run python3 oasis.py to regenerate oasis.bin alongside this file.
"""
from pathlib import Path
from math import pi, sin, cos, hypot, sqrt
import struct
import random
import numpy as np

rng=random.Random(1103)
R,C=rng.uniform,rng.choice
tau=2*pi
verts=[]
inds=[]
palms=[]
buildings=[]
wood=(.34,.216,.137)
dark=(.103,.075,.058)
ivory=(.844,.724,.566)

def mid(y):
    return 22*(1-cos(y/73))
def ground(x,y):
    d=abs(x-mid(y))
    f=min(1,max(0,(d-9)/10))
    return -.09+min(5,max(0,d-20)*.065)+f*(.48*sin(.28*x+.15*y)+.42*sin(.13*x-.27*y)+.14*cos(.7*x+.21*y)+.11*sin(.6*x-.45*y))
def mul(a,k):
    return a[0]*k,a[1]*k,a[2]*k
def add(a,b):
    return a[0]+b[0],a[1]+b[1],a[2]+b[2]
def at(a,b,k):
    return a[0]+b[0]*k,a[1]+b[1]*k,a[2]+b[2]*k
def unit(a):
    return mul(a,1/max(.000001,sqrt(sum(x*x for x in a))))
def v(pos,n,col,kind=22):
    verts.append((*pos,*n,*col,kind,0,0))
    return len(verts)-1
def tri(a,b,c):
    inds.extend((a,b,c))
def quad(a,b,c,d):
    inds.extend((a,b,c,a,c,d))
def face(a,b,c,d,n,col,ao=1,kind=22):
    base=mul(col,ao)
    quad(v(a,n,base,kind),v(b,n,base,kind),v(c,n,col,kind),v(d,n,col,kind))
def axis(a):
    return (cos(a),sin(a),0)
up=(0,0,1)
def pole(p,r,h,color,n=6):
    row=[]
    for i in range(n):
        a=axis(i*tau/n)
        row.append((v(at(p,a,r),a,mul(color,.74)),v(at(at(p,a,r*.92),up,h),a,color)))
    for i,(lo,hi) in enumerate(row):
        quad(row[i-1][0],lo,hi,row[i-1][1])

def palm(x,y,H,near):
    # Slightly bent stipes. The upper rings are rougher under last year's crown.
    palms.append((x,y))
    p=(x,y,ground(x,y)-.15)
    lean=axis(R(-pi,pi))
    side=axis(R(-pi,pi))
    bend=R(-.12,.12)*H
    rad=R(.175,.255)*(.8+.2*H/7)
    trunk=mul((.458,.295,.17),R(.88,1.14))
    layers=round(H*(2.65 if near else 1.25))
    sides=9 if near else 6
    last=[]
    phase=R(0,tau)
    for j in range(layers+1):
        t=j/layers
        h=at(at(at(p,up,t*H),lean,bend*t*(1.63-.63*t)),side,.12*sin(pi*t))
        row=[]
        size=rad*(1+(.22 if j%2 else -.06)+.4*(1-t)**8+.48*t**7)
        shade=(.8+.25*sin(t*pi)-.34*t**7)*(.94 if j%2 else .73)
        for i in range(sides):
            a=phase+(i+.5*(j%2))*tau/sides
            n=axis(a)
            pos=at(at(h,n,size*R(.94,1.04)),up,R(-.07,.07))
            row.append(v(pos,unit(add(n,(0,0,R(-.31,.21)))),mul(trunk,shade*R(.83,1.17))))
        if last:
            for k in range(sides):
                quad(last[k-1],last[k],row[k],row[k-1])
        last=row
    # Lower remnants of old fronds and fruit stalks, densely shaded near trunk.
    for i in range(20 if near else 10):
        n=axis(tau*i/19)
        tangent=(-n[1],n[0],0)
        a=at(at(h,n,rad),up,R(-.26,.12))
        b=at(at(a,n,R(.09,.38)),up,R(-1.2,-.35))
        c=mul((.52,.317,.126),R(.69,1.18))
        tri(v(at(a,tangent,-.16),n,mul(c,.53),21),v(at(a,tangent,.16),n,mul(c,.53),21),v(b,n,c,21))
    # Golden-angle spread with separate pinnae along a compound leaf. The
    # rachis droops towards older leaves, outer tips trail the prevailing wind.
    N=rng.randint(25,31) if near else rng.randint(21,25)
    green=R(.80,1.12)
    scale=R(.9,1.09)*min(1.12,.63+H*.055)
    for j in range(N):
        age=(j+R(-.25,.25))/N
        a=phase+j*2.39996+R(-.145,.145)
        direction=axis(a)
        cross=(-direction[1],direction[0],0)
        out=(.25+3.02*sin(age*2.16))*scale*R(.8,1.07)
        end=(3.12-5.2*age)*scale*R(.76,1.10)
        arch=R(.64,.96)*scale
        sway=R(-.54,.54)
        slope=R(-.38,.38)
        span=R(.33,.53)*scale
        base=at(at(h,up,.3-.54*age),direction,.15)
        def point(t):
            return at(at(at(base,direction,out*t),cross,sway*t*t),up,t*(end+arch*4*(1-t)))
        color=mul(C([(.27,.365,.208),(.31,.39,.215),(.365,.406,.20),(.315,.37,.18),(.27,.34,.216)]),green*R(.78,1.24))
        if age>.76: color=mul((.456,.396,.17),R(.76,1.07))
        rib=mul((.564,.47,.23),R(.74,1.1))
        normal=unit((-direction[0]*end*.32,-direction[1]*end*.32,1))
        count=9 if near else 5
        prev=None
        for i in range(count+1):
            t=i/count
            P=point(t)
            w=(.046+.042*sin(t*pi))*(1.09-t)
            ribcol=mul(rib,.44+.53*t**.52)
            left=v(at(P,cross,-w),normal,ribcol,21)
            right=v(at(P,cross,w),normal,ribcol,21)
            if i: quad(prev[0],prev[1],right,left)
            prev=left,right
        # Coarser leaflet bundles in distant crowns.
        count=(rng.randint(16,21) if near else rng.randint(7,10))
        for sign in (-1,1):
            for i in range(count):
                t=(i+R(.06,.31))/count
                t=.12+.85*t
                width=span*(.21+.88*sin(t*pi)**.7)*R(.79,1.14)
                start=point(t-.43/count)
                tail=point(min(1,t+R(.57,.82)/count))
                tip=at(at(point(t+(.035+.038*t)*R(.72,1.21)),cross,width*sign),up,width*(slope*sign+R(-.63,.16)))
                n=unit(at(at(normal,cross,sign*R(-.19,.68)),direction,R(-.24,.24)))
                c=mul(color,(.36+.79*t**.52)*R(.89,1.08))
                tri(v(start,n,mul(c,.85),21),v(tail,n,c,21),v(tip,n,mul(c,1.2),21))

def plant(x,y,H,reed):
    base=(x,y,ground(x,y)-.043)
    grassy=C([(.68,.492,.23),(.63,.514,.26),(.596,.433,.21),(.629,.527,.302)])
    sage=C([(.393,.381,.183),(.39,.397,.258),(.477,.438,.209),(.388,.34,.183)])
    color=mul(grassy if reed else sage,R(.77,1.14))
    count=rng.randint(7,14) if reed else rng.randint(16,26)
    for i in range(count):
        a=R(-pi,pi)
        n=axis(a)
        c=(-n[1],n[0],0)
        spread=R(.1,1)
        width=H*R(.026,.1) if reed else H*R(.083,.203)
        p=at(base,n,spread*H*.25)
        tip=at(at(p,n,H*spread*(.67 if reed else 1.13)),up,H*(1.2-.45*spread)*R(.52,1.32))
        normal=unit((n[0],n[1],R(.15,1.26)))
        shade=mul(color,R(.8,1.14))
        if reed:
            tri(v(at(p,c,-width),normal,mul(shade,.49),21),v(at(p,c,width),normal,mul(shade,.49),21),v(tip,normal,mul(shade,1.16),21))
        else:
            m=at(mul(add(p,tip),.5),up,H*.087)
            l=v(at(m,c,-width),normal,shade,21)
            r=v(at(m,c,width),normal,shade,21)
            tri(v(p,normal,mul(shade,.37),21),r,l)
            tri(l,r,v(tip,normal,mul(shade,1.13),21))
            side=at(at(m,c,width*C([-1,1])*1.71),up,H*R(.12,.35))
            tri(l,r,v(side,normal,mul(shade,1.03),21))
def house(x,y,W,D,floors,angle,tower=False,hero=False):
    # Battered clay walls and raised parapet. Openings are modeled in relief
    # against each wall's local sloping plane, including sunken wooden shutters.
    buildings.append((x,y,W,D))
    ex=axis(angle)
    ey=axis(angle+pi/2)
    p=(x,y,max(ground(*add(at((x,y,0),ex,dx),mul(ey,dy))[:2]) for dx in (-W/2,0,W/2) for dy in (-D/2,0,D/2))+.19)
    earth=mul(C([(.719,.504,.327),(.693,.464,.285),(.656,.432,.27),(.666,.478,.323),(.74,.545,.368)]),R(.89,1.06))
    rise=R(2.65,3.21)
    H=rise*floors+R(.43,.78)
    taper=.043 if tower else .031
    roof=[]
    for i,(n,along,span,depth) in enumerate([(mul(ey,-1),ex,W,D),(ex,ey,D,W),(ey,mul(ex,-1),W,D),(mul(ex,-1),mul(ey,-1),D,W)]):
        def wp(l,h,d=0):
            return at(at(at(p,along,l),n,depth/2+d-h*taper),up,h)
        def wall(L,R,A,B,cc,offset=.013,shade=1):
            face(wp(L,A,offset),wp(R,A,offset),wp(R,B,offset),wp(L,B,offset),N,cc,shade)
        def bound(L,R,A,B,cc,b,depth=.063):
            wall(L-b,L,A,B,cc,depth,.74)
            wall(R,R+b,A,B,cc,depth,.82)
            wall(L-b,R+b,B,B+b,cc,depth,.84)
            wall(L-b,R+b,A-b,A,mul(cc,.76),depth)
        N=unit(at(n,up,taper))
        knots=[(-2.6,.435),(-.03,.72),(.4,.93),(H-.79,.96),(H,1.01)]
        a,b=None,None
        for z,k in knots:
            u=span/2-z*taper
            now=v(wp(-u,z),N,mul(earth,k)),v(wp(u,z),N,mul(earth,k*.987))
            if a is not None: quad(a,b,now[1],now[0])
            a,b=now
        roof.append(v(wp(-u,H),up,mul(earth,.9)))
        # Exposed mudbrick at weather-worn edges, raised coping and lime patches.
        if i in (0,3):
            weather=random.Random(round(x*453+y*97+13*i))
            wall(-u,u,H-.091,H,mul(earth,1.10),.023)
            for sign in (-1,1):
                for j in range(round(H/.189)):
                    if weather.random()>.68: continue
                    z=j*.189
                    k=span/2-(z+.22)*taper-.012
                    length=.224+.19*(j%2)+weather.uniform(-.044,.062)
                    a1,b1=sorted([sign*k,sign*(k-length)])
                    wall(a1,b1,z,z+.179,mul(earth,weather.uniform(.893,1.064)),.019,.917)
            if hero:
                for j in range(round(2*u/.46)):
                    loc=-u+.24+j*.46
                    wall(loc-.05,loc+.05,H-.417,H-.284,mul(earth,.72),.014)
        # Protruding palm-beam ends beneath roof line.
        if i in (0,3):
            for j in range(1,int(2*u/.58)):
                l=-u+j*.58
                beam=R(.125,.31)
                z=H-.75
                wall(l-.058,l+.058,z-.045,z+.055,wood,beam)
                face(wp(l-.058,z-.045),wp(l-.058,z-.045,beam),wp(l-.058,z+.055,beam),wp(l-.058,z+.055),mul(along,-1),wood,.71)
                face(wp(l-.058,z+.055),wp(l-.058,z+.055,beam),wp(l+.058,z+.055,beam),wp(l+.058,z+.055),up,mul(wood,1.22))
        if tower:
            # Sandstone watchtower crown: stepped merlons catch the sun.
            count=max(3,round((2*u)/1.19))
            for s in range(count):
                l=2*u*((s+.5)/count-.5)
                for half,h1,h2 in ((.32,H-.012,H+.32),(.175,H+.32,H+.53)):
                    a1=wp(l-half,h1,.012)
                    b1=wp(l+half,h1,.012)
                    c1=wp(l+half,h2,.012)
                    d1=wp(l-half,h2,.012)
                    a2,b2,c2,d2=[at(k,n,-.29) for k in (a1,b1,c1,d1)]
                    face(a1,b1,c1,d1,N,earth,.97)
                    face(b1,b2,c2,c1,along,earth)
                    face(a2,a1,d1,d2,mul(along,-1),earth)
                    face(b2,a2,d2,c2,mul(n,-1),earth)
                    face(d1,c1,c2,d2,up,earth)
            wall(-u,u,H-.42,H-.17,ivory)
        # Dried palm wood entry, lintels and narrow upper ventilation holes.
        entrance=3
        if i==entrance:
            l=-.33*u
            z=R(1.84,2.07)
            plank=mul(C([wood,(.24,.22,.161),(.28,.165,.077),(.16,.251,.245)]),R(.77,1.1))
            wall(l-.6,l+.6,-.05,z,dark,.026)
            bound(l-.6,l+.6,-.05,z,mul(earth,1.15),.113)
            for j in range(6):
                X=l-.528+j*.176
                wall(X,X+.168,.006,z-.1,mul(plank,R(.88,1.04)),.058,.72)
            for h in (.27,.96,z-.33): wall(l-.522,l+.522,h,h+.056,mul(plank,.65),.069)
            wall(l-.83,l+.83,z+.064,z+.184,wood,.105)
            for j in range(3):
                wall(l-.38+j*.32,l-.22+j*.32,z+.32,z+.49,dark,.035)
            for j in range(9 if hero else 7):
                h=-.17*j
                off=.39+j*.31
                face(wp(l-.77,h-.17,off),wp(l+.76,h-.17,off),wp(l+.76,h,off),wp(l-.77,h,off),N,mul(earth,.77),.79)
                face(wp(l-.77,h,off),wp(l+.76,h,off),wp(l+.76,h,off-.43),wp(l-.77,h,off-.43),up,mul(earth,1.08))
                for edge,sign in ((l-.77,-1),(l+.76,1)):
                    face(wp(edge,-2.,off-.32),wp(edge,-2.,off),wp(edge,h,off),wp(edge,h,off-.32),mul(along,sign),mul(earth,.89),.62)
        for level in range(floors):
            count=max(2,round(2*u/2.08))
            for j in range(count):
                k=((j+.5)/count-.5)*2*u
                if i==entrance and not level and abs(k-l)<1.3: continue
                if rng.random() < (.083 if level else .33): continue
                h1=level*rise+(1.28 if not level else .89)
                h2=h1+(.62 if not level else 1.02)
                width=.128 if not level else .263
                if tower: width=.135
                wall(k-width,k+width,h1,h2,dark,.021)
                wall(k-width*.74,k+width*.74,h1+.018,h2-.181,mul(wood,.57),.032,.73)
                if level and not tower and i in (0,3):
                    bound(k-width,k+width,h1,h2,ivory if hero else mul(earth,1.06),.067)
                    wall(k-width-.036,k+width+.136,h2,h2+.068,wood,.073)
                    wall(k-.024,k+.024,h1,h2,wood,.055)
                    wall(k-width,k+width,h1+.32,h1+.37,wood,.051)
    quad(*roof)
    if hero:
        # Timber shade canopy against the street-facing side, low woven awning.
        d=R(1.44,2.13)
        a=at(at(at(p,ex,-W/2-d),ey,-D*.4),up,2.12)
        b=at(a,ey,.8*D)
        c=at(at(b,ex,d+.2),up,.42)
        e=at(at(a,ex,d+.2),up,.42)
        coat=mul((.594,.416,.243),R(.7,1))
        face(a,b,c,e,unit(at(up,ex,-.21)),coat,.82,21)
        face(at(a,up,-.14),at(b,up,-.14),b,a,mul(ex,-1),coat,.7)
        for t in (0, .36, .55, 1):
            pole(at(at(a,up,-4.07),ey,.8*D*t),.057,4.14,wood)

def village():
    # Two alleys interrupted by courtyards, rising to a fortified compound.
    for y,dx,w,d,h,hero in [(113,22,6.2,7.3,1,False),(123,21,8,9.4,2,True),
                             (133.3,19,6.2,8.9,1,True),(147.6,24,9,7.3,2,False),
                             (158,21,7,9.6,2,True),(168,22,8.4,8.1,1,False),
                             (176.4,22,7.2,6.6,2,True)]:
        house(mid(y)+dx,y,w,d,h,-.247+R(-.074,.074),hero=hero)
    for dx in (32,42.2,51):
        for j in range(7):
            y=114+j*10+R(-1.1,1)
            if dx==51 and j>=3 or dx==42.2 and j>=3 or dx==32 and j>=5: continue
            if dx==42.2 and j==2:
                house(mid(y)+dx,y,6.7,6.7,4,-.23,tower=True)
            elif rng.random()<.84:
                house(mid(y)+dx+R(-.87,.87),y,R(6.4,8.3),R(6.8,9.18),C([1,2,2,2,3]),-.2+R(-.12,.12))
    # Gapped orchard walls, worn and leaning.
    for dx,y,size in [(17,104,5.6),(16,110,10.4),(17.6,147,7.3),(19.1,182,9.8),(19.6,192,8)]:
        x=mid(y)+dx
        k=R(.9,1.17)
        a=b=None
        for i in range(9):
            py=y+size*(i/8-.5)
            px=mid(py)+dx
            h=ground(x,y)+k+R(-.13,.12)
            c=mul((.628,.43,.271),R(.86,1.0))
            u=v((px,py,-1.5),(-1,0,0),mul(c,.52))
            t=v((px+.1,py,h),(-1,0,0),c)
            s=v((px+.56,py,h),up,c)
            if a is not None:
                quad(a,u,t,b)
                quad(b,t,s,f)
            a,b,f=u,t,s

def gardens():
    # Primary trees frame the road in irregular clumps, with a long open
    # section across the bend to preserve the sandstone vista.
    for y,dx,h in [(17.3,-12.7,6.4),(21.6,-12.18,5.37),(29,13.2,6.9),(20.7,15.71,4.87),
                    (38.7,17.05,7.92),(52,-11.97,5.68),(57.8,-12.3,7.84),
                    (67.7,-14.1,4.72),(81.2,-13.8,6.36),(86.4,-12.7,7.44),(91.5,-14.6,4.89),
                    (98.8,11.7,6.9),(108.5,13.6,7.84),(115.3,12.2,5.11),
                    (137.9,13.1,6.35),(142.2,12.3,7.6),(154.6,14.5,5.89),
                    (172,12.5,6.46),(182,14.3,7.55),(189.5,-12.8,6.8),
                    (195.4,-13,4.91),(210.4,-12.7,5.78),(215.9,-15.63,7.83),
                    (241.1,-14.5,6.35),(247.8,-13.6,7.4),(267,11.7,5.8),
                    (277,11.69,7.2),(298.1,-13.1,6.46),(303,-12.8,5.25)]:
        palm(mid(y)+dx,y,h,True)
    for xoff,y0,count,width,depth in [(24,106.1,7,8.2,4.9),(21,186,7,6,5.1),
                                      (45,106,9,12,4.5),(-16,81,4,2,12),
                                      (-18,224,5,3.8,7.5),(-24,248,6,7,10)]:
        for i in range(count):
            for j in range(64):
                y=y0+R(-depth,depth)
                x=mid(y)+xoff+R(-width,width)
                if any(hypot(x-px,y-py)<3.7 for px,py in palms): continue
                if any(abs(x-px)<w*.55+1.23 and abs(y-py)<d*.55+1.23 for px,py,w,d in buildings): continue
                palm(x,y,R(4.2,8.2),False)
                break

def scrub():
    for x,y in palms:
        for i in range(4):
            a=R(-pi,pi)
            d=R(.35,1.66)
            px=x+d*cos(a)
            py=y+d*sin(a)
            if abs(px-mid(py))>=10.6:
                plant(px,py,R(.22,.67),i>1)
    for sign in (-1,1):
        for j in range(114):
            y=R(-12,330)
            x=R(10.84,19.18)
            for i in range(rng.randint(2,6)):
                t=y+R(-1.64,1.64)
                dx=x+R(-.87,.87)
                if dx<10.65: continue
                reed=i>0 or rng.random()>.55
                plant(mid(t)+sign*dx,t,R(.092,.37) if reed else R(.22,.77),reed)

def generate():
    rng.seed(1103)
    verts.clear()
    inds.clear()
    palms.clear()
    buildings.clear()
    for group in (village,gardens,scrub):
        start=len(inds)
        group()
        print(group.__name__,(len(inds)-start)//3,'triangles')
    V=np.asarray(verts,dtype='<f4')
    I=np.asarray(inds,dtype='<u4')
    assert len(V)>0 and V.shape[1]==12 and np.isfinite(V).all()
    assert np.max(np.abs(np.linalg.norm(V[:,3:6],axis=1)-1))<1e-4
    assert np.max(I)<len(V) and len(I)%3==0
    print(len(palms),'palms,',len(buildings),'buildings,',len(V),'vertices,',len(I)//3,'triangles')
    with Path(__file__).with_suffix('.bin').open('wb') as f:
        f.write(struct.pack('<II',len(V),len(I)))
        f.write(V.tobytes())
        f.write(I.tobytes())
if __name__=='__main__':
    generate()
