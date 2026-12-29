"""Offline SPECTOR Drive route bake. Coordinates are longitudinal metres, X right.
Distinct landforms, farms and road sections are placed once, in world space.
Usage: python corridor.py <output folder> [road|oasis|canyon]"""
import numpy as np, struct, random, sys, math
from pathlib import Path
def center(y):
    if np.isscalar(y):
        return 17*(1-math.cos(y/105))+16*math.sin(y/194)-5*math.sin(y/78)
    return 17*(1-np.cos(y/105))+16*np.sin(y/194)-5*np.sin(y/78)
def slope(y):
    return 17/105*math.sin(y/105)+16/194*math.cos(y/194)-5/78*math.cos(y/78)
def save(path,verts,indices):
    v=np.asarray(verts,dtype='<f4').reshape(-1,12)
    f=np.asarray(indices,dtype='<u4').reshape(-1,3)
    assert f.max()<len(v) and np.isfinite(v).all()
    # Keep independent index runs. Reordering triangles never cuts through a face.
    y=v[f,1]
    station=np.floor(np.mean(y,axis=1)/64).astype(int)
    order=np.argsort(station,kind='stable')
    f=f[order]
    y=y[order]
    ends=np.r_[0,np.flatnonzero(np.diff(station[order]))+1,len(f)]
    runs=[(y[a:b].min(),y[a:b].max(),int((b-a)*3)) for a,b in zip(ends,ends[1:])]
    with path.with_suffix('.runs').open('wb') as out:
        out.write(struct.pack('<I',len(runs)))
        for run in runs:out.write(struct.pack('<ffI',*run))
    with path.open('wb') as out:
        out.write(struct.pack('<II',len(v),f.size));v.tofile(out);f.tofile(out)
    print(path.name,len(v),'vertices',len(f),'triangles',len(runs),'segments',path.stat().st_size,flush=True)
    assert path.stat().st_size<32*1024*1024
# Sheltered orchards, open valley, old village, then a long palm-lined arrival.
farms=[(58,-1,6),(188,1,7),(405,-1,9),(502,1,6),(935,1,7),(1050,-1,16),
       (1150,1,7),(1390,-1,5),(1710,1,10),(1980,-1,7),(2140,1,10),
       (2510,-1,8),(2730,1,6),(3060,-1,14),(3150,1,10),(3350,-1,7),
       (3490,1,10),(3575,-1,11),(3610,1,9)]
towns=[(176,1,6),(1010,-1,8),(1122,1,6),(1700,1,4),(2130,1,7),
          (2525,-1,4),(3110,1,9),(3505,1,7),(3579,-1,6)]
def villages(dest):
    import oasis as o
    r=random.Random(3205)
    for y0,s,n in towns:
        for k in range(n):
            y=y0+11.8*(k-(n-1)*.5)
            x=center(y)+s*r.uniform(22.8,29)
            fort=k==n//2
            o.house(x,y,r.uniform(6.4,9),r.uniform(7,9),4 if fort else r.choice([1,2,2,3]),
                    -math.atan(slope(y))+r.uniform(-.18,.18),tower=fort,hero=(k%3==1))
            if k%3:
                o.house(x+s*11.4,y+2.2,8.4,8.8,r.choice([1,2,3]),-.21)
        # Broken rammed-earth garden walls with capped gates.
        for k in range(-n,n):
            if (k+n)%5==2:continue
            y=y0+k*5.1
            x=center(y)+s*16.4
            a=-math.atan(slope(y));dx=2.6*math.sin(a);dy=2.6*math.cos(a)
            p=(x+dx,y-dy,-.9);q=(x-dx,y+dy,-.9);h=r.uniform(1.9,2.2)
            o.face(p,q,o.at(q,o.up,h),o.at(p,o.up,h),(-s*math.cos(a),-s*math.sin(a),0),(.716,.487,.312),.57)
            if (k+n)%5 in (1,3):o.pole(o.at(p if (k+n)%5==3 else q,o.up,0),.345,2.6,(.634,.392,.225),5)
    for y0,s,n in farms:
        for k in range(n):
            y=y0+(k-n*.5)*r.uniform(3.83,6.1)+r.uniform(-1,1)
            d=r.uniform(12.46,15.02) if k%4 else r.uniform(17.5,21)
            x=center(y)+d*s
            if any(math.hypot(a-x,b-y)<3.15 for a,b in o.palms):continue
            if any(abs(x-a)<w*.57+1.45 and abs(y-b)<h*.57+1.45 for a,b,w,h in o.buildings):continue
            o.palm(x,y,r.uniform(4.4,8.46),k%7==1)
    for i in range(1260):
        y=r.uniform(-20,3670);s=r.choice([-1,1])
        x=center(y)+s*r.uniform(10.9,19)
        o.plant(x,y,r.uniform(.18,.68),r.random()<.72)
    print('palms',len(o.palms),'buildings',len(o.buildings))
    save(dest/'oasis.bin',o.verts,o.inds)
def rock(dest):
    import canyon as c
    r=random.Random(870)
    # The Elephant Rock-inspired arch occurs once. Leave its viewing axis open.
    c.wind_arch(center(182)+57,182,.94,-.465)
    # Tall weathered gateways, mesas, fluted towers, hanging ledges.
    heroes=[(0,-1,18,24,22),(22,1,14,13,11),(68,-1,11,10,31),(78,1,13,16,23),
        (136,-1,12,17,39),(148,-1,6,9,27),(251,1,19,16,35),(258,-1,10,28,22),
        (296,1,8,19,24),(331,-1,12,14,41),(347,1,10,19,32),(461,1,24,16,15),
        (677,-1,19,29,37),(698,1,22,29,27),(767,1,8,7,42),(779,1,5,7,32),
        (935,-1,7,12,27),(1209,1,12,9,26),(1280,-1,27,28,39),
        (1330,-1,7,12,35),(1370,1,18,21,39),(1438,1,12,17,23),
        (1572,1,12,16,35),(1600,-1,14,17,28),(1640,1,8,11,32),
        (1832,-1,26,21,34),(1900,1,14,12,24),(1991,1,10,14,40),
        (2032,-1,18,13,29),(2200,-1,7,7,31),(2214,-1,8,9,28),(2237,1,20,19,22),
        (2350,1,31,35,46),(2395,1,9,11,35),(2416,1,5,8,29),(2640,1,11,19,34),
        (2700,-1,8,15,38),(2836,-1,19,21,42),(2860,1,7,13,35),
        (2904,1,7,16,28),(2960,-1,25,26,33),(3023,1,16,14,40),
        (3190,-1,17,27,20),(3290,1,17,22,25),(3403,-1,19,30,31),
        (3438,1,14,15,27),(3650,1,22,22,46),(3659,-1,17,25,31)]
    for i,(y,s,rx,ry,h) in enumerate(heroes):
        c.crag(center(y)+s*(14+rx),y,rx,ry,h,40,31,i%3!=0)
        for k in range(2):
            a=y+r.uniform(-22,22)
            c.crag(center(a)+s*r.uniform(16,21),a,r.uniform(3,7),r.uniform(5,12),r.uniform(3,11),16,13,True)
    for s in (-1,1):
        for y in range(-145,3900,34):
            t=y+r.uniform(-13,13)
            village=any(abs(t-a)<b*6+27 and side==s for a,side,b in towns)
            arch=(s==1 and 65<t<225)
            if arch:continue
            hollow=any(a<t<b for a,b in [(386,631),(861,1140),(1452,1530),(1670,1812),(2550,2680),(3020,3170),(3490,3640)])
            bare=hollow or village
            if r.random()<.19:continue
            x=center(t)+s*(r.uniform(73,101) if bare else r.uniform(35,63))
            c.crag(x,t,r.uniform(12,25),r.uniform(17,34),r.uniform(11,33) if bare else r.uniform(16,39),21,16,r.random()<.5)
        for y in range(-325,4030,59):
            t=y+r.uniform(-25,25)
            c.crag(center(t)+s*r.uniform(129,192),t,r.uniform(26,61),r.uniform(53,97),r.uniform(29,78),15,11)
        for y in range(-100,3700,11):
            t=y+r.uniform(-5,5)
            if r.random()<.43:continue
            c.crag(center(t)+s*r.uniform(12,18),t,r.uniform(.8,3.1),r.uniform(1,5),r.uniform(.8,3.8),10,6)
    v=np.vstack(c.vertices);f=np.vstack(c.triangles)
    # Upper hemisphere occlusion. Project the full valley along ten directions.
    pos=v[:,:3];normal=v[:,3:6];ambient=np.zeros(len(v));weight=np.zeros(len(v))
    for i in range(10):
        h=(i+.5)/10;az=i*2.39996323
        w=np.array([math.sqrt(1-h*h)*math.cos(az),math.sqrt(1-h*h)*math.sin(az),h])
        u=np.array([-math.sin(az),math.cos(az),0]);b=np.cross(w,u)
        st=np.rint(pos@np.stack([u,b],axis=1)*.76).astype(int)
        st-=st.min(axis=0);depth=pos@w
        buf=np.full(st.max(axis=0)+1,-999.,dtype='f')
        np.maximum.at(buf,tuple(st.T),depth)
        diff=c.maximum_filter(buf,size=5)[tuple(st.T)]-depth
        exposure=np.clip(normal@w,0,1)
        ambient+=exposure*(1-np.exp(-np.maximum(diff-3.,0)/3.))
        weight+=exposure
    v[:,6:9]*=np.clip(1-.46*ambient[:,None]/(weight[:,None]+.1),.57,1.)
    print('unique formations',len(c.vertices))
    save(dest/'canyon.bin',v,f)
def tarmac(dest):
    import road
    road.surface();road.verges()
    for y in (49,828,1920,2907,3452):road.sign(y)
    road.stones()
    save(dest/'road.bin',road.V,road.I)
if __name__=='__main__':
    dst=Path(sys.argv[1]);dst.mkdir(exist_ok=True)
    for name,func in [('road',tarmac),('canyon',rock),('oasis',villages)]:
        if len(sys.argv)<3 or sys.argv[2]==name:func(dst)
