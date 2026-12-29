#version 300 es
precision highp float;
layout(location=0) in vec3 xyz;
layout(location=1) in vec3 normal;
layout(location=2) in vec3 color;
layout(location=3) in float kind;
layout(location=4) in vec2 uv;
uniform vec4 eye, forwardV, rightV, upV, car, state, chassis;
out vec3 P,N,C; out vec2 T; flat out int K;
vec2 rot(vec2 p,vec2 cs){return vec2(dot(p,cs),dot(p,vec2(-cs.y,cs.x)));}
void main(){
 P=xyz; N=normal; C=color; T=uv; K=int(kind+0.5);
 if(K==30){
  P=forwardV.xyz+rightV.xyz*xyz.x*rightV.w+upV.xyz*xyz.y*upV.w;
  gl_Position=vec4(xyz.xy,1.,1.);
 }else{
  if(K<20||K>=100){
   // The four hubs in car.py use a 231 x 416 x 98 pixel datum and 3.56 mm/px.
   // In the original mesh the fixed calipers use body material zero. Separate
   // their tight local bounds so each steers with its hub but never spins.
   vec3 geometry=eye.w<.5?vec3(.82236,1.48096,.34888):
           (eye.w<1.5?vec3(.75955,1.3875,.331):
           (eye.w<2.5?vec3(.801799,1.432468,.32932):vec3(.799988,1.341858,.3830975)));
   vec3 hub=vec3(sign(P.x),sign(P.y),1.)*geometry;
   bool caliper=eye.w<.5 && K==0 && abs(abs(P.x)-.87932)<.030 &&
      abs(P.y-hub.y+.19224)<.050 && abs(P.z-.38448)<.100;
   if(K>=100||caliper){
    P-=hub;
    if(K>=200){ K-=200; }else if(K>=100){
     K-=100;
     P.yz=rot(P.yz,state.xy);
     N.yz=rot(N.yz,state.xy);
    }
    if(hub.y>0.){
     // Ackermann: both front wheels turn around the same point on the
     // extended rear axle. Use the centre angle without dividing by tan(0).
     float s=sin(chassis.x);
     vec2 steer=normalize(vec2(cos(chassis.x)-s*hub.x/(2.*geometry.y),s));
     P.xy=rot(P.xy,steer);
     N.xy=rot(N.xy,steer);
    }
    P+=hub;
   }else{
    // Travel at each corner stays inside the 57 mm gap above the tread.
    // Rotation of the sprung body is rigid and does not move the hubs.
    float travel=eye.w<.5?.042:(eye.w<1.5?.023:(eye.w<2.5?.012:.032));
   vec2 tilt=chassis.yz*(travel/max(travel,dot(abs(chassis.yz),vec2(1.481,.95))));
    vec2 pitchCS=normalize(vec2(1.,-tilt.x));
    vec2 rollCS=normalize(vec2(1.,tilt.y));
    P.z-=.47;
    P.yz=rot(P.yz,pitchCS);
    P.xz=rot(P.xz,rollCS);
    P.z+=.47;
    N.yz=rot(N.yz,pitchCS);
    N.xz=rot(N.xz,rollCS);
   }
   P.xy=rot(P.xy,car.zw)+car.xy;
   N.xy=rot(N.xy,car.zw);
  }
  vec3 d=P-eye.xyz;
  float w=dot(d,forwardV.xyz);
  gl_Position=vec4(dot(d,rightV.xyz)/rightV.w,dot(d,upV.xyz)/upV.w,1.0007*w-.640224,w);
 }
}
