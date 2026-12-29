#version 300 es
precision highp float;
precision highp int;
uniform vec4 eye,forwardV,rightV,upV,car,state,chassis;
uniform vec4 actorShadow[24];
uniform highp sampler2D field, shade, logo, signTex, env, stone;
in vec3 P,N,C; in vec2 T; flat in int K;
out vec4 outColor;
const vec3 light=vec3(-.78760,.25316,.56257);
const vec3 air=vec3(1.018,.871,.733);
vec2 unlean(vec2 p,vec2 cs){return vec2(dot(p,cs),dot(p,vec2(-cs.y,cs.x)));}
float sat(float a){return clamp(a,0.,1.);}
float sq(float a){return a*a;}
float rect(vec2 p,vec2 size,float corner){
 vec2 q=abs(p)-size+corner;
 return min(max(q.x,q.y),0.)+length(max(q,vec2(0.)))-corner;
}
float drop(vec2 p,float z){
 // Unwrap each neighbour individually so filtering crosses the strip seam.
 p.x+=512.*floor(p.y/8192.);
 p.y=fract(p.y/8192.)*8192.;
 float height=textureLod(shade,p/vec2(1024.,8192.),0.).r*40.8;
 // Zero means no blocker, including ground below the road datum.
 return step(.081,height)*smoothstep(.0,.23,height-z);
}
float shadow(vec3 pos,float bias,bool nearField){
 vec2 p=(pos.xy+vec2(1.40,-.45)*pos.z+vec2(48.,124.))*4.;
 float weight=smoothstep(2.,40.,min(p.x,512.-p.x));
 if(weight<=0.||p.y<2.||p.y>16382.)return 1.;
 // A separable quadratic B-spline crosses texel centres continuously.
 // 9 comparisons for nearby surfaces rather than 5 bilinear PCF kernels.
 if(nearField){
  vec2 center=floor(p)+.5;
  vec2 delta=p-center;
  vec2 lo=.5*(.5-delta)*(.5-delta),mid=.75-delta*delta,hi=.5*(.5+delta)*(.5+delta);
  vec3 wx=vec3(lo.x,mid.x,hi.x);
  float levelZ=pos.z+bias;
  vec2 u=vec2(1.,0.),v=vec2(0.,1.);
  float a=dot(wx,vec3(drop(center-u-v,levelZ),drop(center-v,levelZ),drop(center+u-v,levelZ)));
  float b=dot(wx,vec3(drop(center-u,levelZ),drop(center,levelZ),drop(center+u,levelZ)));
  float c=dot(wx,vec3(drop(center-u+v,levelZ),drop(center+v,levelZ),drop(center+u+v,levelZ)));
  return 1.-weight*dot(vec3(a,b,c),vec3(lo.y,mid.y,hi.y));
 }
 p-=.5;
 vec2 i=floor(p)+.5;vec2 t=fract(p);
 float z=pos.z+bias;
 return 1.-weight*mix(mix(drop(i,z),drop(i+vec2(1.,0.),z),t.x),mix(drop(i+vec2(0.,1.),z),drop(i+1.,z),t.x),t.y);
}
vec3 sky(vec3 d){
 float sun=max(0.,dot(d,light));
 float h=max(0.,d.z);
 // A dusty horizon, desaturated overhead blue and long wisps on a
 // separate high layer. Fixed world directions keep the sky off the lens.
 vec3 s=mix(air,vec3(.322,.632,.856),1.-exp(-h*6.1));
 s=mix(s,vec3(.171,.388,.605),smoothstep(.17,.96,h));
 vec2 st=(d.xy+vec2(.18,-.04))/(h+.029)*vec2(.092,.136);
 float wind=textureLod(field,st*.37,1.6).b;
 st+=vec2(-.09,.11)*wind;
 vec4 veil=textureLod(field,st,1.5);
 vec4 wisps=textureLod(field,st*vec2(1.49,2.87),.9);
 float cover=.53*veil.b+.31*wisps.b+.16*wind+.048*(veil.a-.5);
 s=mix(s,vec3(1.,.963,.92),.63*smoothstep(.47,.795,cover)*smoothstep(.037,.225,h));
 s+=vec3(1.,.82,.591)*(.32*pow(sun,4.)+1.18*pow(sun,31.)+6.*pow(sun,920.));
 return s;
}
vec2 sphereUV(vec3 r,float row){
 vec2 uv=vec2(atan(r.x,r.y)*.159154943+.5,acos(clamp(r.z,-1.,1.))*.318309886);
 return (uv*vec2(496.,240.)+vec2(8.,8.+256.*row))/vec2(512.,4096.);
}
vec3 envMap(vec3 r,float level,vec3 point,vec2 origin){
 // Probe RGB is scene light, A is inverse range. Correct parallax for the
 // panel position, lane and a small longitudinal neighbourhood. Limit the
 // offset on nearby pavement, where a single sample could otherwise invert.
 float indexF=sat(origin.y/3600.)*15.;
 float row=min(14.,floor(indexF));
 vec2 uv=sphereUV(r,row);
 float z0=textureLod(env,uv,2.6).a;
 float z1=textureLod(env,uv+vec2(0.,.0625),2.6).a;
 float lane=17.*(1.-cos(origin.y/105.))+16.*sin(origin.y/194.)-5.*sin(origin.y/78.)+3.6;
 vec3 offset=vec3(point.x-lane,point.y-origin.y,point.z-1.27);
 vec3 tangent=vec3((17./105.)*sin(origin.y/105.)+(16./194.)*cos(origin.y/194.)-(5./78.)*cos(origin.y/78.),1.,0.);
 vec3 d0=offset+tangent*min(6.,(indexF-row)*240.);
 vec3 d1=offset+tangent*max(-6.,(indexF-row-1.)*240.);
 vec3 r0=normalize(r+d0*(z0/(1.2+z0*length(d0)*1.37)));
 vec3 r1=normalize(r+d1*(z1/(1.2+z1*length(d1)*1.37)));
 vec3 lo=textureLod(env,sphereUV(r0,row),level).rgb;
 vec3 hi=textureLod(env,sphereUV(r1,row+1.),level).rgb;
 float w=indexF-row;
 return mix(lo,hi,w*w*(3.-2.*w))*1.25;
}
vec3 grade(vec3 c){
 // Preserve warm paint and structure in white roofs without hard clipping.
 c=max(c,vec3(0.));
 vec3 y=max(c-.748,vec3(0.));
 c=min(c,vec3(.748))+.252*(1.-exp(-y*3.96825));
 c=c*1.051-vec3(.021,.020,.018);
 float lum=dot(c,vec3(.24,.68,.08));
 c=mix(c,vec3(lum),.046+.094*smoothstep(.59,.98,lum));
 return c;
}
void main(){
 bool traffic=forwardV.w>.5;
 bool probe=chassis.w<-.5;
 if(K==30){
  vec3 domeColor=sky(normalize(P));
  outColor=probe?vec4(domeColor*.8,0.):vec4(grade(domeColor),1.);return;}
 vec3 n=normalize(N);vec3 v=normalize(eye.xyz-P);float dist=length(eye.xyz-P);
 vec3 r=reflect(-v,n);
 float nv=sat(dot(n,v)), nl=dot(n,light);
 bool closeFilter=dist<37.&&nl>0.&&(K<20||K==22||K==23);
 float shadeSun=shadow(P,K<20?.072:(K==23||K==24?.031:.196),closeFilter);
 float lit=max(nl,0.)*shadeSun;
 float glint=sat(dot(light,r));
 float opacity=1.;
 vec3 lamp=eye.w<.5?vec3(.645,2.177,.711):
   (eye.w<1.5?vec3(.66,2.093,.71):(eye.w<2.5?vec3(.66,2.04,.65):vec3(.52,2.001,.892)));
 float travel=eye.w<.5?.042:(eye.w<1.5?.023:(eye.w<2.5?.012:.032));
   vec2 leanScale=chassis.yz*(travel/max(travel,dot(abs(chassis.yz),vec2(1.481,.95))));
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
   float occl=smoothstep(.19,.56,rock.b);
   float weather=texture(field,st*vec2(.071,.017)).b;
   float fleck=texture(field,st*.39).g-.5;
   vec3 rough=normalize(n+relief*1.54+vec3(detail.rg-.5,band.b-.5)*.5);
   lit=shadeSun*(.14*max(0.,nl)+.86*max(0.,dot(rough,light)));
   albedo*=1.+.92*(rock.b-.5)+.61*(detail.b-.5)+.21*(band.b-.5)+.18*(band.g-.5)+.27*fleck+.39*(weather-.5);
   albedo*=.82+.18*occl;
   albedo+=vec3(.078,.048,-.012)*(warp-.5);
   // Fine wind erosion down the pillars, intersecting horizontal ledges.
   vec2 wall=vec2(.77*P.x+.68*P.y,P.z);
   vec4 pores=texture(stone,wall*vec2(.215,.169));
   float flute=texture(field,wall*vec2(.138,.009)+.019*rock.rg).b;
   float groove=smoothstep(.535,.86,flute)*smoothstep(.38,.7,pores.a);
   float strata=sin(7.2*P.z+P.y*.114+P.x*.157+1.41*weather+1.09*fleck);
   // Long vertical joints intersect fractured bedding. Keep the undercut
   // cool and the thinner, sun-facing lips warm in reflected desert light.
   float erosion=sat(.9-.96*abs(n.z));
   float seam=smoothstep(.38,.66,1.-detail.b+.29*(flute-.5))*erosion;
   float ledge=(1.-smoothstep(.23,.50,pores.b))*erosion;
   albedo*=1.-.34*ledge-.073*seam;
   lit*=.95+.178*(pores.g-.42)-.238*ledge;
   albedo=mix(albedo,vec3(.663,.472,.329),.41*(1.-smoothstep(-.22,.69,P.z+.71*(weather-.5))));
   albedo*=1.+.45*(pores.b-.50)+.18*(pores.a-.48)-.32*groove+.033*strata;
   albedo*=vec3(1.032,1.012,.959);
   // Fine sandstone strata break across weathered faces.
   float bedding=texture(field,vec2(.0068*st.x,.143*(st.y+1.79*warp+.030*P.y))).a;
   float patina=smoothstep(.41,.66,weather)*smoothstep(.43,.66,detail.b);
   albedo*=mix(vec3(.988,.988,1.),vec3(.84,.83,.88),patina)*(1.+.17*(bedding-.50));
   add+=albedo*vec3(.135,.061,.022)*sat(.54-n.z*.58)*(1.-lit);
   add+=vec3(.025,.027,.038)*erosion*sat(.55+.81*rough.z)*occl;
  }else if(K==21){
   lit=(abs(nl)*.72+.23)*shadeSun;
   albedo*=vec3(.90,1.12,.93);
   add=vec3(.126,.083,.012)*shadeSun*max(0.,-nl);
  }else if(K==22){
   // Sand and straw plaster, worn off on the exposed brickwork. Avoid
   // tinting neutral steel guardrails and the painted roadside posts.
   vec2 wallST=vec2(P.x+P.y,P.z);
   float clay=smoothstep(.012,.13,albedo.r-albedo.b);
   vec4 chalk=texture(field,wallST*vec2(.112,.17));
   vec4 surface=texture(stone,wallST*vec2(.29,.26));
   float runoff=texture(field,wallST*vec2(.152,.018)).b-.5;
   float pock=1.-smoothstep(.335,.521,surface.b);
   float rubbed=.505*(surface.a-.5)+.40*(chalk.g-.5)+.39*(chalk.b-.5)+.37*runoff-.18*pock;
   // The packed courses break up at patched areas and at grazing angles.
   float course=wallST.y*3.75+.13*chalk.b+.096*surface.a+.014*wallST.x;
   float joint=(1.-smoothstep(.012,.11,abs(fract(course)-.5)))*(1.-smoothstep(.13,.45,fwidth(course)));
   albedo*=1.+clay*(.83*rubbed-.142*joint*smoothstep(.24,.66,runoff+.53))+.105*(chalk.a-.5);
   albedo*=.73+.27*smoothstep(-.04,.32,P.z);
   add+=vec3(.061,.057,.051)*(1.-clay)*pow(glint,28.)*shadeSun;
  }else if(K==25){
   albedo=texture(signTex,T).rgb;
  }else if(K==24){
   vec4 grains=texture(field,P.xy*.52);
   vec4 beds=texture(field,P.xy*.027);
   vec4 pebble=texture(stone,P.xy*.224);
   albedo*=.93+.19*pebble.a+.38*(pebble.b-.5)+.14*(pebble.g-.5);
   float ripple=31.*P.x+13.*P.y+24.*beds.b+3.4*grains.b;
   float wind=sin(ripple)*(1.-smoothstep(1.6,3.1,fwidth(ripple)));
   float grit=smoothstep(.49,.76,pebble.a+.31*(beds.b-.5));
   lit=shadeSun*sat(nl+.067*wind+.48*(pebble.g-.5)*grit);
   albedo*=vec3(.964,.937,.939)*(1.-.128*grit);
   // Desert floor falls into cooler hollows behind isolated knolls.
   float hollow=sat((-P.z-.07)*1.6)*smoothstep(9.,16.,T.x);
   albedo*=1.-.205*hollow;
   albedo*=1.+.21*(beds.b-.5)+.091*(grains.b-.5)+.23*(grains.g-.5)+.15*(grains.r-.5)+wind*.017*sat(1.-dist*.05);
   albedo=mix(albedo,vec3(.478,.304,.205),.50*smoothstep(.736,.926,grains.a));
   albedo*=.72+.28*smoothstep(8.25,9.37,T.x);
   float flank=smoothstep(9.,20.,T.x);
   albedo*=1.+.075*flank*sin(P.x*.71+P.y*.35+8.*beds.b);
   albedo*=1.-.33*flank*smoothstep(.50,.83,pebble.a+.44*(beds.b-.5));
  }else if(K==23){
   vec4 grain=texture(field,T*.355);
   vec4 patches=texture(field,T*vec2(.076,.039));
   vec4 streak=texture(field,T*vec2(.176,.0068));
   float fine=streak.a;
   float dust=smoothstep(6.63,8.31,abs(T.x)+.69*(patches.b-.5)+.29*(grain.b-.5)+.32*(fine-.5));
   float wear=abs(abs(fract(T.x/3.6)*3.6-1.8)-.85);
   float tyre=1.-smoothstep(.06,.57,wear+.073*(patches.b-.5));
   float mottling=.13*(grain.r-.5)+.115*(grain.g-.5)+.037*(grain.a-.5)+.045*(patches.b-.5)+.062*(fine-.5);
   vec4 aggregate=texture(stone,T*vec2(.125,.157));
   float repairs=texture(field,T*vec2(.051,.013)).b;
   // Different scales for asphalt aggregate, longitudinal sealant,
   // polished wheel tracks and the moisture-darkened repair seams.
   float cracks=(1.-smoothstep(.22,.405,aggregate.b))*(1.-smoothstep(.45,.61,repairs));
   vec4 grit=texture(field,T*vec2(.19,.109));
   float chip=.161*(grit.r-.5)+.086*(grit.g-.5)+.065*(grit.a-.5);
   float paving=abs(fract((T.x+.041*streak.b+.013*patches.b)/3.6)-.5);
   float ribbon=(1.-smoothstep(.002,.012,paving))*(1.-smoothstep(.12,.36,fwidth(T.x)));
   float worn=tyre*(.63+.72*streak.b);
   albedo+=chip+.096*(aggregate.a-.45)+.84*mottling-.035*worn+.008*abs(T.x)/8.-.086*cracks;
   albedo+=.024*(repairs-.5)-.043*ribbon*smoothstep(.32,.66,repairs);
   albedo*=vec3(1.082,1.074,1.038);
   albedo=mix(albedo,vec3(.669,.498,.347)+mottling+.29*(grit.b-.5),dust*.86);
   float u=abs(T.x)+.019*(grain.a-.5);
   float aa=min(.32,max(.004,fwidth(u)*.65));
   float dr=abs(u-3.6);
   float da=clamp(.5*fwidth(T.y),.031,2.95);
   float dash=(1.-smoothstep(.062-aa,.062+aa,dr))*(1.-smoothstep(1.60-da,1.60+da,abs(fract((T.y-2.)/9.)-.5)*9.))*step(u,6.);
   float edge=1.-smoothstep(.079-aa,.079+aa,abs(u-7.2));
   // Broken white lane lines, a solid double amber centre and edge paint.
   float median=1.-smoothstep(.065-aa,.065+aa,abs(u-.145));
   edge=max(edge,median);
   vec3 line=mix(vec3(.937,.925,.903),vec3(.99,.706,.226),edge);
   float painted=max(dash,edge)*(.73+.19*grain.b)*smoothstep(.097,.315,grain.g);
   albedo=mix(albedo,line+.96*mottling+chip,painted*(1.-.49*cracks));
   vec2 dp=P.xy-car.xy;
   vec2 q=vec2(dot(dp,vec2(car.z,-car.w)),dot(dp,car.wz));
   vec2 offset=vec2(dot(vec2(1.4,-.45),vec2(car.z,-car.w)),dot(vec2(1.4,-.45),car.wz));
   // Keep the tyre shadows on the road as the body leans. Approximate
   // the projected shift of the body and canopy along the light direction.
   vec2 tilt=leanScale;
   vec2 lean=vec2(tilt.y,-tilt.x);
   vec2 shadowPoint=q+offset*dot(lean,clamp(q-offset,-vec2(.93,2.22),vec2(.93,2.22)));
   float a=rect(shadowPoint-offset*.67-lean*.2,vec2(1.37,eye.w>2.5?2.13:2.38),.52);
   float b=rect(shadowPoint-offset*(eye.w>2.5?1.43:1.19)-lean*.72+vec2(0.,.23),vec2(1.07,1.69),.47);
   float oc=rect(q,vec2(.9,2.09),.4);
   vec2 tracks=eye.w<.5?vec2(.82236,1.48096):(eye.w<1.5?vec2(.75955,1.3875):
               (eye.w<2.5?vec2(.801799,1.432468):vec2(.799988,1.341858)));
   vec2 pad=abs(q)-tracks;
   float contact=length(pad*vec2(1.,.78));
   float ao=(.25+.75*smoothstep(-.21,.53,oc))*(.10+.90*smoothstep(.081,.39,contact));
   lit*=smoothstep(-.10,.119,min(a,b));
   albedo*=ao;
   // The CPU supplies only visible nearby cars. Coarse Y test before
   // evaluating oriented tyre contact and sun-projected cabin footprints.
   for(int j=0;j<24;j++){
    if(float(j)>=-forwardV.w)break;
    vec4 actor=actorShadow[j];
    vec2 delta=P.xy-actor.xy;
    if(abs(delta.y)>5.||abs(delta.x)>5.)continue;
    vec2 side=vec2(actor.z,-actor.w);
    vec2 localPoint=vec2(dot(delta,side),dot(delta,actor.wz));
    vec2 shifted=delta-vec2(1.4,-.45)*.78;
    vec2 foot=vec2(dot(shifted,side),dot(shifted,actor.wz));
    vec2 ray=vec2(dot(vec2(1.4,-.45),side),dot(vec2(1.4,-.45),actor.wz));
    float shape=min(rect(foot,vec2(1.12,2.22),.49),rect(foot-ray*.5,vec2(1.,1.61),.46));
    float close=rect(localPoint,vec2(.92,2.14),.4);
    float blur=.09+.13*smoothstep(15.,70.,dist);
    lit*=smoothstep(-blur,blur,min(shape,close));
    albedo*=.35+.65*smoothstep(-.22,.42,close);
   }
   // Elongated footprints follow the road, one per headlamp. Width and
   // throw stay in the car frame, including steering and reverse countersteer.
   float activeBeam=max(0.,chassis.w);
   float reach=4.8+3.6*max(activeBeam-1.,0.);
   float spread=.29+.195*max(q.y-2.,0.);
   float adapted=q.x-.52*chassis.x*max(q.y-2.,0.);
   float aim=exp(-sq((abs(adapted)-lamp.x)/spread))*smoothstep(2.1,3.1,q.y)*(1.-smoothstep(3.,reach+3.,q.y));
   add+=vec3(.075,.079,.078)*aim*activeBeam;
   // Clear desert air reflected at low grazing angles. Tyres polish
   // the wheel paths, preserving more sky and less specular spread.
   float sheen=(.61+.68*worn)*(1.-.79*dust)*(1.-.58*painted);
   add+=ao*vec3(.112,.132,.162)*pow(1.-nv,3.45)*sheen+vec3(.19,.133,.075)*pow(glint,8.)*lit;
   add+=ao*vec3(.032,.025,.018)*sat(lit*2.)*sheen*pow(1.-nv,1.5);
   add+=vec3(.065,.003,.001)*state.z*exp(-sq((abs(q.x)-.72)*3.)-sq((q.y+2.47)*1.9));
  }
  float dome=.862+.138*n.z;
  vec3 ambient=vec3(.475,.532,.604)*dome;
  vec3 direct=vec3(.893,.749,.542)*lit;
  if(K==23)ambient=vec3(.502,.548,.613);
  // The shoulder and sand overlap as actual interleaved triangles. Give
  // both surfaces the same fine sediment in world space at their crossing.
  if((K==23||K==24)&&abs(T.x)>7.21&&abs(T.x)<9.66){
   vec4 silt=textureLod(field,P.xy*vec2(.26,.14),clamp(log2(max(.1,dist*.14)),0.,5.));
   float mat=smoothstep(7.22,7.77,abs(T.x)+.48*(silt.b-.5))*(1.-smoothstep(8.54,9.52,abs(T.x)));
   vec3 verge=vec3(.70,.514,.339)*(1.+.32*(silt.b-.5)+.23*(silt.a-.5)+.21*(silt.r-.5));
   albedo=mix(albedo,verge,mat);
   ambient=mix(ambient,vec3(.475,.532,.604),mat);
  }
  c=albedo*(ambient+direct)+add;
  if(K==25)c=albedo*(.79+.16*shadeSun);
 }else{
  // Soft skylight, warm ground bounce, layered dielectric paint and a
  // route-dependent clear coat. The illumination atlas already encodes radiance.
  float edge=pow(1.-nv,5.);
  float ao=.58+.42*smoothstep(-.04,.57,P.z);
  float soft=sat(n.z*.5+.5);
  float levelR=K==1||K==11?1.31:(K==4?3.41:.49);
  // High-frequency probe correction matters on the player's car.
  // Distant traffic occupies very few pixels and needs no parallax solve.
  vec3 reflected;
  if(traffic&&dist>37.){
   float envIndex=sat(car.y/3600.)*15.;
   float row=min(14.,floor(envIndex));
   vec2 uv=sphereUV(r,row);
   vec3 l=textureLod(env,uv,2.1).rgb;
   vec3 h=textureLod(env,uv+vec2(0.,.0625),2.1).rgb;
   reflected=1.25*mix(l,h,envIndex-row);
  }else{
   reflected=envMap(r,levelR,P,car.xy);
  }
  float ceiling=smoothstep(.17,.98,r.z);
  reflected=mix(reflected,reflected*vec3(1.19,1.08,1.03)+vec3(.074,.042,.018),ceiling);
  // Moving cars occlude the reflected horizon when they pass. Test an
  // oriented ellipsoid per nearby actor only on the player's glossy surfaces.
  if(!traffic&&(K==1||K==11||K==12||K==13||K==14)&&abs(r.z)<.54){
   float occluded=0.;
   for(int index=0;index<24;index++){
    if(float(index)>=-forwardV.w)break;
    vec4 vehicle=actorShadow[index];
    vec2 toCar=vehicle.xy-P.xy;
    if(abs(toCar.y)>11.||dot(r.xy,toCar)<.01)continue;
    vec2 side=vec2(vehicle.z,-vehicle.w);
    vec3 origin=vec3(dot(side,toCar),dot(vehicle.wz,toCar)*.431,(.81-P.z)*1.27);
    vec3 ray=vec3(dot(side,r.xy),dot(vehicle.wz,r.xy)*.431,r.z*1.27);
    float t=dot(origin,ray)/max(.01,dot(ray,ray));
    vec3 hit=origin-max(t,0.)*ray;
    float hitWeight=(1.-smoothstep(.57,1.38,dot(hit,hit)))*(1.-smoothstep(5.,10.,t));
    occluded=max(occluded,hitWeight);
   }
   reflected=mix(reflected,vec3(.131,.148,.181),.69*occluded);
  }
  vec3 neutral=vec3(dot(reflected,vec3(.222,.66,.118)));
  vec3 reflection=mix(reflected,neutral,.21);
  vec3 skyDome=vec3(.328,.350,.403)+vec3(.415,.457,.507)*soft;
  vec3 ground=vec3(.162,.094,.044)*(1.-soft);
  vec3 lighting=skyDome+ground+vec3(.491,.418,.329)*lit;
  c=albedo*lighting*ao;
  if(K==1||K==11){
   float ink=K==11&&!traffic?texture(logo,T,-.55).a:0.;
   // Project the wordmark in the moving un-tilted body frame. A contrasting
   // print on dark paint remains legible through the high chase camera.
   vec3 printColor=vec3(.029,.031,.037);
   if(!traffic&&K==1&&eye.w>.5){
    vec2 dp=P.xy-car.xy;
    vec3 panel=vec3(dot(dp,vec2(car.z,-car.w)),dot(dp,car.wz),P.z-.47);
    panel.xz=unlean(panel.xz,normalize(vec2(1.,-leanScale.y)));
    panel.yz=unlean(panel.yz,normalize(vec2(1.,leanScale.x)));
    panel.z+=.47;
    bool roof=panel.z>(eye.w>2.5?1.49:1.32);
    vec2 labelUV;
    if(roof){
     labelUV=vec2(panel.x/1.075,-(panel.y+(eye.w<1.5?.41:.53))/.32)+.5;
    }else{
     vec3 mark=eye.w<1.5?vec3(.095,.658,.926):(eye.w<2.5?vec3(.134,.643,.874):vec3(.081,.793,.928));
     labelUV=vec2(sign(panel.x)*(panel.y-mark.x)/mark.z,-(panel.z-mark.y)/(.149*mark.z))+.5;
    }
    if((roof||abs(panel.x)>.76)&&abs(labelUV.x-.5)<.5&&abs(labelUV.y-.5)<.5){
     ink=texture(logo,labelUV,-.55).a;
     if(dot(albedo,vec3(.299,.587,.114))<.30)printColor=vec3(.99,.99,.99);
    }
   }
   if(traffic){
    float key=forwardV.w;
    vec3 color=key<1.5?vec3(.858,.853,.821):(key<2.5?vec3(.124,.151,.177):
      (key<3.5?vec3(.677,.674,.654):(key<4.5?vec3(.66,.531,.378):
      (key<5.5?vec3(.558,.116,.079):(key<6.5?vec3(.13,.24,.355):
      (key<7.5?vec3(.378,.392,.404):vec3(.91,.91,.897)))))));
    albedo*=color;
   }
   vec3 paint=mix(albedo,printColor,ink);
   vec3 coat=mix(reflection,neutral,.29);
   // White base and a smooth dielectric top layer. In display space, blend
   // squared light values for the clear coat before compressing highlights.
   vec3 base=paint+.046*(vec3(.93)-paint)*smoothstep(.44,.90,paint.r);
   float metalFlake=smoothstep(.071,.285,paint.r-paint.b);
   base*=1.-.113*metalFlake*(1.-soft);
   vec3 pearl=base*(lighting+vec3(.067,.065,.051))*ao;
   float facing=sat(1.-nv);
   float fresnel=.061+.883*edge;
   float dielectric=mix(fresnel,.014+.19*edge,ink);
   vec3 horizon=(coat-vec3(.405,.403,.419))*(.43+.238*facing);
   float dark=1.-smoothstep(.16,.67,paint.r);
   horizon*=1.-.39*dark;
   pearl*=.852+.148*smoothstep(.20,1.14,P.z);
   pearl+=horizon*(1.-.98*ink)*ao;
   c=sqrt(max(vec3(0.),mix(max(pearl,vec3(0.))*max(pearl,vec3(0.)),coat*coat,dielectric)));
   c+=vec3(.068,.051,.028)*metalFlake*sat(n.z)*sat(.18+nl)*ao;
   c+=vec3(.077,.086,.102)*ceiling*sat(n.z-.33)*dark*(1.-ink);
   c+=shadeSun*vec3(1.,.914,.796)*(.124*pow(glint,31.)+.49*pow(glint,188.)+1.94*pow(glint,1040.));
   // High brake strip embedded in the SUV spoiler. Evaluate in the same
   // body frame as the roof graphics to remain attached under braking.
   if(eye.w>2.5&&P.z>1.32&&dot(P.xy-car.xy,car.wz)<-1.48){
    vec2 d=P.xy-car.xy;
    vec2 yZ=unlean(vec2(dot(d,car.wz),P.z-.47),normalize(vec2(1.,leanScale.x)));
    float x=dot(d,vec2(car.z,-car.w));
    float z=yZ.y+.47+leanScale.y*x;
    float d1=rect(vec2(x,z-1.511),vec2(.255,.013),.007);
    float aa=clamp(.52*fwidth(z),.002,.021);
    float stripGlow=(1.-smoothstep(-aa,aa,d1))*smoothstep(1.781,1.823,-yZ.x);
    c=mix(c,vec3(.238,.016,.013)+vec3(1.313,.135,.068)*state.z,stripGlow);
    c+=vec3(.31,.016,.008)*exp(-max(0.,d1)*35.)*state.z*smoothstep(1.778,1.82,-yZ.x);
   }
  }else if(K==2){
   c=reflection*vec3(.73,.78,.83)+.019+shadeSun*pow(glint,630.)*.85;
  }else if(K==3||K==16){
   float bright=smoothstep(.31,.67,albedo.r);
   vec3 metalEnv=mix(neutral,reflected,.44);
   c=(metalEnv*1.19+vec3(.137,.140,.154))*albedo*(1.03+.16*soft);
   c+=bright*vec3(.142,.143,.145)*(1.13+.48*lit);
   c+=albedo*(.19*pow(glint,26.)+2.1*pow(glint,243.))*shadeSun;
   c+=.091*edge+.086*bright;
   c*=.88+.12*ao;
  }else if(K==4){
   float grain=textureLod(field,T*vec2(1.,3.),0.).a-.5;
   c=albedo*(.65+.39*soft+.44*lit+.234*grain)+.041*edge;
   c+=.105*pow(glint,17.)*shadeSun;
   c*=ao;
   c+=.013*(.7+.3*soft)+.045*reflection*ao;
  }else if(K>=5&&K<=10){
   float onSide=((K==8&&state.w<-.5)||(K==9&&state.w>.5)||(abs(state.w)>1.5&&(K==8||K==9)))?1.:0.;
   float lights=sat(chassis.w);
   float beam=max(chassis.w-1.,0.);
   c=albedo*(lighting*.62+.083)+reflection*(.072+.14*edge);
   if(K==5)c+=vec3(.29,.009,.003)*state.z;
   if(K==6)c+=vec3(.524,.010,.004)*(.46+.54*lights)+vec3(.96,.155,.076)*state.z;
   if(K==7)c+=vec3(1.87,.147,.064)*state.z;
   if(K==8||K==9)c+=vec3(2.,.78,.073)*onSide;
   if(K==10)c=c*(.43+.18*lights)+vec3(.70,.76,.82)*lights+vec3(1.25,1.33,1.48)*beam;
  }else if(K==12||K==13||K==14){
   // Actual glazing. The far surface receives a dark inner face; the
   // outer surface sees the probes, with a grazing-angle Fresnel reflection.
   float inward=step(dot(n,v),0.);
   float glaze=.791+.194*edge;
   float tint=K==12?.727:(K==13?.803:.626);
   float hazeSky=smoothstep(-.2,.65,r.z);
   vec3 tintRGB=vec3(.041,.055,.062)+vec3(.056,.069,.090)*hazeSky;
   float viewWeight=glaze*(.74+.365*edge+.159*(1.-nv));
   vec3 filmedGlass=reflection*vec3(.899,.965,.99);
   // A graduated ceramic edge, the sky and the shadow from the upper
   // spoiler read separately from the rear cabin behind the glass.
   if(K==13){
    float topShade=smoothstep(.001,.24,T.y);
    float edgeSeal=smoothstep(.0,.023,min(min(T.x,T.y),min(1.-T.x,1.-T.y)));
    float side=abs(T.x-.5);
    filmedGlass*=(.42+.58*topShade)*(.49+.51*edgeSeal)*(1.-.47*side*side);
    filmedGlass+=vec3(.054,.054,.050)*sat(T.y);
    filmedGlass=mix(filmedGlass,vec3(dot(filmedGlass,vec3(.29,.59,.12))),.16);
   }
   c=mix(tintRGB,filmedGlass,sat(viewWeight));
   c+=.092*pow(glint,24.)+shadeSun*vec3(1.,.9,.76)*pow(glint,510.)*1.2;
   float trace=abs(fract(T.y*11.)-.5);
   float spread=clamp(.54*fwidth(T.y)*11.,.012,.29);
   float defrost=smoothstep(.474-spread,.474+spread,trace)*(.069/max(.069,spread))*(1.-smoothstep(.28,.475,fwidth(T.y)*11.));
   if(K==13){
    c+=vec3(.057,.038,.018)*defrost;
    // The strip below the rear windscreen shines through the tinted pane.
    float stopZone=(1.-smoothstep(.12,.135,abs(T.x-.5)))*(1.-smoothstep(.012,.045,abs(T.y-.92)));
    if(eye.w<1.5)c+=vec3(.43,.026,.008)*stopZone*state.z;
   }
   c=mix(c,vec3(.046,.051,.056),inward);
   opacity=mix(tint+(.98-tint)*edge,.78,inward);
   if(traffic){
    c=c*vec3(.47,.56,.65)+vec3(.022,.028,.034);
    opacity=1.;
   }
  }else if(K==15){
   float broad=.5+.5*sat(n.z);
   c=albedo*(.35+.27*broad+.33*lit)*ao;
   c+=.022*edge+.033*pow(glint,18.);
  }else if(K==17||K==18){
   vec3 lens=K==17?vec3(.75,.88,.98):vec3(.84,.096,.084);
   float highlight=shadeSun*pow(glint,315.);
   float flare=sat(chassis.w-1.);
   c=mix(lens*.44,reflection,.61+.38*edge)+highlight;
   opacity=.135+.29*edge+.46*highlight;
   if(K==17){
    vec2 relative=P.xy-car.xy;
    float xLens=abs(dot(relative,vec2(car.z,-car.w)));
    float lensOffset=abs(xLens-lamp.x)-.061;
    float brightCore=exp(-sq((P.z-lamp.z)*25.)-sq(lensOffset*22.));
    float aiming=pow(sat(-dot(car.wz,-v.xy)),3.);
    float emission=brightCore*(.39*sat(chassis.w)+1.74*flare)*(.46+.54*aiming);
    c+=vec3(.82,.916,1.07)*(emission+.121*flare);
    opacity+=.54*emission;
   }
   if(K==18)c+=vec3(.6,.031,.008)*state.z;
  }else{
   c=albedo*(lighting*.87+.066)*ao+.025*reflection+.06*edge;
  }
 // Short-range scattered light from the two projectors in each
  // headlamp. Only apply on nearby front bodywork seen from ahead.
  vec2 fwd=car.wz;
  float cosine=dot(fwd,v.xy);
  if(chassis.w>.0&&cosine>.08&&P.z<1.12&&dot(P.xy-car.xy,fwd)>1.67){
   vec2 across=vec2(car.z,-car.w);
   vec2 lampSide=across*sign(dot(P.xy-car.xy,across));
   // Rigid-body tilt from the same suspension plane as scene.vert.
   vec2 leanAngles=leanScale;
   float lensZ=lamp.z-lamp.y*leanAngles.x-dot(P.xy-car.xy,across)*leanAngles.y;
   vec2 lensCenter=car.xy+fwd*lamp.y+lamp.x*lampSide+(lamp.z-.47)*(fwd*leanAngles.x+across*leanAngles.y);
   vec3 delta=P-vec3(lensCenter,lensZ);
   vec3 tangent=vec3(.061*lampSide-.009*fwd,0.);
   vec3 u0=delta+tangent,u1=delta-tangent;
   float d0=max(.0,dot(u0,u0)-sq(dot(v,u0)));
   float d1=max(.0,dot(u1,u1)-sq(dot(v,u1)));
   float activeHigh=sat(chassis.w-1.);
   float scatterRate=100.-58.*activeHigh;
   float falloff=1./sq(1.+scatterRate*d0)+1./sq(1.+scatterRate*d1);
   float beamAngle=sat(cosine-.08);
   c+=vec3(.763,.882,1.)*(.095+.95*activeHigh)*beamAngle*beamAngle*falloff*sat(1.5-1.86*length(delta));
  }
 }
 // Ease vehicles into the hazy horizon before they leave the active window.
 if(traffic) c=mix(c,vec3(.76,.701,.645),.74*smoothstep(135.,194.,dist));
 float haze=1.-exp(-.00257*max(0.,dist-9.)*(1.+.55*exp(-max(P.z,0.)*.09)));
 c=mix(c,mix(vec3(.892,.799,.749),air,sat(dot(-v,light))),haze);
 // Horizon extinction hides the 64 m visibility-bin boundaries at distance.
 vec3 farAir=mix(air,vec3(.322,.632,.856),1.-exp(-max(0.,-v.z)*6.1));
 c=mix(c,farAir,smoothstep(255.,465.,dist));
 outColor=probe?vec4(c*.8,floor(127.*sat(1.2/max(1.2,dist))+.5)/127.):vec4(grade(c),sat(opacity));
}
