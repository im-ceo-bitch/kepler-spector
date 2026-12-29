import os, ctypes as C, json, base64, io, sys
from pathlib import Path
from PIL import Image
os.environ['EGL_PLATFORM']='surfaceless'
os.environ['LIBGL_ALWAYS_SOFTWARE']='1'
E=C.CDLL('libEGL.so.1'); G=C.CDLL('libGLESv2.so.2')
P=C.c_void_p; I=C.c_int; U=C.c_uint; F=C.c_float; B=C.c_ubyte; S=C.c_char_p
def fn(lib,name,rest,args):
 f=getattr(lib,name);f.restype=rest;f.argtypes=args;return f
display=fn(E,'eglGetDisplay',P,[P])(None)
assert display
major=I();minor=I()
assert fn(E,'eglInitialize',U,[P,C.POINTER(I),C.POINTER(I)])(display,C.byref(major),C.byref(minor))
assert fn(E,'eglBindAPI',U,[U])(0x30A0)
config=P();count=I();attrs=(I*17)(0x3033,1,0x3040,0x40,0x3024,8,0x3023,8,0x3022,8,0x3021,8,0x3025,24,0x3038,0,0)
assert fn(E,'eglChooseConfig',U,[P,C.POINTER(I),C.POINTER(P),I,C.POINTER(I)])(display,attrs,C.byref(config),1,C.byref(count)) and count.value
from math import *
import numpy as np,struct,time
w,h=map(int,sys.argv[1].split('x'))
surfattrs=(I*5)(0x3057,w,0x3056,h,0x3038)
surface=fn(E,'eglCreatePbufferSurface',P,[P,P,C.POINTER(I)])(display,config,surfattrs)
context=fn(E,'eglCreateContext',P,[P,P,P,C.POINTER(I)])(display,config,None,(I*3)(0x3098,3,0x3038))
assert surface and context
assert fn(E,'eglMakeCurrent',U,[P,P,P,P])(display,surface,surface,context)
getstr=fn(G,'glGetString',S,[U]);print(getstr(0x1F02).decode(),getstr(0x1F01).decode())
createShader=fn(G,'glCreateShader',U,[U]);shaderSource=fn(G,'glShaderSource',None,[U,I,C.POINTER(S),C.POINTER(I)]);compileShader=fn(G,'glCompileShader',None,[U])
getShaderiv=fn(G,'glGetShaderiv',None,[U,U,C.POINTER(I)]);getShaderLog=fn(G,'glGetShaderInfoLog',None,[U,I,C.POINTER(I),P])
createProgram=fn(G,'glCreateProgram',U,[]);attach=fn(G,'glAttachShader',None,[U,U]);link=fn(G,'glLinkProgram',None,[U]);getProgram=fn(G,'glGetProgramiv',None,[U,U,C.POINTER(I)]);getProgramLog=fn(G,'glGetProgramInfoLog',None,[U,I,C.POINTER(I),P]);useProgram=fn(G,'glUseProgram',None,[U])
def program(vs,fs):
 p=createProgram()
 for type,source in [(0x8B31,vs),(0x8B30,fs)]:
  sh=createShader(type);b=source.encode();src=S(b);shaderSource(sh,1,C.byref(src),None);compileShader(sh);st=I();getShaderiv(sh,0x8B81,C.byref(st))
  if not st.value:
   msg=C.create_string_buffer(4096);getShaderLog(sh,4096,None,msg);raise RuntimeError(msg.value.decode())
  attach(p,sh)
 link(p);st=I();getProgram(p,0x8B82,C.byref(st))
 if not st.value:
  msg=C.create_string_buffer(4096);getProgramLog(p,4096,None,msg);raise RuntimeError(msg.value.decode())
 return p
ROOT=Path(__file__).resolve().parent
BUNDLE=ROOT.parents[1]/'Spector'/'Resources'/'SpectorDrive'
# By default the preview is a capture of the resources used by the app.
# A complete local rebuild is also supported while baking new reflection probes.
REBUILD=(ROOT/'car.bin').is_file() and os.getenv('SPECTOR_PREVIEW_BUNDLE')!='1'
def asset(name):
 return (ROOT if REBUILD else BUNDLE)/name
SLOT=int(os.getenv("SPECTOR_SLOT",0))
def asset_bytes(name):
 if name=='car.bin' and os.getenv('SPECTOR_MESH'):return Path(os.environ['SPECTOR_MESH']).read_bytes()
 if name=="car.bin" and SLOT:
  from fleet_runtime import native_car
  return native_car(SLOT)
 data=asset(name).read_bytes()
 if not REBUILD and data[:4]==b'SDD1':
  # Same column deltas as sd_decode_asset, vectorized for offline renders.
  from asset_layout import segments
  data=memoryview(data)[4:]
  out=bytearray(data)
  for base,width,count in segments(name,data):
   planes=np.frombuffer(data,'u1',count*width,base).reshape(width,count)
   out[base:base+width*count]=planes.cumsum(1,dtype='u1').T.tobytes()
  return bytes(out)
 return data
p=program((ROOT/'scene.vert').read_text(),(ROOT/'scene.frag').read_text());useProgram(p)
viewport=fn(G,'glViewport',None,[I,I,I,I]);viewport(0,0,w,h)
enable=fn(G,'glEnable',None,[U]);disable=fn(G,'glDisable',None,[U]);depthFunc=fn(G,'glDepthFunc',None,[U]);depthMask=fn(G,'glDepthMask',None,[B]);blendFunc=fn(G,'glBlendFunc',None,[U,U]);clearColor=fn(G,'glClearColor',None,[F,F,F,F]);clear=fn(G,'glClear',None,[U]);clearColor(.77,.67,.52,1);clear(0x4000|0x100)
genVAO=fn(G,'glGenVertexArrays',None,[I,C.POINTER(U)]);bindVAO=fn(G,'glBindVertexArray',None,[U]);genBuf=fn(G,'glGenBuffers',None,[I,C.POINTER(U)]);bindBuf=fn(G,'glBindBuffer',None,[U,U]);bufferData=fn(G,'glBufferData',None,[U,C.c_ssize_t,P,U]);attrib=fn(G,'glVertexAttribPointer',None,[U,I,U,B,I,P]);enableAttrib=fn(G,'glEnableVertexAttribArray',None,[U]);drawArrays=fn(G,'glDrawArrays',None,[U,I,I])
genTex=fn(G,'glGenTextures',None,[I,C.POINTER(U)]);bindTex=fn(G,'glBindTexture',None,[U,U]);texImage=fn(G,'glTexImage2D',None,[U,I,I,I,I,I,U,U,P]);param=fn(G,'glTexParameteri',None,[U,U,I]);mipmap=fn(G,'glGenerateMipmap',None,[U]);tex={}
loc=fn(G,'glGetUniformLocation',I,[U,S]);mat4=fn(G,'glUniformMatrix4fv',None,[I,I,B,C.POINTER(F)]);v3=fn(G,'glUniform3fv',None,[I,I,C.POINTER(F)]);v4=fn(G,'glUniform4fv',None,[I,I,C.POINTER(F)]);u1f=fn(G,'glUniform1f',None,[I,F]);u1i=fn(G,'glUniform1i',None,[I,I]);draw=fn(G,'glDrawElements',None,[U,I,U,P]);glerr=fn(G,'glGetError',U,[])
def mesh(data):
 nv,ni=struct.unpack('<II',data[:8]);assert len(data)==8+nv*48+ni*4
 v=U();genVAO(1,C.byref(v));bindVAO(v)
 for target,raw in [(0x8892,data[8:8+nv*48]),(0x8893,data[8+nv*48:])]:
  b=U();genBuf(1,C.byref(b));bindBuf(target,b);bufferData(target,len(raw),raw,0x88E4)
 for k,(cnt,start) in enumerate([(3,0),(3,12),(3,24),(1,36),(2,40)]):
  attrib(k,cnt,0x1406,0,48,start);enableAttrib(k)
 return v,ni
sky=mesh(struct.pack('<II',3,3)+np.array([[x,y,0,0,0,1,0,0,0,30,0,0]for x,y in [(-1,-1),(3,-1),(-1,3)]],'<f4').tobytes()+struct.pack('<III',0,1,2))
carBytes=asset_bytes('car.bin')
def opaque_count(raw):
 nv,ni=struct.unpack_from('<II',raw)
 mats=np.frombuffer(raw,'<f4',nv*12,offset=8).reshape((nv,12))[:,9]
 flat=np.frombuffer(raw,'<u4',ni,offset=8+48*nv)
 mask=np.isin(mats[flat],[12,13,14,17,18])
 n=ni-int(mask.sum())
 assert not mask[:n].any() and mask[n:].all(), 'run contact on the vehicle before export'
 return n
opaque=opaque_count(carBytes)
assets={name:mesh(asset_bytes(name+'.bin')) for name in ('canyon','road','oasis')}
assets['car']=mesh(carBytes)
cullFace=fn(G,'glCullFace',None,[U])
del carBytes
activate=fn(G,'glActiveTexture',None,[U])
def texture(k,name,tw,th,raw,rg=False,repeat=False):
 activate(0x84C0+k);b=U();genTex(1,C.byref(b));bindTex(0x0DE1,b)
 texImage(0x0DE1,0,0x8229 if rg else 0x8058,tw,th,0,0x1903 if rg else 0x1908,0x1401,raw)
 if not rg:mipmap(0x0DE1)
 param(0x0DE1,0x2801,0x2600 if rg else 0x2703);param(0x0DE1,0x2800,0x2600 if rg else 0x2601)
 param(0x0DE1,0x2802,0x2901 if repeat else 0x812F);param(0x0DE1,0x2803,0x2901 if repeat else 0x812F)
 u1i(loc(p,name.encode()),k)
detailSize=640
texture(0,'field',detailSize,detailSize,asset('noise.rgba').read_bytes(),False,True)
texture(1,'shade',1024,8192,asset('shade.rg').read_bytes(),True)
for k,name,key,W,H in [(2,'logo','logo',1640,244),(3,'signTex','sign',1024,512),(4,'env','reflection',512,4096)]:
 if key=='reflection' and sys.argv[2:3]==['env']:
  texture(k,name,1,1,b'\x00\x00\x00\xff')
  continue
 if REBUILD:
  file=asset(key+'.png')
  if not file.exists() and key=='reflection' and sys.argv[2:3]==['env']:
   # No vehicle is drawn while baking the initial environment.
   texture(k,name,1,1,b'\x00\x00\x00\xff')
   continue
  with Image.open(file) as source:
   assert source.size==(W,H),file
   raw=source.convert('RGBA').tobytes()
 else:
  raw=asset(key+'.rgba').read_bytes()
 assert len(raw)==W*H*4,key
 texture(k,name,W,H,raw)
texture(5,"stone",detailSize,detailSize,asset("stone.rgba").read_bytes(),False,True)
enable(0x0B71);depthFunc(0x0203);disable(0x0B44)
from corridor import slope,center
windows={}
for name in ('canyon','road','oasis'):
 data=asset(name+'.runs').read_bytes()
 runs=[]
 start=0
 for lo,hi,num in struct.iter_unpack('<ffI',data[4:]):
  runs.append((lo,hi,start,num))
  start+=num
 assert start==assets[name][1]
 windows[name]=runs
trafficMeshes=[]
if asset('traffic.bin').is_file():
 data=asset('traffic.bin').read_bytes();cursor=0
 for i in range(8):
  nv,ni=struct.unpack_from('<II',data,cursor)
  end=cursor+8+nv*48+4*ni
  trafficMeshes.append(mesh(data[cursor:end]))
  cursor=end
 assert cursor==len(data)
 del data

# Optional iOS-like 4x MSAA for the software preview. Always resolve color
# into a single-sample RGBA8 target before reading back via OpenGL ES.
samples=int(os.getenv('SPECTOR_PREVIEW_SAMPLES','1'))
if samples>1:
 assert samples in (2,4)
 framebuffer=0x8D40
 readTarget,drawTarget,rb=0x8CA8,0x8CA9,0x8D41
 bindTarget=fn(G,'glBindFramebuffer',None,[U,U])
 blit=fn(G,'glBlitFramebuffer',None,[I]*8+[U,U])
 def target(multisampled):
  fb=U()
  fn(G,'glGenFramebuffers',None,[I,C.POINTER(U)])(1,C.byref(fb))
  bindTarget(framebuffer,fb)
  for attachment,fmt in ([(0x8CE0,0x8058),(0x8D00,0x81A6)] if multisampled else [(0x8CE0,0x8058)]):
   buffer=U()
   fn(G,'glGenRenderbuffers',None,[I,C.POINTER(U)])(1,C.byref(buffer))
   fn(G,'glBindRenderbuffer',None,[U,U])(rb,buffer)
   fn(G,'glRenderbufferStorageMultisample',None,[U,I,U,I,I])(rb,samples if multisampled else 0,fmt,w,h)
   fn(G,'glFramebufferRenderbuffer',None,[U,U,U,U])(framebuffer,attachment,rb,buffer)
  assert fn(G,'glCheckFramebufferStatus',U,[U])(framebuffer)==0x8CD5
  return fb
 resolve=target(False)
 multi=target(True)
 actual=I()
 fn(G,'glGetIntegerv',None,[U,C.POINTER(I)])(0x80A9,C.byref(actual))
 assert actual.value>=samples
 print('Multisample target', actual.value)
 assert glerr()==0

def unit(a):return np.array(a)/np.linalg.norm(a)
def render(view,cam,up,hfov,car,inputs,bg=False,chassis=(0,0,0,0),studio=False,traffic=()):
 forward=unit(view);right=unit(np.cross(forward,up));up=np.cross(right,forward)
 t=tan(radians(hfov)*.5)
 actors=[]
 for slot,color,pose,lights,bodyControl in traffic:
  d=np.array([pose[0]-cam[0],pose[1]-cam[1],.89-cam[2]])
  depth=d@forward
  if abs(d[1])<195 and depth>-5 and abs(d@right)<(max(0,depth)+5)*t+5:
   actors.append((slot,color,pose,lights,bodyControl))
 shadows=np.array([v[2] for v in actors],'<f4')
 if actors:v4(loc(p,b'actorShadow[0]'),len(actors),shadows.ctypes.data_as(C.POINTER(F)))
 for name,val in [('eye',[*cam,SLOT]),('forwardV',[*forward,-len(actors)]),('rightV',[*right,t]),('upV',[*up,t*h/w]),('car',car),('state',inputs),('chassis',chassis)]:
  v4(loc(p,name.encode()),1,(F*4)(*val))
 clear(0x4000|0x100)
 model,total=assets['car']
 if not bg:
  bindVAO(model);draw(4,opaque,0x1405,None)
 if not studio:
  ahead=forward[1]
  for name in ('road','oasis','canyon'):
   lo=cam[1]-(55 if ahead>.84 and t<1.24 else 478)
   hi=cam[1]+(55 if ahead<-.84 and t<1.24 else 478)
   obj=assets[name][0]
   visible=[(start,num) for a,b,start,num in windows[name] if a<hi and b>lo]
   if visible:
    first=visible[0][0]
    bindVAO(obj);draw(4,sum(visible[-1])-first,0x1405,P(first*4))
  bindVAO(sky[0]);draw(4,sky[1],0x1405,None)
  for slot,color,pose,lights,bodyControl in actors:
   for key,val in [('eye',[*cam,slot]),('forwardV',[*forward,1+color]),('car',pose),('state',lights),('chassis',bodyControl)]:
    v4(loc(p,key.encode()),1,(F*4)(*val))
   obj,count=trafficMeshes[slot+(4 if abs(pose[1]-cam[1])>49 else 0)]
   bindVAO(obj);draw(4,count,0x1405,None)
  if actors:
   for key,val in [('eye',[*cam,SLOT]),('forwardV',[*forward,-len(actors)]),('car',car),('state',inputs),('chassis',chassis)]:
    v4(loc(p,key.encode()),1,(F*4)(*val))
 if not bg and total>opaque:
  bindVAO(model);enable(0x0BE2);blendFunc(0x0302,0x0303)
  enable(0x0B44);depthMask(0)
  for side in [0x0404,0x0405]:
   cullFace(side);draw(4,total-opaque,0x1405,C.c_void_p(opaque*4))
  disable(0x0B44);disable(0x0BE2);depthMask(1)
 if samples>1:
  bindTarget(drawTarget,resolve)
  blit(0,0,w,h,0,0,w,h,0x4000,0x2600)
  bindTarget(readTarget,resolve)
 pixels=(B*(w*h*4))();fn(G,'glReadPixels',None,[I,I,I,I,U,U,P])(0,0,w,h,0x1908,0x1401,pixels)
 if samples>1: bindTarget(framebuffer,multi)
 e=glerr();assert e==0,hex(e)
 return Image.frombytes('RGBA',(w,h),bytes(pixels),'raw','RGBA',0,-1)
def frame(y=0,side=1.8,yaw=0,angle=0,radius=7.45,height=4.24,pitch=14.7,hfov=None,brake=0,turn=0,spin=None,chassis=(0,0,0,0)):
 a=atan(slope(y));x=center(y)+side
 q=a+radians(angle);r=radians(pitch);b=a+radians(yaw)
 cam=(x-sin(q)*radius,y-cos(q)*radius,height)
 fwd=(sin(q)*cos(r),cos(q)*cos(r),-sin(r))
 spin=y/(.349,.331,.32932,.3830975)[SLOT] if spin is None else spin
 return render(fwd,cam,[0,0,1],hfov or degrees(2*atan(max(.299,.63*w/h))),(x,y,cos(b),sin(b)),(cos(spin),sin(spin),brake,turn),chassis=chassis)
if __name__=='__main__':
 t0=time.time()
 if sys.argv[2]=='env':
  assert w==h==128, 'Atlas requires 128x128 capture faces'
  # Each row is a full equirectangular panorama at a different road station.
  # Pad the longitude wrap by one 8px block at each end, and replicate polar
  # rows, so the four coarsest sampled mip levels do not bleed between views.
  A=(((np.arange(4*w)+.5-8)/(4*w-16))*(2*pi)-pi)[None,:]
  elev=(pi/2-pi*np.clip((np.arange(h*2)+.5-8)/(h*2-16),0.,1.))[:,None]
  D=np.stack(np.broadcast_arrays(np.sin(A)*np.cos(elev),np.cos(A)*np.cos(elev),np.sin(elev)),axis=-1)
  atlas=np.empty((32*h,4*w,4),dtype='u1')
  for i,y in enumerate(np.linspace(0.,3600.,16)):
   d=np.array([center(y)+3.6,y,1.27])
   out=atlas[i*2*h:(i+1)*2*h]
   for front in np.vstack((np.eye(3),-np.eye(3))):
    U0=[0,0,1] if front[2]==0 else [0,1,0]
    data=np.array(render(front,d,U0,90,(900,900,1,0),(1,0,0,0),True,chassis=(0,0,0,-1)))
    t=D@front;mask=t>=np.abs(D).max(axis=2)
    directions=D[mask]/t[mask,None];axis=np.cross(front,U0)
    u=np.clip((w*.5*(1+directions@axis)).astype(int),0,w-1)
    v=np.clip((h*.5*(1-directions@U0)).astype(int),0,h-1)
    out[mask]=data[v,u]
  # RGB stores pre-grade radiance at 0.8 exposure. The fourth channel
  # carries 1.2 / range for finite geometry, zero for sky. Never premultiply!
  assert atlas[...,3].min()==0 and atlas[...,3].max()>170
  Image.fromarray(atlas).save('reflection.png')
 else:
  for i,s in enumerate(sys.argv[2:]):
   a=list(map(float,s.split(',')))
   frame(*a).save('tmp%d.png'%i)
 print('seconds',time.time()-t0)
