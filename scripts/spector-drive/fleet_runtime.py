from pathlib import Path
import sys,os
from ctypes import c_void_p,c_size_t,c_int,CDLL,create_string_buffer
def native_car(slot):
    # Exercise the exact iOS resource loader for offline inspection.
    import tempfile,subprocess
    root=Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory() as temp:
        so=Path(temp)/"vehicle.so"
        subprocess.run([os.environ.get('CC','cc'),'-shared','-fPIC','-O2','-std=c11','-x','c','-I',str(root/'Spector/Features'),'-o',str(so),'-'],check=True,input=b'#include "DriveLayout.h"\nsize_t decode(const void *a,size_t n,int i,void *b,size_t m){return sd_vehicle(a,n,i,b,m);}\n')
        decode=CDLL(str(so)).decode
        decode.argtypes=[c_void_p,c_size_t,c_int,c_void_p,c_size_t]
        decode.restype=c_size_t
        data=(root/'Spector/Resources/SpectorDrive/fleet.sdf').read_bytes()
        size=decode(data,len(data),slot,None,0)
        assert size and size<=32*1024*1024
        dst=create_string_buffer(size)
        assert decode(data,len(data),slot,dst,size)==size
        return dst.raw
