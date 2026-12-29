"""Stage 4 asset tests. Run from the installed iOS checkout. Requires NumPy."""
import numpy as np
from asset_layout import unpack
from pathlib import Path
import struct
from corridor import center

root=Path(__file__).resolve().parents[2]/'Spector/Resources/SpectorDrive'

def mesh(name):
    name += '.bin'
    src=unpack(name,(root/name).read_bytes())
    nv,ni=struct.unpack_from('<II',src)
    v=np.frombuffer(src,'<f4',nv*12,8).reshape(nv,12)
    i=np.frombuffer(src,'<u4',ni,8+nv*48).reshape(-1,3)
    assert i.max()<nv and np.isfinite(v).all()
    assert (np.ptp(v[i,9],axis=1)==0).all()
    section=(root/(name[:-4]+'.runs')).read_bytes()
    cursor=0
    for low,high,count in struct.iter_unpack('<ffI',section[4:]):
        station=v[i[cursor:cursor+count//3],1]
        assert station.min()>=low-.001 and station.max()<=high+.001
        cursor+=count//3
    assert cursor==len(i)
    return v,i

def clearance(name):
    v,idx=mesh(name)
    # On a triangle with longitudinal span d, linear interpolation differs
    # from the road centre by at most max|road''|*d^2/8. Test both sides,
    # excluding low paint, studs and driveable surfaces.
    pts=v[idx,:3].astype(float)
    active=(pts[:,:,1].min(axis=1)<=3600)&(pts[:,:,1].max(axis=1)>=0)&(pts[:,:,2].max(axis=1)>.06)
    active &= ~np.isin(v[idx[:,0],9],[23,24])
    pts=pts[active]
    x,y,z=np.moveaxis(pts,2,0)
    d=x-center(y)
    limit=np.maximum(d.min(axis=1),-d.max(axis=1))-(.0028)*np.ptp(y,axis=1)**2/8
    # Elevated palm fronds may hang over the shoulder. Require full
    # clearance up to 4.5 m, above the tallest chasing camera (4.1 m).
    elevated=z.min(axis=1)>4.5
    if np.any(limit<8.50):
        print(name, 'lowest overhang at shoulder',round(z[limit<8.5].min(),3),'m')
    assert np.all((limit>8.50)|elevated)
    limit=limit[~elevated]
    print(name, len(idx),'triangles, lower bound for obstacle lateral offset',round(limit.min(),3),'m')
    assert limit.min()>8.50
    if name=='road':
        asphalt=v[(v[:,9]==23)&(v[:,2]==0)]
        for side in [-1,1]:
            rail=asphalt[asphalt[:,10]*side>0]
            assert rail[:,1].min()<=-20 and rail[:,1].max()>=3850
            assert np.max(np.diff(np.sort(rail[:,1])))<1.21
            assert np.max(np.abs(rail[:,0]-center(rail[:,1])-side*8.33))<.0015
        print('PASS: both edges of the sealed driving surface throughout the route')
    if name=='canyon':
        # Probe from the road below the arch towards the hillside at Y=182.
        arch=v[(v[:,0]>60)&(v[:,0]<126)&(v[:,1]>132)&(v[:,1]<214)]
        assert len(arch)>1000 and arch[:,2].max()>39.
        print('PASS: tall sandstone landmark by the village')

for name in ('road','canyon','oasis'):
    clearance(name)

atlas=np.fromfile(root/'reflection.rgba','u1').reshape(16,256,512,4)
for i,a in enumerate(atlas):
    assert np.array_equal(a[:,:8],a[:,496:504]) and np.array_equal(a[:,504:],a[:,8:16])
    assert not a[0,:,3].any() and (a[-1,:,3]>220).all()
    assert a[:,:,3].min()==0 and a[:,:,3].max()>224
    assert np.mean(a[:,:,0])>30
    if i>0:
        assert np.mean(abs(a.astype(float)-atlas[i-1]))>3
print('PASS: 16 distinct route panoramas, wrapped gutters, zenith and road inverse depth')
