/**
 * Node 22+: run "node qa_web.cjs" after "python3 make_web.py".
 * Exercises JS from the distributable and captures GL submissions through mocks.
 * Use render.py separately for real GL shader compilation and rasterization.
 */
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const path=require('node:path'),zlib=require('node:zlib'),{execFileSync}=require('node:child_process');
process.chdir(__dirname);
const html=fs.readFileSync('Spector-Comfort.html','utf8');
const code=html.split('<script>')[1].split('</script>')[0];
assert.ok(!/@@[A-Z]+@@/.test(html));
assert.ok(!/(<script[^>]+src=|fetch\(|XMLHttpRequest|<img[^>]+src="http)/.test(html));
const ctx={ReadableStream,DecompressionStream,atob,console,devicePixelRatio:2,location:{reload(){}},performance:{now:()=>1}};
let draws=0,tris=[],textures=[],uniforms={},objects={},listeners={},raf=()=>{};
const gl=new Proxy({
 getShaderParameter:()=>true,getProgramParameter:()=>true,getUniformLocation:(p,key)=>key,
 getError:()=>0,NO_ERROR:0,uniform4fv:(ref,u)=>uniforms[ref]=u,
 texImage2D:(a,b,c,w,h,d,e,f,pixels)=>textures.push([w,h,pixels.length]),
 drawElements:(a,n,t,o)=>{if(draws<7)tris.push(n/3);draws++}
},{get:(o,k)=>o[k]??(/^[A-Z_]+$/.test(k)?k:()=>({}))});
const get=id=>{
 assert.ok(html.includes('id="'+id+'"'),id);
 return objects[id]??={id,style:{},hidden:false,classList:{toggle(){}},
  getContext:()=>gl,addEventListener:(k,f)=>listeners[k]=f,setAttribute(){},focus(){},
  click(){this.onclick()},clientWidth:390,clientHeight:844,setPointerCapture(){}};
};
let horns=0;
class AudioContext {
 constructor(){this.currentTime=0}
 resume(){return Promise.resolve()}
 createGain(){return {connect(){},gain:{setValueAtTime(){},linearRampToValueAtTime(){},exponentialRampToValueAtTime(){}}}}
 createBiquadFilter(){return {frequency:{},connect(){}}}
 createOscillator(){return {frequency:{setValueAtTime(){},linearRampToValueAtTime(){}},connect(){},start(){horns++},stop(){}}}
}
Object.assign(ctx,{window:{AudioContext},document:{getElementById:get,addEventListener:(k,f)=>listeners[k]=f},
 addEventListener:(k,f)=>listeners[k]=f,requestAnimationFrame:f=>raf=f});
vm.createContext(ctx);
const script=new vm.Script(code,{filename:'Spector-Comfort.html'});
script.runInContext(ctx);
const run=c=>vm.runInContext(c,ctx);
const pngs={logo:'logo.png',signTex:'sign.png',env:'reflection.png'};
const other={field:'noise.rgba',shade:'shade.rg',stone:'stone.rgba'};
assert.equal(run('vertexCode'),fs.readFileSync('scene.vert','utf8'));
assert.equal(run('fragmentCode'),fs.readFileSync('scene.frag','utf8'));
const all=Object.entries(run('assets'));
assert.equal(all.length,11);
const expected=[];let transparent=0;
for(const [name,[size,w,h,payload]] of all){
 const bytes=zlib.gunzipSync(Buffer.from(payload,'base64'));
 assert.equal(size,bytes.length);
 if(name in pngs){
  const raw=execFileSync('python3',['-c','import sys; from PIL import Image; sys.stdout.buffer.write(Image.open(sys.argv[1]).convert("RGBA").tobytes())',pngs[name]],{maxBuffer:size+1024});
  assert.ok(raw.equals(bytes),name);
 }else if(name!=='sky')assert.ok(bytes.equals(fs.readFileSync(other[name]||name+'.bin')),name);
 if(!w){
  const n=bytes.readUInt32LE(0),idx=bytes.readUInt32LE(4);
  assert.equal(idx%3,0);assert.equal(n*48+idx*4+8,size);
  for(let i=8;i<n*48+8;i+=4)assert.ok(Number.isFinite(bytes.readFloatLE(i)));
  for(let i=n*48+8;i<size;i+=4)assert.ok(bytes.readUInt32LE(i)<n);
  if(name==='car'){
   for(let offset=n*48+8;offset<size;offset+=12){
    const k=bytes.readFloatLE(bytes.readUInt32LE(offset)*48+44);
    if([12,13,14,17,18].includes(k))transparent++;
   }
   assert.ok(transparent>0);expected.push(idx/3-transparent);
  }else expected.push(idx/3);
 }else assert.equal(w*h*(name==='shade'?2:4),size);
}
console.log('PASS: distributable parsed; shaders and 11 embedded assets validated, including mesh indices.');
let t=20;
function advance(n){for(let i=0;i<n;i++)raf(t+=1000/60)}
const down=code=>listeners.keydown({code,preventDefault(){}});
const up=code=>listeners.keyup({code});
const event=pointerId=>({button:0,preventDefault(){},pointerId});
(async()=>{
 for(let i=0;i<400&&!draws;i++)await new Promise(r=>setTimeout(r,50));
 expected.push(transparent,transparent);assert.equal(draws,7);assert.equal(textures.length,6);assert.deepEqual(tris,expected);
 console.log('PASS: mock GL submission',tris.reduce((a,b)=>a+b),'triangles in seven draws; six textures.');
 assert.equal(run('s.angle'),38);
 objects.gas.onpointerdown(event(4));advance(45);assert.ok(run('s.speed')>3);
 objects.left.onpointerdown(event(5));advance(5);assert.equal(uniforms.state[3],-1);
 advance(80);objects.left.onpointerup(event(5));assert.ok(run('s.lane')<0);
 objects.gas.onpointercancel(event(4));objects.brake.onpointerdown(event(8));advance(80);assert.equal(uniforms.state[2],1);assert.equal(run('s.speed'),0);
 objects.brake.onpointerup(event(8));objects.hazard.click();advance(3);assert.equal(uniforms.state[3],2);
 advance(26);assert.equal(uniforms.state[3],0);objects.hazard.click();
 objects.horn.click();assert.equal(horns,2);
 const here=run('s.y');
 objects.pause.click();advance(10);assert.equal(here,run('s.y'));assert.equal(run('paused'),true);
 objects.resume.click();advance(2);assert.equal(run('paused'),false);
 down('ArrowUp');down('ArrowRight');advance(6);assert.equal(uniforms.state[3],1);
 listeners.blur();assert.equal(run('paused'),true);assert.equal(run('held.size'),0);
 objects.reset.click();advance(1);assert.equal(run('s.speed+s.y'),0);
 objects.road.clientWidth=844;objects.road.clientHeight=390;listeners.resize();advance(1);
 assert.deepEqual([objects.road.width,objects.road.height],[1688,780]);
 for(let i=0;i<4;i++){objects.camera.click();advance(180);assert.ok(Object.values(uniforms).flat().every(Number.isFinite))}
 console.log('PASS: steering, multi-touch, brake, indicators, hazards, horn trigger, pause, cancel, interruption, reset, orientation and four camera modes.');
 down('ArrowUp');advance(930);up('ArrowUp');
 assert.equal(run('s.y'),275);assert.equal(run('paused'),true);assert.equal(run('s.speed'),0);
 assert.equal(objects.title.textContent,'Финиш');
 objects.resume.click();advance(2);assert.equal(run('s.y'),0);assert.equal(run('s.speed'),0);assert.equal(run('s.run'),false);
 console.log('PASS: route completion and replay.');
})().catch(e=>{console.error(e);process.exitCode=1});
