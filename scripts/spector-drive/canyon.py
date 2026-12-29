"""Build the sandstone corridor. Dimensions in metres, positive Y along the road."""
from pathlib import Path
import struct
import numpy as np
from scipy.ndimage import map_coordinates, maximum_filter
from numpy import sin,cos,exp,pi,abs,sqrt
rng = np.random.default_rng(7194)
rand = rng.uniform
grid = rng.normal(size=(64,64,64))

def noise(x,y,z):
    return map_coordinates(grid,np.broadcast_arrays(x,y,z),order=1,mode='grid-wrap')

def road(y):
    return 22*(1-cos(y/73))

vertices, triangles = [],[]
offset=0
def normalize(x):
    return x / np.maximum(np.linalg.norm(x,axis=-1,keepdims=True),1e-9)

def build(x,y,z,R,occlusion=1.,value=1.,wrap=True):
    global offset
    p=np.stack((x,y,z),axis=-1).reshape(-1,3)
    grididx=np.arange(len(p)).reshape(x.shape)
    if wrap:
        grididx=np.column_stack((grididx,grididx[:,0]))
    a,b,c,d=(i.ravel() for i in (grididx[:-1,:-1],grididx[:-1,1:],grididx[1:,1:],grididx[1:,:-1]))
    f=np.vstack([np.stack((a,b,c),1),np.stack((a,c,d),1)])
    n=np.zeros_like(p)
    normal=normalize(np.cross(p[f[:,1]]-p[f[:,0]],p[f[:,2]]-p[f[:,0]]))
    for i in range(3):
        np.add.at(n,f[:,i],normal)
    n=normalize(n)
    h=z+.29*sin(x*.15+y*.067)+.081*noise(x*.33,y*.33,z*.13)
    # Iron oxides and weather stains in older exposed bedding. 
    bands=.5+.22*noise(h*.31,11.,3.)+.14*noise(h*1.03,0,5)+.1*sin(4*h)
    wash=noise(x*.13,y*.13,z*.082)
    stains=np.clip(.68*noise(x*.57,y*.57,z*.13)+.42*wash-.31,0,1)
    clay=np.array([.665,.361,.221])
    chalk=np.array([.825,.574,.368])
    col=clay+(chalk-clay)*np.clip(bands[...,None]+.16*wash[...,None],0,1)
    col*=np.broadcast_to(occlusion*value*(1-.35*stains)*(1+.049*noise(x*1.4,y*1.4,z*2.9)),x.shape)[...,None]
    col=col.reshape(-1,3)
    col*=1+.075*n[:,2,None]
    vertices.append(np.column_stack((p,n,col,np.full(len(p),20),np.zeros((len(p),2)))))
    triangles.append(f+offset)
    offset+=len(p)

def crag(cx,cy,rx,ry,top,N=36,M=30,brow=False,pedestal=0):
    # Taper and wind undercut vary independently between individual towers.
    base=-1.9+pedestal
    height=top-base
    t=np.linspace(0,1,M+1)[:,None]
    t=1-(1-t)**1.22
    a=np.linspace(0,2*pi,N,endpoint=False)[None,:]
    a=a+rand(-.10,.10,(M+1,N))*2*pi/N
    t=t + rand(-.15,.15,t.shape[:1]+(N,))*(1-t)*t*3/M
    t[-1]=1
    h=base+t*height
    A=rand(.025,.13)
    depth=rand(.12,.38)
    steep=rand(2.8,8.9)
    if brow: depth=rand(.03,.23);steep=rand(5.7,10.3)
    # Rounded, squat shoulders at the summit and a talus apron near the floor.
    size=((1-t**steep).clip(0,1)**rand(.28,.52))*(1-depth*t)+.008
    size+=rand(.16,.44)*exp(-(t/.16)**2)
    if brow:size-=.08*exp(-((t-.30)/.165)**2)
    leanX,leanY=rand(-.36,.36,2)
    x0=cx+rx*(cos(a)+t*leanX)
    y0=cy+ry*(sin(a)+t*leanY)
    r=(rx*ry)**.5
    # Jointed vertical faces. Oblique joints split the stone into separate flutes.
    fractures=np.zeros_like(t)
    for _ in range(rng.integers(3,8)):
        g=rand(-pi,pi)
        separation=2*sin(.5*(a-g+rand(-.35,.35)*t))+.04*sin(h*.43+g)
        fractures+=rand(.16,.36)*exp(-(separation/rand(.052,.165))**2)
    facets=.155*noise(x0*1.66/r,y0*1.66/r,h*.78/height)
    flaws=.092*noise(x0*4.3/r,y0*4.3/r,h*2.23/height)
    strat=h+.26*sin(x0*.15+y0*.067)
    beds=.035*noise(strat*.36,41,8)+.022*noise(strat*.8,3,13)
    ledge=np.zeros_like(h)
    for altitude in np.arange(2.4,top+2,4.3):
        plane=strat-altitude
        ledge+=.041*np.tanh(plane/.24)*exp(-(plane/1.07)**2)-.04*exp(-(plane/.42)**2)
    pits=.031*noise(x0*.63,y0*.63,h*1.47)
    profile=(1+facets+flaws+np.maximum(-.18,ledge+beds+pits)-np.minimum(.45,fractures))
    # Two broad curving scalps on the cap retain its imperfect, organic outline.
    z=h+(.27*noise(x0*.29,y0*.29,h*.083)+.054*height*noise(x0/r,y0/r,2.))*size*t+.084*height*t*(leanX*cos(a)+leanY*sin(a))*size
    radius=size*np.clip(profile,.42,1.42)
    x=cx+rx*(cos(a)*radius+t*leanX)
    y=cy+ry*(sin(a)*radius+t*leanY)
    if -60<cy<483:
        side=np.sign(cx-road(cy))
        distance=side*(x-road(y))
        # Smoothly round the foot if erosion comes close to the gravel shoulder.
        x+=side*np.logaddexp(0,(13.-distance)*.85)/.85
    ao=np.clip(1-.55*fractures-.49*np.maximum(0,-beds-ledge)-.69*np.maximum(-pits,0),.55,1)
    build(x,y,z,r,ao,rand(.94,1.05))

# Individual formations are placed by hand for front, reverse and orbit views.
# Long crags are deliberately broken with clefts and satellite spires.
profiles=[
(-37,-12,19,23,18),(-27,16,7,9,10),(-47,15,22,17,28),
(39,-22,16,18,16),(43,15,16,12,9),
(-41,65,25,31,24),(-26,53,10,12,15),(-24,74,13,11,21),(-17,84,8,10,13),
(49,61,24,22,13),(54,75,24,21,24),(40,74,10,11,18),(38,90,8,11,11),
(-21,122,21,22,27),(-10,120,11,13,22),(-1,136,5.1,5.1,31),(4,140,6,9,22),
(-8,151,16,21,17),(10,151,8,12,11),(9,163,6,7,16),(-22,171,26,18,23),
(5,211,16,19,13),(-20,217,24,32,28),(-28,232,22,29,41),
(105,218,31,29,29),(76,206,11,11,22),(68,209,7,8,15),(69,216,5,6,29),
(81,231,18,15,23),(77,246,17,16,16),(57,249,6,7,9),
(-18,288,18,26,22),(-8,284,13,13,32),(6,285,9,12,29),(16,282,4.8,8,13),
(6,303,10,15,12),(-16,313,21,16,16),
(67,319,24,30,18),(52,327,9,15,25),(45,333,6,7,11),(71,340,20,25,32),
(-26,367,28,30,23),(-14,363,11,18,13),(48,372,14,20,12)
]
for i,profile in enumerate(profiles):
    hero=i in [6,7,8,10,11,12,13,14,15,16,18,19,25,26,27,28,32,33,34,38,39]
    N,M=(48,42) if hero else (34,28)
    crag(*profile,N,M,i in [1,7,8,11,15,18,25,26,27,30,34,38])
# Isolated satellite rocks.
for x,y,r,ht in [(-17,23,4,3),(22,29,5,3.7),(-18,44,5,6),(-13,52,5,8),(-12,65,3,5),
    (25,54,5.5,5),(27,76,5,8.5),(33,85,5,5),(-4,104,8,9),(2,122,6,7),(9,135,4,10),
    (12,142,3,6),(17,154,4,6),(18,182,5,5),(20,204,7,9),(65,201,4,5),(62,221,4,5),
    (60,236,5,5),(17,266,6,5),(57,268,6,7),(58,281,7,9),(52,295,6,5),(9,293,5,10)]:
    crag(x,y,r,r*1.22,ht,23,17,True)
# Layered distant ridges rising behind the valley.
for side in [-1,1]:
    for i in range(12):
        y=i*49-68
        x=side*rand(108,157)
        crag(x,y,rand(21,44),rand(35,57),rand(28,63),21,16)
for i in range(14):
    x=i*26-171
    x+=np.sign(x)*20
    crag(x,rand(451,536),rand(18,35),rand(21,38),rand(13,31),21,17)
# Continuous base of the farthest ranges, with much smaller apparent detail.
for d,H in [(243,33),(356,57)]:
    a=np.linspace(0,2*pi,380,endpoint=False)[None,:]
    t=np.linspace(0,1,8)[:,None]
    x0=cos(a)*d; y0=sin(a)*d*1.85+145
    radius=d*(1-.115*(1-t)**2)+11*noise(x0*.02,y0*.02,t*1.9)
    h=H*(1+.31*noise(x0*.016,y0*.016,2)+.135*noise(x0*.075,y0*.075,3))
    z=t*h-3
    x=cos(a)*radius
    y=sin(a)*1.85*radius+145
    build(x[:,::-1],y[:,::-1],z[:,::-1],1,1,.86)
# Fragmented benches by the larger formations.
for x,y,r,h in [
    (-17,68,4,12),(-13,73,3.6,7.3),(-13,84,4.1,7),(-9,97,4.2,5.5),
    (-7.5,113,6.3,13),(-6,109,3.6,8),(-3,124,4.4,15.2),(6,129,3.05,9),
    (3,137,3.1,26),(5,145,4.2,17),(11,148,3.6,7.1),
    (37,57,7.1,9),(33,63,5.2,11.6),(40,65,5.6,20),(33,76,5.4,10.5),
    (70,201,5.5,12),(71,205,3.6,20),(81,207,5.2,25),(82,213,6.9,24),
    (75,226,4.1,19),(66,227,3.6,11),(72,244,5.1,14),
    (-1,276,5.7,17),(10,277,4.6,16),(9,286,3.6,25),(8,296,4.2,17),
    (56,315,6.1,20),(53,318,4.3,16),(43,333,4.2,7)
]:
    crag(x,y,r,r*rand(.91,1.28),h,24,19)
v=np.vstack(vertices);f=np.vstack(triangles)
print(len(v),'vertices',len(f),'triangles')
# Bake broad ambient occlusion. Project surfaces onto a sequence of upper-hemisphere
# depth fields, with a filter for subpixel gaps between samples.
p=v[:,:3]; n=v[:,3:6]
P=np.vstack([p,p[f].mean(axis=1)])
blocked=np.zeros(len(v)); weight=np.zeros_like(blocked)
for i in range(23):
    h=(i+.5)/23
    a=i*2.39996323
    w=np.array([sqrt(1-h*h)*cos(a),sqrt(1-h*h)*sin(a),h])
    u=np.array([-sin(a),cos(a),0]);b=np.cross(w,u)
    st=np.rint(P@np.stack([u,b],axis=1)*.85).astype(int)
    st-=st.min(axis=0)
    depth=(P@w)
    buf=np.full(st.max(axis=0)+1,-999.,dtype='f')
    np.maximum.at(buf,tuple(st.T),depth)
    diff=maximum_filter(buf,size=3)[tuple(st[:len(p)].T)]-depth[:len(p)]
    exposure=np.clip(n@w,0,1)
    blocked+=exposure*(1-exp(-np.maximum(diff-2.6,0)/3.))
    weight+=exposure
v[:,6:9]*=np.clip(1-.45*blocked[:,None]/(weight[:,None]+.1),.6,1)
v[:,6:9]=v[:,6:9].clip(.01,1)
assert np.isfinite(v).all() and f.min()>=0 and f.max()<len(v)
assert np.linalg.norm(v[:,3:6],axis=1).min()>.99
with Path(__file__).with_suffix('.bin').open('wb') as out:
    out.write(struct.pack('<II',len(v),f.size))
    out.write(v.astype('<f4').tobytes())
    out.write(f.astype('<u4').tobytes())
