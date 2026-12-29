#version 300 es
precision highp float;
layout(location=0) in vec3 xyz;
layout(location=1) in vec3 normal;
layout(location=2) in vec3 color;
layout(location=3) in float kind;
layout(location=4) in vec2 uv;
uniform vec4 eye, forwardV, rightV, upV, car, state;
out vec3 P,N,C; out vec2 T; flat out int K;
vec2 rot(vec2 p,vec2 cs){return vec2(dot(p,cs),dot(p,vec2(-cs.y,cs.x)));}
void main(){
 P=xyz; N=normal; C=color; T=uv; K=int(kind+0.5);
 if(K==30){
  P=forwardV.xyz+rightV.xyz*xyz.x*rightV.w+upV.xyz*xyz.y*upV.w;
  gl_Position=vec4(xyz.xy,1.,1.);
 }else{
  if(K<20||K>=100){
   if(K>=100){
    K-=100;
    vec2 axle=vec2(sign(P.y)*1.481,.349);
    P.yz=rot(P.yz-axle,state.xy)+axle;
    N.yz=rot(N.yz,state.xy);
   }
   P.xy=rot(P.xy,car.zw)+car.xy;
   N.xy=rot(N.xy,car.zw);
  }
  vec3 d=P-eye.xyz;
  float w=dot(d,forwardV.xyz);
  gl_Position=vec4(dot(d,rightV.xyz)/rightV.w,dot(d,upV.xyz)/upV.w,1.0007*w-.640224,w);
 }
}
