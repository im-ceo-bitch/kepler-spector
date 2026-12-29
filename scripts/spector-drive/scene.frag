#version 300 es
precision highp float;
precision highp int;
uniform vec4 eye,forwardV,rightV,upV,car,state;
uniform highp sampler2D field, shade, logo, signTex, env, stone;
in vec3 P,N,C; in vec2 T; flat in int K;
out vec4 outColor;
const vec3 light=vec3(-.78760,.25316,.56257);
const vec3 air=vec3(1.02,.802,.607);
float sat(float a){return clamp(a,0.,1.);}
float sq(float a){return a*a;}
float rect(vec2 p,vec2 size,float corner){
 vec2 q=abs(p)-size+corner;
 return min(max(q.x,q.y),0.)+length(max(q,vec2(0.)))-corner;
}
float drop(vec2 p,float z){
 vec2 s=textureLod(shade,p/vec2(2048.,4096.),0.).rg;
 return smoothstep(.0,.13,dot(s,vec2(.99609375,255.))-8.-z);
}
float shadow(vec3 pos,float bias){
 vec2 p=(pos.xy+vec2(1.40,-.45)*pos.z+vec2(60.,48.))*10.;
 if(min(p.x,p.y)<2.||p.x>2046.||p.y>4094.)return 1.;
 p-=.5;
 vec2 i=floor(p)+.5;vec2 t=fract(p);
 float z=pos.z+bias;
 return 1.-mix(mix(drop(i,z),drop(i+vec2(1.,0.),z),t.x),mix(drop(i+vec2(0.,1.),z),drop(i+1.,z),t.x),t.y);
}
vec3 sky(vec3 d){
 float sun=max(0.,dot(d,light));
 float h=max(0.,d.z);
 vec3 s=mix(air,vec3(.29,.611,.827),1.-exp(-h*4.95));
 s=mix(s,vec3(.084,.324,.605),smoothstep(.18,1.,h));
 vec2 st=d.xy/(h+.018)*vec2(.064,.088);
 float wisps=textureLod(field,st,1.8).b*.64+textureLod(field,st*vec2(1.55,2.52),1.).b*.36;
 s=mix(s,vec3(1.,.93,.818),.71*smoothstep(.479,.854,wisps)*smoothstep(.055,.21,h));
 s+=vec3(1.,.763,.47)*(.52*pow(sun,5.)+1.45*pow(sun,34.)+8.*pow(sun,900.));
 return s;
}
vec3 envMap(vec3 r,float level,float station){
 // 5 route probes in a 1024 x 2560 atlas, with 16-pixel gutters up to mip 4.
 vec2 uv=vec2(atan(r.x,r.y)*.159154943+.5,acos(clamp(r.z,-1.,1.))*.318309886);
 float indexF=sat(station/275.)*4.;
 float row=min(3.,floor(indexF));
 uv=(uv*vec2(992.,480.)+vec2(16.,16.+512.*row))/vec2(1024.,2560.);
 vec3 lo=textureLod(env,uv,level).rgb;
 vec3 hi=textureLod(env,uv+vec2(0.,.2),level).rgb;
 return mix(lo,hi,indexF-row);
}
vec3 grade(vec3 c){
 c=max(vec3(0.),c);
 vec3 y=max(c-.83,vec3(0.));
 c=min(c,vec3(.83))+.17*(1.-exp(-y*5.88235));
 c=c*1.078-vec3(.039,.034,.025);
 return c;
}
void main(){
 if(K==30){outColor=vec4(grade(sky(normalize(P))),1.);return;}
 vec3 n=normalize(N);vec3 v=normalize(eye.xyz-P);float dist=length(eye.xyz-P);
 vec3 r=reflect(-v,n);
 float nv=sat(dot(n,v)), nl=dot(n,light);
 float shadeSun=shadow(P,K<20?.06:(K==23||K==24?.025:.205));
 float lit=max(nl,0.)*shadeSun;
 float glint=sat(dot(light,r));
 vec3 albedo=C;vec3 c=vec3(0.);
 if(K>=20){
  vec3 add=vec3(0.);
  if(K==20){
   vec2 st=vec2(P.x*.83+P.y*.61,P.z);
   float warp=textureLod(field,P.xy*.019,1.).b*.75+textureLod(field,st*.04,1.).b*.21;
   vec4 band=texture(field,vec2(st.x*.014,(st.y+warp+.025*P.x)*.47));
   vec3 w=pow(abs(n),vec3(3.));w/=dot(w,vec3(1.));
   vec2 warped=vec2(.031*warp,.067*warp);
   vec2 f=vec2(.075,.092);
   vec4 dx=texture(stone,P.yz*f+warped);
   vec4 dy=texture(stone,P.xz*f+warped);
   vec4 dz=texture(stone,P.xy*f+warped);
   vec4 rock=dx*w.x+dy*w.y+dz*w.z;
   vec3 relief=vec3(0.,dx.rg-.5)*w.x+vec3(dy.r-.5,0.,dy.g-.5)*w.y+vec3(dz.rg-.5,0.)*w.z;
   vec4 detail=texture(stone,vec2(.044*(P.x-P.y),.054*P.z)+warped);
   float occl=smoothstep(.19,.47,rock.b);
   float weather=texture(field,st*vec2(.071,.017)).b;
   float fleck=texture(field,st*.39).g-.5;
   vec3 rough=normalize(n+relief*1.54+vec3(detail.rg-.5,band.b-.5)*.5);
   lit=shadeSun*(.14*max(0.,nl)+.86*max(0.,dot(rough,light)));
   albedo*=1.+.92*(rock.b-.5)+.61*(detail.b-.5)+.21*(band.b-.5)+.18*(band.g-.5)+.27*fleck+.39*(weather-.5);
   albedo*=.89+.11*occl;
   albedo+=vec3(.107,.051,-.027)*(warp-.5);
   albedo*=vec3(1.,.97,.944);
  }else if(K==21){
   lit=(abs(nl)*.65+.24)*shadeSun;
   add=vec3(.126,.083,.012)*shadeSun*max(0.,-nl);
  }else if(K==22){
   albedo*=.94+.12*texture(field,vec2(P.x+P.y,P.z)*.34).g;
  }else if(K==25){
   albedo=texture(signTex,T).rgb;
  }else if(K==24){
   vec4 grains=texture(field,P.xy*.52);
   vec4 beds=texture(field,P.xy*.027);
   vec4 pebble=texture(stone,P.xy*.224);
   albedo*=.93+.19*pebble.a+.38*(pebble.b-.5)+.14*(pebble.g-.5);
   float wind=sin(40.*P.x+16.*P.y+10.*beds.b+4.*grains.b);
   albedo*=1.+.21*(beds.b-.5)+.091*(grains.b-.5)+.23*(grains.g-.5)+.15*(grains.r-.5)+wind*.017*sat(1.-dist*.05);
   albedo=mix(albedo,vec3(.478,.304,.205),.50*smoothstep(.736,.926,grains.a));
   albedo*=.72+.28*smoothstep(8.25,9.37,T.x);
  }else if(K==23){
   vec4 grain=texture(field,T*.355);
   vec4 patches=texture(field,T*vec2(.076,.039));
   float fine=texture(field,T*vec2(.50,.026)).a;
   float dust=smoothstep(6.77,8.59,abs(T.x)+.53*(patches.b-.5)+.25*(grain.b-.5));
   float wear=abs(abs(fract(T.x/3.6)*3.6-1.8)-.85);
   float tyre=1.-smoothstep(.06,.57,wear+.073*(patches.b-.5));
   float mottling=.145*(grain.r-.5)+.098*(grain.g-.5)+.034*(grain.a-.5)+.061*(patches.b-.5)+.03*(fine-.5);
   albedo+=.118*(texture(stone,T*.24).a-.45)+.96*mottling-.032*tyre+.015*abs(T.x)/8.;
   albedo=mix(albedo,vec3(.73,.549,.39)+mottling,dust*.91);
   float u=abs(T.x)+.019*(grain.a-.5);
   float aa=min(.32,max(.004,fwidth(u)*.65));
   float dr=abs(u-floor(u/3.6+.5)*3.6);
   float dash=(1.-smoothstep(.062-aa,.062+aa,dr))*(1.-smoothstep(1.55,1.65,abs(fract((T.y-2.)/9.)-.5)*9.))*step(u,6.);
   float edge=1.-smoothstep(.079-aa,.079+aa,abs(u-7.2));
   vec3 line=mix(vec3(.875,.86,.815),vec3(.99,.687,.167),edge);
   albedo=mix(albedo,line+mottling,max(dash,edge)*(.76+.21*grain.b)*smoothstep(.095,.31,grain.g));
   vec2 dp=P.xy-car.xy;
   vec2 q=vec2(dot(dp,vec2(car.z,-car.w)),dot(dp,car.wz));
   vec2 offset=vec2(dot(vec2(1.4,-.45),vec2(car.z,-car.w)),dot(vec2(1.4,-.45),car.wz));
   float a=rect(q-offset*.67,vec2(1.37,2.38),.52);
   float b=rect(q-offset*1.19+vec2(0.,.23),vec2(1.07,1.69),.47);
   float oc=rect(q,vec2(.9,2.09),.4);
   float contact=length((abs(q)-vec2(.828,1.481))*vec2(1.,.78));
   float ao=(.43+.57*smoothstep(-.18,.48,oc))*(.35+.65*smoothstep(.04,.32,contact));
   lit*=smoothstep(-.074,.075,min(a,b));
   albedo*=ao;
   add=vec3(.073,.087,.099)*pow(1.-nv,4.)+vec3(.15,.092,.049)*pow(glint,9.)*lit;
   add+=vec3(.065,.003,.001)*state.z*exp(-sq((abs(q.x)-.72)*3.)-sq((q.y+2.47)*1.9));
  }
  float dome=.88+.12*n.z;
  c=albedo*(vec3(.502,.557,.633)*dome+vec3(.78,.637,.456)*lit)+add;
  if(K==25)c=albedo*(.79+.16*shadeSun);
 }else{
  float rim=pow(1.-nv,4.);
  float ao=.56+.44*smoothstep(-.14,.59,P.z);
  float soft=sat(n.z*.5+.5);
  
  vec3 reflected=envMap(r,K==1||K==11?3.15:1.38,car.y);
  reflected=mix(reflected,vec3(dot(reflected,vec3(.222,.66,.118))),.576);
  vec3 lighting=vec3(.455,.461,.49)+vec3(.235,.232,.235)*soft+vec3(.417,.369,.286)*lit;
  c=albedo*lighting*ao;
  if(K==1||K==11){
   float ink=K==11?texture(logo,T,-.65).a:0.;
   c=mix(albedo,vec3(.04,.043,.046),ink)*lighting*ao;
   c+=vec3(.052,.024,.009)*(1.-soft);
   c+=((reflected-.39)*(.242+.32*rim)+.025)*(.98-.85*ink);
   c+=vec3(1.,.864,.68)*shadeSun*(.63*pow(glint,77.)+1.1*pow(glint,490.));
  }else if(K==2){
   vec2 local=vec2(dot(P.xy-car.xy,vec2(car.z,-car.w)),dot(P.xy-car.xy,car.wz));
   float back=smoothstep(.48,.8,-local.y)*smoothstep(.18,.62,n.z);
   float tint=smoothstep(.99,1.42,P.z);
   float fresnel=.49+.92*rim+.18*abs(n.z);
   c=vec3(.015,.024,.027)+reflected*vec3(.439,.451,.47)*fresnel;
   float skyGlare=tint*sat(n.z);
   c+=skyGlare*vec3(.09,.094,.102);
   c+=.059*smoothstep(.38,.74,textureLod(field,r.xy*.38,2.).b)*skyGlare;
   // Two soft headrest silhouettes, projected inside the rear glass.
   float depth=(-1.01-local.y)/max(.18,-dot(v.xy,car.wz));
   vec2 seat=vec2(local.x-depth*dot(v.xy,vec2(car.z,-car.w)),P.z-depth*v.z);
   float mask=1.-smoothstep(-.021,.026,rect(vec2(abs(seat.x)-.426,seat.y-1.01),vec2(.139,.102),.071));
   c-=vec3(.027,.030,.032)*max(mask,.68*(1.-smoothstep(.88,.965,seat.y)))*back*(1.-rim);
   c+=shadeSun*vec3(1.,.87,.64)*pow(glint,350.)*1.55;
  }else if(K==3){
   float wheels=1.-smoothstep(.65,.73,P.z);
   float cut=smoothstep(.33,.64,albedo.r)*wheels;
   c=(reflected*1.24+.124)*albedo*1.24+.95*pow(glint,120.)*shadeSun;
   c+=cut*(.14+.155*lit+.072*soft)*vec3(1.,.966,.89);
  }else if(K==4){
   c=albedo*(.68+.46*soft+.44*lit)+.045*rim;
  }else if(K>=5&&K<=10){
   c=albedo*lighting*.64+reflected*(.11+.21*rim);
   if(K==5)c+=vec3(.378,.005,.001)*state.z;
   if(K==6)c+=vec3(1.11,.037,.018)+vec3(.82,.18,.127)*state.z;
   if(K==7)c+=vec3(1.97,.147,.078)*state.z;
   if((K==8&&state.w<-.5)||(K==9&&state.w>.5)||abs(state.w)>1.5&&(K==8||K==9))c+=vec3(2.,.771,.057);
   if(K==10)c+=vec3(.86,.92,1.);
  }
 }
 float haze=1.-exp(-.00269*max(0.,dist-10.)*(1.+.38*exp(-max(P.z,0.)*.09)));
 c=mix(c,mix(vec3(.884,.733,.671),air,sat(dot(-v,light))),haze);
 outColor=vec4(grade(c),1.);
}
