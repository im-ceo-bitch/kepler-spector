"""Conservative projections of the imported body envelopes in the game cameras.
Use the same projection test as the Comfort camera QA. Requires SciPy and Node.
No raw car files are written."""
from pathlib import Path
import struct, subprocess
import numpy as np
from scipy.spatial import ConvexHull
from fleet_runtime import native_car

root=Path(__file__).resolve().parent
for slot in [1,2,3]:
    raw=native_car(slot)
    n=struct.unpack_from('<I',raw)[0]
    v=np.frombuffer(raw,'<f4',12*n,8).reshape(n,12)
    # With a positive near depth, the extrema of perspective projection
    # always occur on the convex hull. This tests the rest geometry.
    v=v[ConvexHull(v[:,:3]).vertices]
    b=struct.pack('<II',len(v),0)+v.tobytes()
    print('Vehicle',slot,'hull',len(v),flush=True)
    subprocess.run(['node',str(root/'qa_camera.cjs'),'--envelope'],input=b,check=True)
