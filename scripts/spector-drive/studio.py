"""Render the side elevation directly from the unmodified Comfort GLB.
Run from the folder containing Comfort.glb with Blender 4.3.2:
    blender -b -t 4 --python-exit-code 1 --python studio.py
Set FILE or OUT to override input and output names. N sets the sample count
and S the resolution percentage. TILT controls the tilt in degrees. The
default camera is pitched down 0.76 degrees to reveal shadows on the paper.
"""
import bpy, sys, os, math
import mathutils
from math import sin,cos,pi
from pathlib import Path
def arg(name, default):
 return type(default)(os.getenv(name,default))
def point(ob, tgt):
 direction = mathutils.Vector(tgt)-ob.location
 ob.rotation_euler=direction.to_track_quat('-Z','Y').to_euler()
def col(x): return (x,x,x,1.0)
def link(dat, name, loc):
 ob = bpy.data.objects.new(name,dat); ob.location=loc
 bpy.context.collection.objects.link(ob)
 return ob
def sheet(name,rows,grey,roughness=1):
 mesh=bpy.data.meshes.new(name)
 verts=[(x,y,z) for x,z in rows for y in (-100,100)]
 faces=[(i,i+2,i+3,i+1) for i in range(0,len(verts)-2,2)]
 mesh.from_pydata(verts, [], faces); mesh.update()
 out=link(mesh,name,(0,0,0))
 mat=bpy.data.materials.new(name); mat.use_nodes=True
 bs=mat.node_tree.nodes['Principled BSDF']
 bs.inputs['Base Color'].default_value=col(grey)
 bs.inputs['Roughness'].default_value=roughness
 bs.inputs['Specular IOR Level'].default_value=.07
 mesh.materials.append(mat)
 return out
def box(name,location,target,watts,dims,color=(1,1,1)):
 dat=bpy.data.lights.new(name, type='AREA'); dat.energy=watts; dat.color=color
 dat.shape='RECTANGLE'; dat.size,dat.size_y=dims
 ob=link(dat,name,location)
 point(ob,target)
 return ob
bpy.ops.wm.read_factory_settings(use_empty=True)
scene=bpy.context.scene
scene.render.engine='CYCLES'
cc=scene.cycles
cc.device='CPU'
cc.samples=arg('N',120)
cc.use_denoising=False
cc.max_bounces=4;cc.diffuse_bounces=2;cc.glossy_bounces=3;cc.transparent_max_bounces=10
cc.sample_clamp_indirect=4
cc.sample_clamp_direct=16
cc.use_adaptive_sampling=True; cc.adaptive_threshold=.025; cc.adaptive_min_samples=min(6,cc.samples)
cc.caustics_reflective=False;cc.caustics_refractive=False
scene.render.resolution_x=1536;scene.render.resolution_y=1024
scene.render.resolution_percentage=arg('S',100)
scene.render.image_settings.file_format='PNG'
scene.render.image_settings.color_mode='RGB'
scene.render.image_settings.color_depth='8'
scene.render.film_transparent=False
scene.view_settings.view_transform=arg('VIEW','Standard')
scene.view_settings.exposure=arg('EV',0.)
scene.render.filepath=str(Path(arg('OUT','Comfort.png')).resolve())
scene.render.threads_mode='FIXED'
scene.render.threads=4
bpy.ops.import_scene.gltf(filepath=str(Path(arg('FILE','Comfort.glb')).resolve()))
scene.world=bpy.data.worlds.new('White Studio')
scene.world.use_nodes=True
bg=scene.world.node_tree.nodes.get('Background')
bg.inputs['Color'].default_value = col(1)
bg.inputs['Strength'].default_value = arg('WORLD',.27)
rise=[(-160,-.0001),(6,-.001)]
for i in range(1,17):
 a=pi*i/32
 rise.append((6+5*sin(a),4.999-5*cos(a)))
rise.append((11,28))
floor=sheet('Cyclorama',rise,.88)
for face in floor.data.polygons:face.use_smooth=True
# Seamless white paper wraps away from the vehicle, lit separately beyond the contact patch.
t=floor.data.materials[0].node_tree
def node(op,*args):
 n=t.nodes.new(op)
 for i,x in enumerate(args):
  if isinstance(x,bpy.types.NodeSocket): t.links.new(x,n.inputs[i])
  else:n.inputs[i].default_value=x
 return n.outputs[0]
def f(op,*args):
 y=node('ShaderNodeMath',*args)
 y.node.operation=op
 return y
pt=node('ShaderNodeNewGeometry')
xx=node('ShaderNodeSeparateXYZ',pt)
yy=xx.node.outputs[1]
dist=f('ADD',f('POWER',f('ABSOLUTE',f('DIVIDE',xx,3.95)),4.),f('POWER',f('ABSOLUTE',f('DIVIDE',yy,2.9)),6.))
weight=f('ADD',f('MULTIPLY',dist,1.65),.0)
weight.node.use_clamp=True
cam=node('ShaderNodeLightPath')
illum=node('ShaderNodeEmission',col(.975),1)
mix=node('ShaderNodeMixShader',f('MULTIPLY',weight,cam),t.nodes['Principled BSDF'].outputs[0],illum)
t.links.new(mix,t.nodes['Material Output'].inputs[0])
# Negative fill panels, studio reflections.
flag=sheet('Side flag',[(-6,.15),(-6,4.35)],.022)
flag.visible_camera=False
flag=sheet('Opposite side flag',[(3,.1),(3,2.05)],.04)
flag.visible_camera=False
flag=sheet('Ceiling flag',[(-12,7.5),(-3.0,7.5)],.016)
flag.visible_camera=False
box('Top strip',(-.5,0,5.3),(0,0,.3),arg('TOP',228.),(2.8,7.5))
box('Key',(-3,-.45,3.55),(0,0,.65),arg('KEY',90.),(5.7,1.1)).visible_glossy=False
box('Edge',(1,0,3.6),(0,0,.55),arg('EDGE',120.),(1.,5.8))
box('Nose',(-.25,4,1.9),(0,1,.65),arg('NOSE',20.),(1.4,1.6))
box('Flags',(-3.5,-.1,1.8),(0,0,.55),arg('FILL',12.),(6.1,.45)).visible_glossy=False


box('Wheel strip',(-3,.4,.32),(0,0,.42),arg('WHEEL',12.),(5.9,.38))
cam=bpy.data.cameras.new('Orthographic')
cam.type='ORTHO';cam.ortho_scale=5.46816
cam.clip_end=300
look=mathutils.Vector((0,-.02848, .762))
tilt=math.radians(arg('TILT',.76))
arm=mathutils.Vector((-cos(tilt),0,sin(tilt)))
ob=link(cam,'View',look+130*arm)
point(ob,look)
scene.camera=ob
if arg('BLUR',1):
 scene.use_nodes=True
 tree=scene.node_tree
 vl=scene.view_layers[0]
 vl.use_pass_normal=True; vl.use_pass_diffuse_color=True
 rend=tree.nodes['Render Layers']
 def mix(a,b,k):
  n=tree.nodes.new("CompositorNodeMixRGB")
  n.inputs[0].default_value=k
  tree.links.new(a,n.inputs[1]);tree.links.new(b,n.inputs[2])
  return n.outputs[0]
 n=tree.nodes.new("CompositorNodeBilateralblur")
 n.iterations=1
 n.sigma_space=arg('SPACE',2.3)
 n.sigma_color=arg('COLOR',.089)
 image=rend.outputs['Image']
 ref=mix(mix(rend.outputs['Normal'],rend.outputs['DiffCol'],.7),image,.115)
 tree.links.new(image,n.inputs[0])
 tree.links.new(ref,n.inputs[1])
 tree.links.new(mix(n.outputs[0],image,.115),tree.nodes['Composite'].inputs[0])

bpy.ops.render.render(write_still=True)
