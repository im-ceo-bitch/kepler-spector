"""SPECTOR Comfort studio portrait, Blender 4.3+.
FILE=Comfort.glb OUT=Portrait.png N=64 S=100 blender -b -t 3 --python-exit-code 1 --python portrait.py
N sets sample count, S resolution percentage (100 gives 1800 x 1050).
Set REAR_VIEW=1 for the corresponding rear view. Neither view modifies the imported mesh.
"""
import os
from math import sin, cos, pi, radians
from pathlib import Path
import bpy
from mathutils import Vector

def arg(name, default):
    return type(default)(os.getenv(name, default))

def aim(obj, target):
    obj.rotation_euler = (Vector(target)-obj.location).to_track_quat('-Z','Y').to_euler()

def place(name, data, location):
    obj = bpy.data.objects.new(name, data)
    bpy.context.collection.objects.link(obj)
    obj.location = location
    return obj

def softbox(name, location, target, size, power, color=(1,1,1), glossy=True, angle=0):
    lamp = bpy.data.lights.new(name, type='AREA')
    lamp.energy = power
    lamp.color = color
    lamp.shape='RECTANGLE'
    lamp.size, lamp.size_y = size
    light = place(name, lamp, location)
    light.visible_glossy = glossy
    aim(light, target)
    light.rotation_euler.rotate_axis('Z', radians(angle))
    return light

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine='CYCLES'
cycles = scene.cycles
cycles.device='CPU'
cycles.samples=arg('N',64)
cycles.use_denoising=False
cycles.use_adaptive_sampling=True
cycles.adaptive_threshold=.026
cycles.adaptive_min_samples=min(6,cycles.samples)
cycles.max_bounces=4
cycles.diffuse_bounces=2
cycles.glossy_bounces=3
cycles.transparent_max_bounces=12
cycles.caustics_reflective=False
cycles.caustics_refractive=False
cycles.sample_clamp_indirect=3.5
cycles.sample_clamp_direct=20
scene.render.resolution_x=1800
scene.render.resolution_y=1050
scene.render.resolution_percentage=arg('S',100)
scene.render.image_settings.file_format='PNG'
scene.render.image_settings.color_mode='RGB'
scene.view_settings.view_transform='AgX'
scene.view_settings.look=arg('LOOK','AgX - Medium High Contrast')
scene.view_settings.exposure=arg('EV',.13)
scene.render.filepath=str(Path(arg('OUT','Portrait.png')).resolve())
src=Path(arg('FILE','Comfort.glb')).resolve()
if bpy.ops.import_scene.gltf(filepath=str(src))!={'FINISHED'}:
    raise RuntimeError(f'Failed to import {src}')
world=scene.world=bpy.data.worlds.new('Twilight')
world.use_nodes=True
background=world.node_tree.nodes.get('Background')
background.inputs['Color'].default_value=(.48,.60,.85,1.)
background.inputs['Strength'].default_value=arg('ENV',.065)

rear=bool(arg('REAR_VIEW',0))
camera=bpy.data.cameras.new('Telephoto')
camera.lens=arg('LENS',63. if rear else 65.)
angle=radians(arg('AZ',133. if rear else 46.))
far=arg('DIST',9.37)
target=Vector((-.033,arg('CY',-.29 if rear else .149),arg('CZ',.710)))
upstage=Vector((sin(angle),-cos(angle),0))
right=Vector((-cos(angle),-sin(angle),0))
scene.camera=place('Tripod',camera,target-far*upstage+Vector((0,0,arg('HIGH',.899 if rear else .869))))
aim(scene.camera,target)
# A continuous cove close to a polished floor, facing the camera.
curve=[(-50,0.),(5,0.)]
for i in range(1,33):
    a=pi*.5*i/32
    curve.append((5+2*sin(a),2-2*cos(a)))
curve.append((7,20))
verts=[upstage*d+right*x+Vector((0,0,z-.001)) for d,z in curve for x in (-50,50)]
faces=[(i,i+1,i+3,i+2) for i in range(0,len(verts)-2,2)]
mesh=bpy.data.meshes.new('Sweep')
mesh.from_pydata(verts,[],faces)
mesh.update()
for p in mesh.polygons:p.use_smooth=True
floor=place('Cove',mesh,(0,0,0))
mat=bpy.data.materials.new('Brushed lacquer')
mat.use_nodes=True
mesh.materials.append(mat)
tree=mat.node_tree
def node(t,*args):
    n=tree.nodes.new('ShaderNode'+t)
    for i,x in enumerate(args):
        if isinstance(x,bpy.types.NodeSocket):
            tree.links.new(x,n.inputs[i])
        else:n.inputs[i].default_value=x
    return n
def scalar(op,*args):
    n=node('Math',*args)
    n.operation=op
    return n.outputs[0]
def axis(p,v):
    n=node('VectorMath',p,v)
    n.operation='DOT_PRODUCT'
    return n.outputs['Value']
def ramp(x,points):
    n=node('ValToRGB',x)
    r=n.color_ramp
    r.interpolation='EASE'
    r.elements.remove(r.elements[1])
    for i,(u,c) in enumerate(points):
        e=r.elements.new(u) if i else r.elements[0]
        e.position=u
        e.color=(*c,1)
    return n.outputs[0]
p=node('NewGeometry').outputs['Position']
d=axis(p,upstage)
x=axis(p,right)
z=axis(p,(0,0,1))
gradient=scalar('ADD',scalar('MULTIPLY',z,.326),scalar('MULTIPLY',x,.032))
wall=ramp(gradient,[(0,(1.55,.676,.251)),(.48,(.095,.122,.152)),(.80,(.012,.040,.076)),(1,(.003,.014,.03))])
wash=node('Emission',wall,arg('WALL',1.)).outputs[0]
surface=tree.nodes['Principled BSDF']
surface.inputs['Base Color'].default_value=(.068,.079,.097,1.)
surface.inputs['Roughness'].default_value=arg('ROUGH',.185)
surface.inputs['Specular IOR Level'].default_value=.35
weight=scalar('MULTIPLY',.48,scalar('SUBTRACT',d,4.55))
weight.node.use_clamp=True
shader=node('MixShader',weight,surface.outputs[0],wash)
tree.links.new(shader.outputs[0],tree.nodes['Material Output'].inputs[0])

softbox('Sky',(-.4,0,4.9),(0,0,.7),(3.1,7.4),arg('TOP',305.),(.96,.975,1))
softbox('Side',(-3.8,.12,2.5),(0,0,.7),(6,.95),arg('SIDE',78.),(.72,.86,1),True,4)
softbox('Key',(-.7,5.,3.1),(0,1,.7),(3.7,2.4),arg('KEY',26. if rear else 174.),(1,.93,.85),False)
softbox('Amber edge',(2.45,-1.3,2.8),(0,0,.7),(5.,.8),arg('AMBER',198.),(1,.64,.39),False)
softbox('Rear',(-.5,-4.9,1.94),(0,-.75,.6),(3.8,.75),arg('REAR',125. if rear else 45.),(1,.78,.61),False)
softbox('Wheels',(-4.5,-.1,.42),(0,0,.44),(6.1,.45),arg('WHEELS',35.),(.74,.87,1))
softbox('Grille',(5.95,6.82,1.11),(0,1,.51),(4.8,1.9),arg('GRILLE',0. if rear else 88.),(.78,.86,1),True,0)
softbox('Blade',(3.15,-1.45,2.08),(0,1.7,.75),(.48,4.18),arg('BLADE',0. if rear else 27.),(1,.84,.695),True,69)
# Material and geometry guided edge-preserving pass for CPU builds without OIDN.
if arg('FILTER',1):
    scene.use_nodes=True
    compositor=scene.node_tree
    layer=scene.view_layers[0]
    layer.use_pass_normal=True
    layer.use_pass_diffuse_color=True
    source=compositor.nodes['Render Layers'].outputs
    def mix(u,v,factor):
        m=compositor.nodes.new('CompositorNodeMixRGB')
        m.inputs[0].default_value=factor
        compositor.links.new(u,m.inputs[1])
        compositor.links.new(v,m.inputs[2])
        return m.outputs[0]
    bilateral=compositor.nodes.new('CompositorNodeBilateralblur')
    bilateral.iterations=1
    bilateral.sigma_space=arg('SPACE',2.32)
    bilateral.sigma_color=arg('COLOR',.087)
    image=source['Image']
    guide=mix(mix(source['Normal'],source['DiffCol'],.66),image,.070)
    compositor.links.new(image,bilateral.inputs[0])
    compositor.links.new(guide,bilateral.inputs[1])
    compositor.links.new(mix(bilateral.outputs[0],image,arg('GRAIN',.11)),compositor.nodes['Composite'].inputs[0])
bpy.ops.render.render(write_still=True)
