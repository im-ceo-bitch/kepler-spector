"""Replay the exact Swift camera and AI transforms through the GLES sibling of the Metal renderer."""
import os,sys,json,math,time
from pathlib import Path
os.environ['SPECTOR_SLOT']='3'
os.environ['SPECTOR_PREVIEW_BUNDLE']='1'
import render as g
frames=json.load(open(sys.argv[2]))
folder=Path(sys.argv[3]); folder.mkdir(exist_ok=True)
def capture(i):
 row=frames[i]
 meta,eye,view,right,up,pose,lamps,chassis=row[:8]
 actors=[(int(a[0]),int(a[1]),a[2:6],a[6:10],a[10:14]) for a in row[8:]]
 image=g.render(view[:3],eye[:3],up[:3],math.degrees(2*math.atan(right[3])),pose,lamps,chassis=chassis,traffic=actors)
 return image
for arg in sys.argv[4:]:
 picks=range(*map(int,arg.split(':'))) if ':'in arg else [int(arg)]
 for i in picks:
  target=folder/('%05d.jpg'%i)
  if not target.exists():
   start=time.time();capture(i).convert('RGB').save(target,quality=96,subsampling=0)
   if i%30==0:print(i,round(time.time()-start,3),flush=True)
