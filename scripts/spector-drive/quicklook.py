"""Convert export_comfort.py's Comfort.glb to a self-contained USDZ.

python3 quicklook.py Comfort.glb Comfort.usdz
Requires NumPy, Pillow and OpenUSD Python bindings (tested with usd-core 26.11). The optional
--ascii flag makes a portable USDA-based test package without the bindings.
Prefer binary, especially for deployment on older iOS releases. This is the
static daylight preset. The game controls animation and light intensity.
"""
import argparse
from io import BytesIO
import json
from pathlib import Path
import re
import struct
import tempfile
import zipfile

import numpy as np
from PIL import Image


ROOT = 'SPECTOR_Comfort'
LOGO = 'SPECTOR.png'
PALETTE = 'Finishes.png'


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


class Source:
    """Strict reader for the embedded, unpacked glTF produced by export_comfort."""
    def __init__(self, source):
        raw = source.read_bytes()
        tag, version, size, js, kind = struct.unpack_from('<4sIII4s', raw)
        check((tag, version, size, kind) == (b'glTF', 2, len(raw), b'JSON'), 'GLB header')
        check(struct.unpack_from('<I4s', raw, 20+js) == (len(raw)-28-js, b'BIN\0'), 'GLB BIN')
        self.doc = json.loads(raw[20:20+js])
        self.bin = memoryview(raw)[28+js:]
        check(self.doc['nodes'][0]['name'] == 'SPECTOR Comfort', 'Expected SPECTOR Comfort GLB')
        self.logo = bytes(self.view(self.doc['images'][0]['bufferView']))
        with Image.open(BytesIO(self.logo)) as im:
            check(im.format == 'PNG' and im.mode == 'RGBA' and im.getextrema()[3] == (0,255),
                  'Expected transparent Comfort wordmark')
            im.load()

    def view(self, index):
        view = self.doc['bufferViews'][index]
        start = view.get('byteOffset', 0)
        check(not view.get('buffer') and not view.get('byteStride'), 'Unknown view layout')
        return self.bin[start:start+view['byteLength']]

    def array(self, index):
        a = self.doc['accessors'][index]
        dtype = {5123:'<u2', 5125:'<u4', 5126:'<f4'}[a['componentType']]
        width = {'SCALAR':1, 'VEC2':2, 'VEC3':3}[a['type']]
        arr = np.frombuffer(self.view(a['bufferView']), dtype, count=width*a['count'],
                            offset=a.get('byteOffset', 0)).reshape(-1, width)
        check(np.isfinite(arr).all(), 'Non-finite attribute')
        return arr


class Ramps:
    """Encode colours, including baked occlusion, using portable sRGB textures.

    Each painted patch has constant chromaticity. Its shade varies continuously
    along one row. This avoids dependence on a viewer's vertex colour support.
    """
    width = 512
    height = 2048
    stride = 14

    def __init__(self):
        self.rows = {}

    def coords(self, linear, faces):
        srgb = np.where(linear < .0031308, linear*12.92, 1.055*linear**(1/2.4)-.055)
        gain = srgb.max(1)
        hue = srgb/np.maximum(gain[:, None], 1.e-6)
        rounded = np.rint(hue*4096).astype(int)
        keys, inv = np.unique(rounded, axis=0, return_inverse=True)
        # A single R/G/B triplet may lie either side of a rounding boundary.
        # Match negligible differences before verifying the triangle charts.
        rows = []
        for key in keys:
            key = next((r for r in self.rows if np.max(np.abs(key-r)) < 2), tuple(key))
            rows.append(self.rows.setdefault(key, len(self.rows)))
        rows = np.array(rows)[inv.ravel()]
        check(not np.ptp(rows[faces], axis=1).any(), 'Need new colour chart for this mesh')
        return np.column_stack(((gain*(self.width-1)+.5)/self.width,
                                1-(rows+.5)*self.stride/self.height))

    def png(self):
        check(len(self.rows)*self.stride <= self.height, 'Too many material colours')
        atlas = np.zeros((self.height, self.width, 3), dtype='uint8')
        for key, row in self.rows.items():
            values = np.linspace(0,255,self.width)[:,None]*np.array(key)/4096
            atlas[row*self.stride:(row+1)*self.stride] = np.rint(values)
        data = BytesIO()
        Image.fromarray(atlas).save(data, 'PNG')
        return data.getvalue()


def vec(row):
    return '(' + ', '.join('%.9g' % x for x in row) + ')'


def array(rows, precision=7):
    fmt = '(' + ','.join(['%.' + str(precision) + 'g']*rows.shape[1]) + ')'
    return '[' + ','.join(fmt % tuple(row) for row in rows) + ']'


def ident(name):
    return re.sub('[^A-Za-z0-9_]', '_', name)


def material(mat):
    k = mat['extras']['spectorKind']
    name = ident(mat['name'])
    base = mat['pbrMetallicRoughness']
    alpha = base.get('baseColorFactor', (1,1,1,1))[3]
    coat = mat.get('extensions', {}).get('KHR_materials_clearcoat', {})
    path = '/' + ROOT + '/Looks/' + name
    texture = LOGO if k == 11 else PALETTE
    mask = (f'float inputs:opacity.connect = <{path}/Color.outputs:a>\n'
            f'float inputs:opacityThreshold = {mat["alphaCutoff"]}') if k == 11 else (
            f'float inputs:opacity = {alpha}')
    return f"""
    def Material "{name}"
    {{
        token outputs:surface.connect = <{path}/Surface.outputs:surface>
        def Shader "UV"
        {{
            uniform token info:id = "UsdPrimvarReader_float2"
            string inputs:varname = "st"
            float2 outputs:result
        }}
        def Shader "Color"
        {{
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @{texture}@
            token inputs:sourceColorSpace = "sRGB"
            float2 inputs:st.connect = <{path}/UV.outputs:result>
            token inputs:wrapS = "clamp"
            token inputs:wrapT = "clamp"
            float3 outputs:rgb
            float outputs:a
        }}
        def Shader "Surface"
        {{
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor.connect = <{path}/Color.outputs:rgb>
            color3f inputs:emissiveColor = {vec(mat.get('emissiveFactor', (0,0,0)))}
            float inputs:metallic = {base['metallicFactor']}
            float inputs:roughness = {base['roughnessFactor']}
            float inputs:clearcoat = {coat.get('clearcoatFactor', 0)}
            float inputs:clearcoatRoughness = {coat.get('clearcoatRoughnessFactor', 0)}
            {mask}
            token outputs:surface
        }}
    }}
"""


def scene(src):
    doc = src.doc
    ramps = Ramps()
    triangles = 0
    bounds = []
    names = set()

    def primitive(p, center):
        nonlocal triangles
        k = p['material']
        name = ident(doc['materials'][k]['name'])
        attr = p['attributes']
        xyz = src.array(attr['POSITION'])
        norm = src.array(attr['NORMAL'])
        idx = src.array(p['indices']).reshape(-1, 3)
        check(idx.max() < len(xyz) and xyz.shape == norm.shape, 'Mesh layout')
        check(np.max(np.abs(np.linalg.norm(norm, axis=1)-1)) < 1.e-4, 'Unit normals')
        world = xyz+center
        bounds.extend((world.min(0),world.max(0)))
        if k == 11:
            uv = src.array(attr['TEXCOORD_0']).copy()
            uv[:,1] = 1-uv[:,1]  # glTF upper-left to USD lower-left
            for mask in (world[:,0] < -.85, world[:,0] > .85, world[:,1] > 1.4):
                check(mask.any() and np.all(np.ptp(uv[mask], axis=0) > .99), 'Missing transfer')
        else:
            uv = ramps.coords(src.array(attr['COLOR_0']),idx)
        check(len(uv) == len(xyz) and uv.min() >= 0 and uv.max() <= 1, 'UV layout')
        triangles += len(idx)
        return f"""
        def Mesh "Part_{name}" (
            prepend apiSchemas = ["MaterialBindingAPI"]
        )
        {{
            rel material:binding = </{ROOT}/Looks/{name}>
            uniform bool doubleSided = true
            uniform token subdivisionScheme = "none"
            float3[] extent = [{vec(xyz.min(0))}, {vec(xyz.max(0))}]
            int[] faceVertexCounts = [{','.join(['3']*len(idx))}]
            int[] faceVertexIndices = [{','.join(map(str,idx.ravel()))}]
            point3f[] points = {array(xyz)}
            normal3f[] normals = {array(norm, 6)} (
                interpolation = "vertex"
            )
            texCoord2f[] primvars:st = {array(uv)} (
                interpolation = "vertex"
            )
        }}
"""

    def node(index, parent):
        n = doc['nodes'][index]
        name = ident(n['name'])
        check(name not in names and not {'rotation','matrix','scale'}.intersection(n), 'Node layout')
        names.add(name)
        offset = np.array(n.get('translation', (0.,0.,0.)))
        world = parent+offset
        payload = [f'\ndef Xform "{name}"\n{{\n']
        if index == 0:
            payload.append('def Scope "Looks"\n{\n')
            payload.extend(material(m) for m in doc['materials'])
            payload.append('}\n')
        else:
            payload.append(f'    double3 xformOp:translate = {vec(offset)}\n')
            payload.append('    uniform token[] xformOpOrder = ["xformOp:translate"]\n')
        if 'mesh' in n:
            payload.extend(primitive(p, world) for p in doc['meshes'][n['mesh']]['primitives'])
        payload.extend(node(i,world) for i in n.get('children',[]))
        return ''.join(payload)+'}\n'

    layer = f'''#usda 1.0
(
    defaultPrim = "{ROOT}"
    metersPerUnit = 1
    upAxis = "Y"
)
''' + node(0, np.zeros(3))
    check(triangles == doc['nodes'][0]['extras']['sourceTriangles'], 'Dropped triangles')
    check(all(f'{part}_{axle}{side}' in names for part in ('Hub','Wheel','Caliper')
              for axle in 'FR' for side in 'LR'), 'Incomplete wheels')
    dims = np.ptp(bounds, axis=0)
    check(np.all(np.abs(dims-[2.30332,1.47793,4.65493]) < .01) and
          abs(np.min(bounds,axis=0)[1]) < .001,'Bad scale or ground')
    print(f'{triangles} triangles, Y up, width/height/length {dims.round(5)} metres')
    return layer, {LOGO:src.logo, PALETTE:ramps.png()}


def package(path, entries):
    with zipfile.ZipFile(path,'w',allowZip64=False) as out:
        for name, blob in entries.items():
            info = zipfile.ZipInfo(name)
            start = out.fp.tell()+30+len(name.encode('ascii'))
            if start%64:
                fill = (-start-4)%64
                info.extra = struct.pack('<HH',0x1986,fill)+bytes(fill)
            out.writestr(info,blob,compress_type=zipfile.ZIP_STORED)
    with zipfile.ZipFile(path) as z, path.open('rb') as raw:
        check(z.namelist() == list(entries) and z.testzip() is None, 'Corrupt archive')
        for item in z.infolist():
            raw.seek(item.header_offset+26)
            length,extra = struct.unpack('<HH',raw.read(4))
            offset = raw.tell()+length+extra
            check(offset%64 == 0 and not item.compress_type, 'Unaligned or compressed entry')
            check(z.read(item.filename) == entries[item.filename], 'Payload mismatch')
            print(item.filename, item.file_size, 'bytes at', offset)


def export(source, destination, ascii_only=False):
    src_glb = Source(source)
    text, textures = scene(src_glb)
    check(set(re.findall(r'@([^@]+)@',text)) == set(textures), 'External assets')
    layer = text.encode('ascii')
    name = 'Comfort.usda'
    if not ascii_only:
        from pxr import Sdf, Usd, UsdGeom
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp)/name
            src.write_bytes(layer)
            name = 'Comfort.usdc'
            target = Path(tmp)/name
            check(Sdf.Layer.FindOrOpen(str(src)).Export(str(target)), 'USDC export')
            layer = target.read_bytes()
            check(layer.startswith(b'PXR-USDC'), 'USDC header')
    package(destination,{name:layer, **textures})
    if not ascii_only:
        stage = Usd.Stage.Open(str(destination.resolve()))
        check(stage.GetDefaultPrim().GetName() == ROOT and
              UsdGeom.GetStageMetersPerUnit(stage) == 1 and
              UsdGeom.GetStageUpAxis(stage) == 'Y', 'Stage metadata')
        triangles = 0
        for prim in stage.Traverse():
            if prim.IsA(UsdGeom.Mesh):
                mesh = UsdGeom.Mesh(prim)
                count = len(mesh.GetPointsAttr().Get())
                faces = mesh.GetFaceVertexCountsAttr().Get()
                valid, reason = mesh.ValidateTopology(mesh.GetFaceVertexIndicesAttr().Get(), faces, count)
                check(valid, reason)
                check(len(mesh.GetNormalsAttr().Get()) == count and
                      len(prim.GetAttribute('primvars:st').Get()) == count, 'Missing attributes')
                triangles += len(faces)
                check(prim.GetRelationship('material:binding').GetTargets(), 'Missing material')
            ref = prim.GetAttribute('inputs:file')
            if ref:
                asset = ref.Get()
                check(asset.resolvedPath.endswith('[' + asset.path + ']') and asset.path in textures,
                      'Unresolved texture')
        check(triangles == src_glb.doc['nodes'][0]['extras']['sourceTriangles'], 'USDC count')
        try:
            from pxr import UsdValidation
        except ImportError:
            print('No UsdValidation module in this OpenUSD build.')
        else:
            validators = UsdValidation.ValidationRegistry().GetOrLoadAllValidators()
            messages = UsdValidation.ValidationContext(validators).Validate(stage)
            print(len(validators), 'OpenUSD validators,', len(messages), 'messages')
            for msg in messages:
                print(msg.GetErrorAsString())
                check(msg.GetType() != UsdValidation.ValidationErrorType.Error, 'OpenUSD validation')
        print('Reopened with OpenUSD.')
    else:
        print('USDA fallback. No native OpenUSD or Quick Look validation in this mode.')
    print(destination, destination.stat().st_size, 'bytes')


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('source', type=Path)
    cli.add_argument('destination', type=Path)
    cli.add_argument('--ascii', action='store_true')
    args = cli.parse_args()
    export(args.source, args.destination, args.ascii)
