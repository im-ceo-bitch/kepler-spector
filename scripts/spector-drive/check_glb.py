# blender -b --python-exit-code 1 --python check_glb.py -- Comfort.glb
import json,struct,sys
from pathlib import Path
import bpy, mathutils
from math import radians
import numpy as np
root=Path(__file__).resolve().parent
fn=Path(sys.argv[-1]).resolve()
bpy.ops.wm.read_factory_settings(use_empty=True)
assert bpy.ops.import_scene.gltf(filepath=str(fn))=={'FINISHED'}
doc=fn.read_bytes()
sz=struct.unpack_from('<I',doc,12)[0]
meta=json.loads(doc[20:20+sz])
rootnode=meta['nodes'][0]
print('Import OK. nodes',len(bpy.data.objects),'meshes',len(bpy.data.meshes),'materials',len(bpy.data.materials))
assert len(bpy.data.materials)==19
assert sum(len(m.polygons) for m in bpy.data.meshes)==rootnode['extras']['sourceTriangles']
bpy.context.view_layer.update()
for z in 'FR':
 for s in 'LR':
  hub,wheel,caliper=[bpy.data.objects[n+' '+z+s]for n in ('Hub','Wheel','Caliper')]
  np.testing.assert_allclose(hub.matrix_world.translation,[(1 if s=='R' else -1)*.82236,(1 if z=='F' else -1)*1.48096,.34888],atol=1e-6)
  assert caliper.parent==wheel.parent==hub
  assert len(caliper.data.vertices)==77
  cp=caliper.matrix_world.copy()
  wheel.rotation_euler.x=.88
  bpy.context.view_layer.update()
  assert cp == caliper.matrix_world
  wheel.rotation_euler.x=0
print('GLB PIVOTS PASS')
