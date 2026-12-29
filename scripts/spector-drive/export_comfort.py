"""Convert car.bin + logo.png to a glTF 2 binary preview model.
 Usage: python3 export_comfort.py /path/to/scene /path/to/Comfort.glb
 Requires NumPy. The engine controls brake and indicator emission separately.
"""
import json, pathlib, struct, sys
import numpy as np
src=pathlib.Path(sys.argv[1])
binary=(src/'car.bin').read_bytes()
nv,ni=struct.unpack('<II',binary[:8])
v=np.frombuffer(binary,'<f4',nv*12,offset=8).reshape(-1,12).copy()
ids=np.frombuffer(binary,'<u4',ni,offset=8+nv*48).reshape(-1,3)
assert np.all(np.ptp(v[ids,9],axis=1)==0)
for base in (0,3):
 v[:,base+1],v[:,base+2]=v[:,base+2].copy(),-v[:,base+1].copy()
v[:,6:9]=np.where(v[:,6:9]<.04045,v[:,6:9]/12.92,((v[:,6:9]+.055)/1.055)**2.4)
# orient all flat/round transition triangles to agree with analytic normals
A,B,C=v[ids,:3].transpose(1,0,2)
normal=np.cross(B-A,C-A)
swap=(normal*v[ids,3:6].mean(1)).sum(1)<0
ids=ids.copy()
ids[swap]=ids[swap,::-1]
glb={'asset':{'version':'2.0','generator':'SPECTOR Drive / Comfort'},'scene':0,'scenes':[{'nodes':[0]}],
    'nodes':[{'name':'SPECTOR Comfort','children':[]}],'meshes':[],'materials':[],'accessors':[],
    'textures':[{'source':0,'sampler':0}],'samplers':[{'magFilter':9729,'minFilter':9987,'wrapS':33071,'wrapT':33071}],
    'bufferViews':[],'extensionsUsed':['KHR_materials_clearcoat']}
blob=bytearray()
def align(data,sep=b'\0'):return data+sep*((-len(data))%4)
def chunk(buf,target=None):
 idx=len(glb['bufferViews']);view={'buffer':0,'byteLength':len(buf),'byteOffset':len(blob)}
 if target:view['target']=target
 glb['bufferViews'].append(view);blob.extend(align(buf));return idx
def accessor(array,kind,floats=True,bounds=False):
 data=np.asarray(array,dtype='<f4' if floats else '<u2')
 rec={'bufferView':chunk(data.tobytes(),34962 if floats else 34963),'count':len(data),'type':kind,'componentType':5126 if floats else 5123}
 if bounds:rec.update(min=data.min(axis=0).tolist(),max=data.max(axis=0).tolist())
 glb['accessors'].append(rec);return len(glb['accessors'])-1
glb['images']=[{'bufferView':chunk((src/'logo.png').read_bytes()),'mimeType':'image/png','name':'SPECTOR'}]
for k,(name,metal,rough) in enumerate([
 ('Black trim',.13,.44),('Pearl white',.15,.3),('Smoked glass',.40,.12),('Polished metal',.91,.18),
 ('Tyre',.01,.69),('Garnet lens',.27,.25),('Rear position lamps',.22,.14),('Brake lights',.21,.16),
 ('Left indicators',.15,.12),('Right indicators',.15,.12),('Headlamps',.24,.16),('SPECTOR transfer',.21,.69)]):
 spec={'metallicFactor':metal,'roughnessFactor':rough}
 mat={'name':name,'pbrMetallicRoughness':spec,'doubleSided':True}
 if k==11:
  spec['baseColorTexture']={'index':0}
  mat.update(alphaMode='MASK',alphaCutoff=.45)
 if k in [1,2,3,5,6,7,8,9,10]:
  mat['extensions']={'KHR_materials_clearcoat':{'clearcoatFactor':.87,'clearcoatRoughnessFactor':.14}}
 if k==6:mat['emissiveFactor']=[.69,.01,.002]
 if k==10:mat['emissiveFactor']=[.73,.78,.91]
 glb['materials'].append(mat)
for label,x,z in [('Body',0,0),('FL',-1,-1),('FR',1,-1),('RL',-1,1),('RR',1,1)]:
 pivot=[.823*x,.349 if x else 0,1.481*z]
 primitives=[]
 valid=(v[ids[:,0],9]<100) if not x else ((v[ids[:,0],9]>=100)&(x*v[ids[:,0],0]>0)&(z*v[ids[:,0],2]>0))
 sub=ids[valid]
 for k in np.unique(v[sub[:,0],9]):
  mask=v[sub[:,0],9]==k
  elems=sub[mask].ravel()
  indices,local=np.unique(elems,return_inverse=True)
  block=v[indices]
  assert len(block)<65535
  attributes={'POSITION':accessor(block[:,:3]-pivot,'VEC3',bounds=True),'NORMAL':accessor(block[:,3:6],'VEC3'),'COLOR_0':accessor(block[:,6:9],'VEC3')}
  if k==11:attributes['TEXCOORD_0']=accessor(block[:,10:12],'VEC2')
  primitives.append({'material':int(k)%100,'attributes':attributes,'indices':accessor(local,'SCALAR',False)})
 node={'name':label if not x else 'Wheel '+label,'mesh':len(glb['meshes']),'translation':pivot}
 glb['nodes'][0]['children'].append(len(glb['nodes']))
 glb['nodes'].append(node);glb['meshes'].append({'name':node['name'],'primitives':primitives})
glb['buffers']=[{'byteLength':len(blob)}]
js=align(json.dumps(glb,separators=(',',':')).encode(),b' ')
out=struct.pack('<4sIIII',b'glTF',2,len(js)+len(blob)+28,len(js),0x4E4F534A)+js+struct.pack('<II',len(blob),0x004E4942)+blob
pathlib.Path(sys.argv[2]).write_bytes(out)
print(len(out),'bytes')
