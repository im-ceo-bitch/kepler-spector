/**
 * Numerically project the actual vehicle through the camera from play.html.
 * Optional '--frames captures.json' for the EGL renderer to render sample frames.
 */
const fs=require('node:fs'),assert=require('node:assert/strict');
process.chdir(__dirname);
const text=fs.readFileSync('play.html','utf8').split('<script>')[1].split('const $=')[0];
const b=fs.readFileSync(process.argv[2]==='--envelope'?0:'car.bin'),p=new Float32Array(b.buffer,b.byteOffset+8,b.readUInt32LE(0)*12);
const [initial,drive,uniforms]=new Function(text+'return [initial,drive,uniforms]')();
function bounds(s,ratio){
 const {eye,forwardV:f,rightV:r,upV:u,car:c}=uniforms(s,ratio,false);
 let x0=1,x1=-1,y0=1,y1=-1;
 for(let i=0;i<p.length;i+=12){
  const x=c[0]+p[i]*c[2]+p[i+1]*c[3]-eye[0],y=c[1]+p[i+1]*c[2]-p[i]*c[3]-eye[1],z=p[i+2]-eye[2];
  const depth=f[0]*x+f[1]*y+f[2]*z;
  const X=(r[0]*x+r[1]*y)/(depth*r[3]),Y=(u[0]*x+u[1]*y+u[2]*z)/(depth*u[3]);
  x0=Math.min(X,x0);x1=Math.max(X,x1);y0=Math.min(Y,y0);y1=Math.max(Y,y1);
 }
 return [x0,x1,y0,y1].map(x=>(x+1)*50);
}
const probes=[];
let count=0,margin=100;
for(let lane of [1.8,-5.78,5.78])for(let mode=0;mode<4;mode++){
 const s=initial();s.mode=mode;s.lane=lane;s.y=100;
 for(let i=0;i<240;++i)drive(s,{},1/60);
 if(lane===1.8)probes.push(uniforms(s,390/844,false));
 for(let aspect of [390/844,1,844/390]){
  const [l,r,b,t]=bounds(s,aspect);count++;
  margin=Math.min(margin,l,100-r,b,100-t);
 }
}
for(let yaw of [-.19,.19])for(let lane of [1.8,-5.78,5.78])for(let A=0;A<4;A++)for(let B=0;B<4;B++){
 if(A===B)continue;
 const s=initial();s.mode=A;s.lane=lane;s.y=100;
 for(let i=0;i<240;++i)drive(s,{},1/60);
 s.mode=B;
 for(let k=0;k<36;k++){
  drive(s,{},.025);s.yaw=yaw;
  const [l,r,b,t]=bounds(s,390/844);
  margin=Math.min(margin,l,100-r,b,100-t);count++;
 }
}
assert.ok(margin>0,'Camera clips the vehicle at '+margin+'%');
console.log('PASS:',count,'projections, including 4 camera angles and max-steering transitions. Minimum frame margin',margin.toFixed(2)+'%.');
if(process.argv[2]==='--frames'){
 const s=initial();probes.push(uniforms(s,390/844,false));
 for(let i=0;i<360;i++){
  const k={gas:true,left:i>=248&&i<296,brake:i>=307};
  drive(s,k,1/60);
  if([226,259,317].includes(i))probes.push(uniforms(s,390/844,k.brake));
 }
 fs.writeFileSync(process.argv[3],JSON.stringify(probes));
}
