"""Check an orthographic projection of the actual installed vehicle.
This measures the upper envelope only. The source is a single side view.
It does not measure any depth, finish, lights, cabin, wheel spokes or bumpers.
"""
import hashlib
from pathlib import Path
import struct
import numpy as np
from PIL import Image
from asset_layout import unpack

root=Path(__file__).resolve().parents[2]/'Spector'/'Resources'
source=root/'Assets.xcassets'/'SpectorWhite.imageset'/'vehicle.jpeg'
assert hashlib.sha256(source.read_bytes()).hexdigest()=='28ae2114f4949ed821ec7bf1f9d6fd0b886f296218b0f23d27c483c84058426a'
grey=np.asarray(Image.open(source).convert('L'),dtype=float)
assert grey.shape==(1024,1536)
raw=unpack('car.bin',(root/'SpectorDrive'/'car.bin').read_bytes())
nv,ni=struct.unpack_from('<II',raw)
v=np.frombuffer(raw,dtype='<f4',count=nv*12,offset=8).reshape(nv,12)
i=np.frombuffer(raw,dtype='<u4',count=ni,offset=8+nv*48).reshape(ni//3,3)
u=760-v[:,1]/.00356
w=729-v[:,2]/.00356
top=np.full(1536,np.inf)
for k in range(3):
    a=i[:,k]
    b=i[:,(k+1)%3]
    for lo,hi,p,q in zip(u[a],u[b],w[a],w[b]):
        if lo>hi:lo,hi,p,q=hi,lo,q,p
        if int(hi)==int(lo):continue
        columns=np.arange(int(lo)+1,int(hi)+1)
        top[columns]=np.minimum(top[columns],p+(q-p)*(columns-lo)/(hi-lo))
stations=np.arange(199,1369)
assert np.isfinite(top[stations]).all()
# 5-column window. First contrast with local white background.
bands=np.stack([grey[278:530,c-2:c+3].mean(axis=1) for c in stations])
for threshold in [3,5,8,11]:
    edges=bands<np.median(bands[:,:10],axis=1)[:,None]-threshold
    assert edges.any(axis=1).all()
    err=np.abs(278+edges.argmax(axis=1)-top[stations])
    print('Upper side profile | columns 199-1368 | threshold %d/255 | median %.2f px | P95 %.2f px | max %.2f px'%
           (threshold,*np.percentile(err,[50,95,100])))
    if threshold==5:
        assert np.median(err)<2.0 and np.percentile(err,95)<5
# The rolling surfaces must be concentric at the source datums.
for side in [-1,1]:
    for center in [344,1176]:
        subset=(v[:,0]*side>0)&(v[:,9]==104)&(np.abs(u-center)<120)
        assert abs((u[subset].max()+u[subset].min())*.5-center)<.1
        assert abs((w[subset].max()+w[subset].min())*.5-631)<.1
        assert abs(w[subset].max()-729)<.1
print('PASS: reference tyre centres and ground line, upper silhouette regression.')
