"""Compile three prepared vehicles for Spector Drive. Requires NumPy on the
authoring machine only. The application only materializes the selected car."""
import struct, sys
from pathlib import Path
import numpy as np
R=Path(__file__).resolve().parents[2]/'Spector/Resources/SpectorDrive'
def planes(arr,code):
    a=arr.astype(code).reshape(-1)
    return np.diff(a,prepend=np.zeros_like(a[:1])).view('u1').reshape(len(a),-1).T.tobytes()

def cook(path):
    raw=Path(path).read_bytes()
    nv,ni=struct.unpack_from('<II',raw)
    assert ni%3==0 and len(raw)==8+48*nv+4*ni
    v=np.frombuffer(raw,'<f4',12*nv,8).reshape(-1,12)
    i=np.frombuffer(raw,'<u4',ni,8+48*nv).reshape(-1,3)
    assert np.isfinite(v).all() and np.max(np.abs(v[:,:3]))<2.72
    assert (v[:,9]==v[:,9].astype('u1')).all() and np.all(v[i[:,0],9:10]==v[i,9])
    glass=np.isin(v[i[:,0],9],[12,13,14,17,18])
    i=np.vstack([i[~glass],i[glass]])
    a=np.rint(v[:,:6]*[12000,12000,12000,1023,1023,1023]).astype('<i2')
    b=np.rint(v[:,6:]*[255,255,255,1,255,255]).clip(0,255).astype('u1')
    # Weld identical shading vertices, then reorder by first reference, improving
    # both vertex cache locality and entropy of index differences.
    key=np.concatenate([a.view('u1'),b],1).view('V18').ravel()
    _,inv=np.unique(key,return_inverse=True)
    _,first,remap=np.unique(inv.ravel()[i.ravel()],return_index=True,return_inverse=True)
    remap=remap.ravel()
    key=i.ravel()[first]
    count=len(key)
    assert 8+48*count+4*ni<=32*1024*1024
    data=b''.join(planes(c,'<i2') for c in a[key].T)+b''.join(planes(c,'u1') for c in b[key].T)+planes(remap,'<u4')
    assert len(data)==18*count+4*ni
    print(Path(path).name,count,'vertices',ni//3,'triangles',len(data),'compiled')
    return (count,ni),data

def bake(paths):
    assert len(paths)==3
    headers,sections=zip(*(cook(p) for p in paths))
    out=b'SDF1'+b''.join(struct.pack('<2I',*h) for h in headers)+b''.join(sections)
    (R/'fleet.sdf').write_bytes(out)

if __name__=='__main__':
    bake(sys.argv[1:])
