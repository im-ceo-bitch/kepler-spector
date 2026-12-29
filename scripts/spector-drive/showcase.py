"""Cinematic camera pass over the shipped car.bin, driven by drive_run.c --showcase.
python3 showcase.py 1920x1080 take.csv take.mp4
The camera is for inspection, not a recording from a phone. No post-rendered car.
"""
import csv, subprocess, sys, time
import numpy as np
import render as gl
from math import sin, cos, atan, tan, degrees, radians, pi
rows=list(csv.DictReader(open(sys.argv[2],encoding='utf8')))
assert len(rows)==20*60
def smooth(t,a,b):
    m=min(max((t-a)/(b-a),0.),1.)
    return m*m*(3-2*m)
def take(row):
    d={k:float(v) for k,v in row.items()}; time=d['t']
    if gl.SLOT: d['spin']=d['distance']/(.34888,.331,.32932,.3830975)[gl.SLOT]
    y=d['y'];side=d['lane']; a=atan(22/73*sin(y/73));x=22*(1-cos(y/73))+side
    yaw=a+d['yaw']
    # Camera targets expressed in car coordinates. The tracking shots show
    # the rear light clusters and the roof from the passenger's game angle.
    S=lambda a,b: smooth(time,a,b)
    if time<5:
        angle=148-26*S(-.8,5.9)
        height=1.26+.72*S(-1,5.8)
        radius=8.3+.15*S(0,5)
        span=4.92+.97*S(-.6,4.85)
    elif time<10.03:
        angle=112-53*S(4,11.7)
        height=1.06-.21*S(5,8)+.35*S(8,11.4)
        radius=9.9
        span=5.82+.14*S(6,9)
    elif time<14.5:
        angle=12+11*S(9.8,13.65)-6*S(13.65,15.2)
        height=3.25-1.48*S(9.7,13.9)
        radius=7.82-.24*S(10.5,14.55)
        span=10.74+1.76*S(10.1,13.6)
    else:
        angle=-5-39*S(13.2,20.5)
        height=1.40+.48*S(14.5,20)
        radius=8.5+.8*S(15,20)
        span=4.75+1.04*S(14,19)
    # Track the centre of the projected silhouette, not just the wheelbase.
    q=yaw+radians(angle)
    origin=np.array([x,y,0.])
    cam=origin+np.array([-sin(q)*radius,-cos(q)*radius,height])
    target=origin+np.array([-.093*sin(yaw),-.093*cos(yaw),.715])
    fwd=gl.unit(target-cam)
    right=gl.unit(np.cross(fwd,[0,0,1]))
    up=np.cross(right,fwd)
    # Rounded car outline, with margins for tyres and mirrors.
    outline=[]
    for ux,uy,uz in ((.72,2.17,.47),(.73,-2.37,.52),(.94,1.65,.4),(.94,-1.65,.4),
                     (.86,1.47,0),(.86,-1.47,0),(.72,-.8,1.42),(.71,.09,1.46),(.74,-2.29,.97)):
        for side in (ux,-ux):
            outline.append(origin+np.array([side*cos(yaw)+uy*sin(yaw),uy*cos(yaw)-side*sin(yaw),uz])-cam)
    pts=np.array(outline)
    projected=pts@np.stack([right,up,fwd],axis=1)
    ndc=projected[:,:2]/projected[:,2:]
    du,dv=(ndc.max(0)+ndc.min(0))*.5
    view=gl.unit(fwd+right*du+up*(dv+.006))
    hfov=2*degrees(atan(max(span/(2*radius),np.ptp(ndc[:,0])*.598,np.ptp(ndc[:,1])*1.27)))
    if 10.03<=time<14.5:
        # Tilt up as the arch clears the palms. Keep the rear in the
        # lower left third while the player changes lanes through the oasis.
        hfov=69.+7.1*S(9.9,13.)
        view=gl.unit(fwd+right*(.033+.09*S(10.5,13.35))+up*(.143+.047*S(10.2,13.65)))
    lamps=2 if 1.42<=time<1.76 or 2.0<=time<2.34 or (gl.SLOT==2 and 3.61<=time<3.95) else int(time>=.62)
    if gl.SLOT==3 and time>=13.0:
        q=yaw+radians(27+7*S(13,16))
        cam=origin+np.array([-sin(q)*8.9,-cos(q)*8.9,3.8-.95*S(13,16)])
        view=gl.unit(origin+np.array([0.,0.,.81])-cam)
        hfov=36.5
    return gl.render(view,cam,[0,0,1],hfov,(x,y,cos(yaw),sin(yaw)),
                     (cos(d['spin']),sin(d['spin']),int(d['brake']>0),d['signal']),
                     chassis=(d['steer'],d['pitch'],d['roll'],lamps))
if sys.argv[3]=='test':
    for j in [0,2,4,5,7,8,10,11,13,14,15,16,18,19]:
        take(rows[j*60]).save(f'../frame-{j:02d}.png')
else:
    multi='--fleet' in sys.argv
    cuts={0:1,70:2,150:3,225:1,300:2,390:3,480:2,540:1}
    if multi:
        from fleet_runtime import native_car
        cars={}
        for slot in (1,2,3):
            geo=native_car(slot)
            cars[slot]=(gl.mesh(geo),gl.opaque_count(geo))
        del geo
    enc=subprocess.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','rgba','-s',f'{gl.w}x{gl.h}','-r','30','-i','-','-an','-vf','scale=1280:720:flags=lanczos:out_color_matrix=bt709,format=yuv420p','-c:v','libx264','-threads','3','-crf','19','-preset','medium','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709',sys.argv[3]],stdin=subprocess.PIPE)
    t0=time.time()
    for i,row in enumerate(rows[::2]):
        if multi and i in cuts:
            gl.SLOT=cuts[i]
            gl.assets['car'],gl.opaque=cars[gl.SLOT]
        enc.stdin.write(take(row).tobytes())
        if i%30==0: print(i,'frames',round(time.time()-t0,2),flush=True)
    enc.stdin.close()
    assert enc.wait()==0
