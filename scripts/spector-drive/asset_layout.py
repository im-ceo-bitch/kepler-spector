"""Byte-exact data layout used to keep this update under the web upload limit.
SDD1 transport is lossless after the mobile bake of the scenery and detail maps.
No third-party package is needed for project validation or Xcode.
"""
import struct
MAGIC = b'SDD1'

def segments(name,data):
    if not name.endswith('.bin'): raise ValueError('unexpected name')
    v,i=struct.unpack_from('<II',data)
    if 8+v*48+i*4!=len(data) or v<3 or not i or i%3: raise ValueError('mesh header')
    return [(8,48,v),(8+48*v,4,i)]

def pack(name,raw):
    import numpy as np
    sets=segments(name,raw)
    out=bytearray(MAGIC+raw[:sets[0][0]])
    for start,width,count in sets:
        src=np.frombuffer(raw,'u1',count*width,start).reshape(count,width)
        out.extend(np.diff(src,axis=0,prepend=np.zeros_like(src[:1])).T.tobytes())
    return bytes(out)

def unpack(name,raw):
    if not raw.startswith(MAGIC): raise ValueError('wrong vertex/texture encoding '+name)
    buf=memoryview(raw)[4:]
    out=bytearray(buf)
    from itertools import accumulate
    for start,width,count in segments(name,buf):
        for k in range(width):
            off=start+k*count
            sums=accumulate(buf[off:off+count])
            out[start+k:start+count*width:width]=bytes(total & 255 for total in sums)
    return bytes(out)

def scenery(name,raw):
    # Sub-millimetre mobile atlas bake, never applied to car geometry.
    import numpy as np
    buf=bytearray(raw)
    v=np.frombuffer(buf,'<f4',struct.unpack_from('<I',buf)[0]*12,8).reshape(-1,12)
    scales=[512]*3+[64]*3+[64]*3+[1,512,512]
    v[:]=np.rint(v*scales)/scales
    return bytes(buf)

def detail(raw):
    import numpy as np
    from scipy.ndimage import map_coordinates
    if len(raw)==640*640*4: return raw
    assert len(raw)==1024*1024*4
    a=np.frombuffer(raw,np.uint8).astype('f4')
    a=np.rint(np.rint(a*(31/255))*(255/31)).astype('u1').reshape(1024,1024,4)
    pixels=np.arange(640)*1024/640
    coords=np.stack(np.broadcast_arrays(pixels[:,None],pixels[None,:]))
    small=np.stack([map_coordinates(b,coords,order=1,mode='grid-wrap') for b in np.moveaxis(a,2,0)],axis=2)
    return (np.rint(small*(31/255))*(255/31)).round().astype('u1').tobytes()

def hashes(folder):
    import hashlib
    names='car.bin road.bin canyon.bin oasis.bin noise.rgba shade.rg logo.rgba sign.rgba reflection.rgba stone.rgba horn.wav comfort.sdb fleet.sdf traffic.bin road.runs canyon.runs oasis.runs'.split()
    digest=''.join(hashlib.sha256((folder/name).read_bytes()).hexdigest()+'  '+name+'\n' for name in names)
    (folder/'SHA256SUMS').write_text(digest)

def install(folder):
    for name in ['car.bin','canyon.bin','oasis.bin','road.bin']:
        path=folder/name
        raw=path.read_bytes()
        if raw.startswith(MAGIC):
            unpack(name,raw)
            continue
        if name!='car.bin': raw=scenery(name,raw)
        packed=pack(name,raw)
        if unpack(name,packed)!=raw: raise ValueError('roundtrip failed: '+name)
        path.write_bytes(packed)
    for name in ('stone.rgba','noise.rgba'):
        path=folder/name
        path.write_bytes(detail(path.read_bytes()))
    hashes(folder)

if __name__=='__main__':
    from pathlib import Path
    install(Path(__file__).resolve().parents[2]/'Spector/Resources/SpectorDrive')
