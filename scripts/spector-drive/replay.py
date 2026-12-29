"""Offline GL replay of drive_run.c telemetry. No synthetic car trajectory."""
import csv,math,os,subprocess,sys,time
from pathlib import Path
from math import sin, cos, atan, tan, degrees, radians
import render as gl
w,h=gl.w,gl.h
rows=list(csv.DictReader(open(sys.argv[2],encoding='utf8')))
assert len(rows)==16*60
sample=sys.argv[3]=='sample'
if not sample:
 proc=subprocess.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','rgba','-s',f'{w}x{h}','-r','30','-i','-','-an','-vf','scale=720:1280:flags=lanczos:out_color_matrix=bt709,format=yuv420p','-c:v','libx264','-threads','3','-crf','14','-preset','fast','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709',sys.argv[3]],stdin=subprocess.PIPE)
cam=[38,7.5,2.68,7.65]
t0=time.time()
for i,row in enumerate(rows):
 d={k:float(v) for k,v in row.items()};y=d['y'];side=d['lane']
 a=atan(22/73*sin(y/73)); x=22*(1-cos(y/73))+side
 if d['throttle']>0 or d['distance']>0:
  target=[5*cos(y/73),13.55,4.1,8.3]
  cam=[p+(q-p)*(1-math.exp(-3.22/60)) for p,q in zip(cam,target)]
 if i%2 or (sample and i not in [0,270,400,790,900]):continue
 angle,pitch,height,dist=cam
 q=a+radians(angle);r=radians(pitch);b=a+d['yaw']
 k=min(1,max(0,(angle-6)/30));u=q+radians(2.1)*sin(2*radians(angle))*k
 half=max(.296+.049*k+.022*k*sin(radians(angle))**2,.59*w/h*(1-.27*k))
 im=gl.render((sin(u)*cos(r),cos(u)*cos(r),-sin(r)),(x-sin(q)*dist,y-cos(q)*dist,height),[0,0,1],degrees(2*atan(half)),(x,y,cos(b),sin(b)),(cos(d['spin']),sin(d['spin']),int(d['brake']>0),d['signal']),chassis=(d['steer'],d['pitch'],d['roll'],1))
 if sample:im.save(f'../preview-{i}.png')
 else:proc.stdin.write(im.tobytes())
 if i%60==0:print(i//2,'frames',round(time.time()-t0,2),flush=True)
if not sample:
 proc.stdin.close()
 assert proc.wait()==0
