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
    from corridor import center
    return center(y)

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
    clay=np.array([.587,.309,.195])
    chalk=np.array([.87,.625,.411])
    col=clay+(chalk-clay)*np.clip(bands[...,None]+.16*wash[...,None],0,1)
    col*=np.broadcast_to(occlusion*value*(1-.41*stains)*(1+.049*noise(x*1.4,y*1.4,z*2.9)),x.shape)[...,None]
    col=col.reshape(-1,3)
    col*=1+.075*n[:,2,None]
    vertices.append(np.column_stack((p,n,col,np.full(len(p),20),np.zeros((len(p),2)))))
    triangles.append(f+offset)
    offset+=len(p)

def crag(cx,cy,rx,ry,top,N=36,M=30,brow=False,pedestal=0):
    # Blocky joints and a few isolated spires. Coherent per-column warp keeps
    # fracture lines continuous even where the caprock retreats in steps.
    base=-1.9+pedestal
    height=top-base
    r=sqrt(rx*ry)
    t=np.linspace(0,1,M+1)[:,None]
    t=1-(1-t)**1.14
    a=np.linspace(0,2*pi,N,endpoint=False)[None,:]
    a=a+rand(-.055,.055,(M+1,N))*2*pi/N
    t=t+rand(-.12,.12,a.shape)*(1-t)*t*3/M
    h=base+t*height
    vx,vy=cos(a),sin(a)
    phi=rand(-pi,pi)
    power=rand(2.25,5.8)
    block=(abs(cos(a-phi))**power+abs(sin(a-phi))**power)**(-1/power)
    # The ridgelines lean less than the axes of their joints.
    leanX,leanY=rand(-.24,.24,2)
    x0=cx+rx*vx
    y0=cy+ry*vy
    seed=rand(0,60)
    drift=rand(-.19,.19)*t+.026*sin(.64*h+seed)
    cuts=np.zeros_like(t)
    # Place primary joints *on* columns so they survive distant sampling.
    for j in rng.choice(N,size=min(N//3,rng.integers(5,11)),replace=False):
        g=2*pi*j/N
        sep=2*sin(.5*(a-g+drift+rand(-.13,.13)*(t-.42)))
        depth=rand(.18,.46)
        reach=rand(.3,.8)
        opening=rand(.075,.16)
        cuts=np.maximum(cuts,depth*np.exp(-abs(sep/opening)**1.32)*(.64+.42*abs(t-reach)))
    facets=.114*noise(x0*1.53/r,y0*1.53/r,t*.85+seed)
    chips=.052*noise(x0*4.7/r,y0*4.7/r,t*2.98+seed)
    scarp=noise(x0*2.7/r,y0*2.7/r,seed)
    # Separate weak and hard members of the sandstone. Some towers terminate
    # on a flat resistant layer, others lose a whole corner below the rim.
    taper=rand(.05,.28)
    steep=rand(5.8,18.)
    if brow:
        steep=rand(11,21)
        taper=rand(.035,.18)
    scalps=np.tanh(scarp*2.6)
    cap=np.clip((1-t**steep),0,1)**rand(.18,.37)+.007
    apron=rand(.21,.44)*exp(-(t/.16)**2)
    retreat=.22*(.5-.5*scalps)*(.5+.5*np.tanh((t-rand(.53,.84))/.048))
    collar=rand(.08,.19)*exp(-((t-rand(.21,.38))/.135)**2) if brow else 0
    size=cap*(1-taper*t+apron-retreat-collar)
    strat=h+.34*sin(x0*.15+y0*.067)+.12*noise(x0*.27,y0*.27,t*.85)
    beds=.022*noise(strat*.37,41,8)+.016*noise(strat*1.25,3,13)
    ledge=np.zeros_like(h)
    cavities=np.zeros_like(h)
    # Correlate wind-scours with iron-rich ledges rather than distributing
    # them uniformly across the faces.
    for alt in [1.78,4.17,8.98,11.23,16.7,19.44,22.06,28.58,34.1,39.,43.]:
        if alt>top+1: break
        plane=strat-alt
        thickness=rand(.38,.89)
        strength=rand(.039,.083)*np.clip(8/r,.47,1)
        shelf=exp(-(plane/thickness)**2)
        ledge+=strength*(np.tanh(plane/.24)*exp(-(.52*plane/thickness)**2)-.64*shelf)
        cavities+=np.maximum(0,noise(x0*.64,y0*.64,alt)-.21)*shelf
    pits=.017*noise(x0*.63,y0*.63,h*1.47)-.119*np.minimum(1.3,cavities)
    # Closely spaced joints make the tall faces read as cleaved rock.
    grain=noise(x0*6.4/r,y0*6.4/r,t+seed)
    flute=np.maximum(0,.84-abs(grain)*3.5)*.064
    profile=block*(1+facets+chips+np.maximum(-.31,ledge+beds+pits)-cuts-flute)
    # Tops close towards a very small ring. Limit vertical step at the rim
    # to keep the cap continuous around wider fissures.
    z=h+(.19*noise(x0*.29,y0*.29,h*.083)+height*(.037*scalps-.119*cuts
              +.057*noise(x0*.91/r,y0*.91/r,seed)))*t*np.minimum(1,cap*1.65)
    radius=size*np.clip(profile,.31,1.48)
    x=cx+rx*(vx*radius+t*leanX)
    y=cy+ry*(vy*radius+t*leanY)
    if -300<cy<4100:
        side=np.sign(cx-road(cy))
        distance=side*(x-road(y))
        # Smoothly round the foot if erosion comes close to the gravel shoulder.
        x+=side*np.logaddexp(0,(13.-distance)*.85)/.85
    ao=np.clip(1-1.37*flute-.96*cuts-.76*np.maximum(0,-beds-ledge)-.22*np.minimum(1,cavities),.37,1)
    build(x,y,z,r,ao,rand(.94,1.05))

def wind_arch(cx,cy,scale,az):
    from scipy.interpolate import PchipInterpolator
    # Paired outer and inner edges: broad haunch, crown, then slender trunk.
    stations=np.array([
      [0, -39,-6, -5,-6,16],
      [1, -41,3, -7,3,17],
      [2, -39,15, -9,12,15],
      [3, -38,28, -8,19,14.6],
      [4, -34,41, -5,26,14.3],
      [5, -27,46, -3,28,13.6],
      [6, -15,47, 1,29,12.9],
      [7, -6,49, 5,30,12],
      [8, 3,52, 9,30.3,11.7],
      [9, 13,51, 13,29.8,10.1],
      [10, 21,47, 17,28,9.2],
      [11, 26,40, 20,25,8.4],
      [12, 30,29, 22,21,6.8],
      [13, 32,21, 23,15,6.2],
      [14, 34,14, 24,9,6.7],
      [15, 36,4, 25,4,6.9],
      [16, 39,-5, 23,-5,7.6]],float)
    path=np.linspace(0,16,76)
    A,B,C,D,R=PchipInterpolator(stations[:,0],stations[:,1:],axis=0)(path).T[:,:,None]
    a=np.linspace(0,2*pi,46,endpoint=False)[None,:]
    u=cos(a)
    v=sin(a)
    amp=(abs(u)**3.2+abs(v)**3.2)**(-1./3.2)
    px=.5*(A+C)+.5*(A-C)*u*amp
    pz=.5*(B+D)+.5*(B-D)*u*amp
    py=R*v*amp+2.05*sin(.089*px-.03*pz)
    weather=noise(px*.16,py*.16,pz*.102)
    grain=noise(px*.38,py*.37,pz*.36)
    joint=exp(-abs(noise(px*.131,py*.125,pz*.016)*4.6)**1.1)
    h=pz-.037*px+.28*weather
    strata=.055*np.tanh(2.1*noise(h*.25,3,5))+.029*sin(h*1.36)
    shape=1.+.064*weather+.035*grain-.156*joint+strata
    px=.5*(A+C)+.5*(A-C)*u*amp*shape
    pz=.5*(B+D)+.5*(B-D)*u*amp*shape
    py*=shape
    x=cx+scale*(-cos(az)*px-sin(az)*py)
    y=cy+scale*(-sin(az)*px+cos(az)*py)
    # Keep the broad haunch clear of the shoulder.
    z=pz*scale
    ao=np.clip(.96-.44*joint+.074*grain+.32*strata,.49,1.)
    build(x,y,z,scale,ao,1.035)
