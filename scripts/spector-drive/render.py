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
p=program(Path('scene.vert').read_text(),Path('scene.frag').read_text());useProgram(p)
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
assets={name:mesh(Path(name+'.bin').read_bytes()) for name in ('car','canyon','road','oasis')}
activate=fn(G,'glActiveTexture',None,[U])
def texture(k,name,tw,th,raw,rg=False,repeat=False):
 activate(0x84C0+k);b=U();genTex(1,C.byref(b));bindTex(0x0DE1,b)
 texImage(0x0DE1,0,0x822B if rg else 0x8058,tw,th,0,0x8227 if rg else 0x1908,0x1401,raw)
 if not rg:mipmap(0x0DE1)
 param(0x0DE1,0x2801,0x2600 if rg else 0x2703);param(0x0DE1,0x2800,0x2600 if rg else 0x2601)
 param(0x0DE1,0x2802,0x2901 if repeat else 0x812F);param(0x0DE1,0x2803,0x2901 if repeat else 0x812F)
 u1i(loc(p,name.encode()),k)
texture(0,'field',1024,1024,Path('noise.rgba').read_bytes(),False,True)
texture(1,'shade',2048,4096,Path('shade.rg').read_bytes(),True)
for k,name,file in [(2,'logo','logo.png'),(3,'signTex','sign.png'),(4,'env','reflection.png')]:
 im=Image.open(file).convert('RGBA') if Path(file).exists() else Image.new('RGBA',(8,8),'#91a9bd')
 texture(k,name,*im.size,im.tobytes())
texture(5,"stone",1024,1024,Path("stone.rgba").read_bytes(),False,True)
enable(0x0B71);depthFunc(0x0203);disable(0x0B44)
def unit(a):return np.array(a)/np.linalg.norm(a)
def render(view,cam,up,hfov,car,inputs,bg=False):
 forward=unit(view);right=unit(np.cross(forward,up));up=np.cross(right,forward)
 t=tan(radians(hfov)*.5)
 for name,val in [('eye',[*cam,0]),('forwardV',[*forward,0]),('rightV',[*right,t]),('upV',[*up,t*h/w]),('car',car),('state',inputs)]:
  v4(loc(p,name.encode()),1,(F*4)(*val))
 clear(0x4000|0x100)
 for obj,count in ([assets['car']] if not bg else [])+[assets['road'],assets['oasis'],assets['canyon'],sky]:
  bindVAO(obj);draw(4,count,0x1405,None)
 pixels=(B*(w*h*4))();fn(G,'glReadPixels',None,[I,I,I,I,U,U,P])(0,0,w,h,0x1908,0x1401,pixels)
 e=glerr();assert e==0,hex(e)
 return Image.frombytes('RGBA',(w,h),bytes(pixels),'raw','RGBA',0,-1)
def frame(y=0,side=1.8,yaw=0,angle=0,radius=7.45,height=4.24,pitch=14.7,hfov=None,brake=0,turn=0,spin=None):
 a=atan(22/73*sin(y/73));x=22*(1-cos(y/73))+side
 q=a+radians(angle);r=radians(pitch);b=a+radians(yaw)
 cam=(x-sin(q)*radius,y-cos(q)*radius,height)
 fwd=(sin(q)*cos(r),cos(q)*cos(r),-sin(r))
 spin=y/.349 if spin is None else spin
 return render(fwd,cam,[0,0,1],hfov or degrees(2*atan(max(.299,.63*w/h))),(x,y,cos(b),sin(b)),(cos(spin),sin(spin),brake,turn))
if __name__=='__main__':
 t0=time.time()
 if sys.argv[2]=='env':
  assert w==h==256, 'Atlas requires 256x256 capture faces'
  # Each row is a full equirectangular panorama at a different road station.
  # Pad the longitude wrap by one 16px block at each end, and replicate polar
  # rows, so the four coarsest sampled mip levels do not bleed between views.
  A=(((np.arange(4*w)+.5-16)/(4*w-32))*(2*pi)-pi)[None,:]
  elev=(pi/2-pi*np.clip((np.arange(h*2)+.5-16)/(h*2-32),0.,1.))[:,None]
  D=np.stack(np.broadcast_arrays(np.sin(A)*np.cos(elev),np.cos(A)*np.cos(elev),np.sin(elev)),axis=-1)
  atlas=np.empty((10*h,4*w,3),dtype='u1')
  for i,y in enumerate(np.linspace(0.,275.,5)):
   d=np.array([22*(1-cos(y/73))+1.8,y,1.27])
   out=atlas[i*2*h:(i+1)*2*h]
   for front in np.vstack((np.eye(3),-np.eye(3))):
    U0=[0,0,1] if front[2]==0 else [0,1,0]
    data=np.array(render(front,d,U0,90,(900,900,1,0),(1,0,0,0),True))[:,:,:3]
    t=D@front;mask=t>=np.abs(D).max(axis=2)
    directions=D[mask]/t[mask,None];axis=np.cross(front,U0)
    u=np.clip((w*.5*(1+directions@axis)).astype(int),0,w-1)
    v=np.clip((h*.5*(1-directions@U0)).astype(int),0,h-1)
    out[mask]=data[v,u]
  Image.fromarray(atlas).save('reflection.png')
 else:
  for i,s in enumerate(sys.argv[2:]):
   a=list(map(float,s.split(',')))
   frame(*a).save('tmp%d.png'%i)
 print('seconds',time.time()-t0)
