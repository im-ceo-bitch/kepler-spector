"""Render the actual scene to a silent review clip, independent of iOS timing."""
import sys,subprocess
from render import *
def ramp(a,b,t):
 u=min(1,max(0,(t-a)/(b-a)))
 return u*u*(3-2*u)
def integral(a,b,t):
 u=min(1,max(0,(t-a)/(b-a)))
 return (b-a)*u**3*(1-u*.5)+max(0,t-b)
def shot(t):
 y=22*integral(.35,4.9,t)-8*integral(8,9.55,t)+8*integral(10,12.45,t)-20*integral(14.2,16.7,t)
 x=lambda t: 1.8-3.6*ramp(4.65,6.78,t)+3.6*ramp(10.85,13.15,t)
 yaw=degrees(atan((x(t+.01)-x(t-.01))/.4))
 lead=1-ramp(0,3.7,t); village=ramp(6.3,8.45,t)-ramp(8.45,10.6,t)
 end=ramp(12.7,16.4,t)
 angle=5*cos(y/73)+38*lead+18*village-23*end
 radius=8.3-.82*lead-.45*end
 height=4.1-1.41*lead-.75*village-.93*end
 pitch=13.55-6.05*lead-3.59*village-4.08*end
 blink=-1 if 4.1<t<6.78 and (t-4.1)%.75<.39 else (1 if 10.35<t<13.21 and (t-10.35)%.75<.39 else 0)
 return y,x(t),yaw,angle,radius,height,pitch,38+4.5*lead+2.6*end, int(8.0<t<9.55 or 14.2<t or t<.28),blink
if __name__=='__main__':
 if sys.argv[2]=='preview':
  for i in range(17):frame(*shot(i)).save('s%02d.png'%i)
 else:
  rate=30
  cmd=['ffmpeg','-v','error','-y','-f','rawvideo','-pixel_format','rgba','-video_size',f'{w}x{h}','-framerate',str(rate),'-i','-','-vf','scale=900:1440:flags=lanczos:out_color_matrix=bt709,format=yuv420p','-c:v','libx264','-threads','3','-preset','fast','-crf','16','-color_primaries','bt709','-color_trc','bt709','-colorspace','bt709','-movflags','+faststart',sys.argv[2]]
  proc=subprocess.Popen(cmd,stdin=subprocess.PIPE)
  t0=time.time()
  for i in range(495):
   proc.stdin.write(frame(*shot(i/rate)).tobytes())
   if i%30==0:print(i,'frames',round(time.time()-t0,2),flush=True)
  proc.stdin.close()
  assert proc.wait()==0
