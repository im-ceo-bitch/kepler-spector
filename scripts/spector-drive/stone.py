"""Generate a seamless wind-eroded sandstone material. RG gradient, B cavity / albedo, A grain."""
import numpy as np
from scipy.ndimage import gaussian_filter,map_coordinates
r=np.random.default_rng(4913); size=1024
Y,X=np.indices((size,size),dtype=float)
def f(h,w=None):
 a=r.standard_normal(X.shape,dtype='f')
 if h:a=gaussian_filter(a,(h,w if w else h),mode='wrap')
 return (a-a.mean())/a.std()
def sample(a,y,x):return map_coordinates(a,[y,x],order=1,mode='grid-wrap')
def edge(v,a):return np.exp(-(v/a)**2)
def sat(v):return np.clip(v,0,1)
# fractures and pockets in the sandstone
u=X+f(45)*14+f(12)*2.8+f(3)*.9
v=Y+f(48)*7+f(14)*1.3+f(3)*.7
slots=sample(f(96,23),v,u)
cracks=edge(slots,.051)*sat(f(50)+.22)
cracks+=edge(sample(f(19,9),v,u),.115)*sat(f(21)-.53)*.66
beds=sample(.57*f(20,95)+.25*f(7,49)+.2*f(2,25),v,u)
cuts=sample(f(9,123),v,u)
seams=edge(cuts,.106)*sat(f(56)+.62)
holes=sat(f(3,5)*.82-.76)*sat(f(8,16)*.68+.2)
angular=np.abs(f(18,22))*.48+np.abs(f(5,6))*.28
detail=f(1)*.14+f(2,4)*.16+f(6)*.21+f(10,8)*.28
height=2.6*beds+angular+detail+.65*f(39)-1.76*holes-1.54*seams-2.2*cracks
dx,dy=(np.roll(height,1,k)-np.roll(height,-1,k) for k in (1,0))
a=.537+.108*beds+.067*detail+.04*f(24,12)-.25*seams-.38*cracks-.305*holes+f(0)*.044
g=f(0)*.135+.44+.09*f(1)+.108*f(12)+.09*f(40)
(sat(np.stack([.5+.256*dx,.5+.256*dy,a,g],2))*255).astype('u1').tofile('stone.rgba')
