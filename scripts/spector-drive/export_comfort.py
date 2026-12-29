"""Export SPECTOR Comfort and its wheel pivots as a self-contained glTF 2.0 binary.

python3 export_comfort.py DIRECTORY Comfort.glb
DIRECTORY contains raw or installed car.bin. Supply logo.png there or use the
original from this script's directory. Requires NumPy. Lighting is a static
daytime preset. The game controls lamp intensities and steering at run time.
"""
from pathlib import Path
import argparse
import json
import struct

import numpy as np


# The order matches scene.frag. Preserve these indices for animation tools.
# name, metallic, perceptual roughness, coat weight, coat roughness
FINISHES = [
    ('Trim and seals',        .04, .43, 0,   0),
    ('Pearl white',           .15, .27, .87, .105),
    ('Mirror and projector',  .83, .08, .55, .06),
    ('Polished alloy',        .83, .19, .33, .12),
    ('Tyre rubber',           0,   .63, 0,   0),
    ('Garnet reflector',      .26, .21, .74, .11),
    ('Rear position lamps',   .12, .18, .44, .09),
    ('Brake lights',          .09, .17, .45, .09),
    ('Left indicators',       .08, .19, .33, .11),
    ('Right indicators',      .08, .19, .33, .11),
    ('Headlamps',             .23, .14, .51, .09),
    ('SPECTOR transfer',      0,   .39, .25, .19),
    ('Privacy glass',         .13, .08, .78, .06),
    ('Heated rear glass',     .12, .09, .78, .06),
    ('Windshield',            .08, .07, .81, .05),
    ('Cabin upholstery',      0,   .68, 0,   0),
    ('Lamp brightwork',       .91, .16, .25, .10),
    ('Clear headlamp cover',  .04, .07, .91, .05),
    ('Tinted tail lamp cover',.03, .09, .88, .06),
]
OPACITY = {12: .65, 13: .69, 14: .47, 17: .135, 18: .18}
BODY_PIVOT = [0, .47, 0]
HALF_TRACK = .82236
HALF_BASE = 1.48096
RADIUS = .34888


def finish(k):
    name, metal, rough, coat, coat_rough = FINISHES[k]
    spec = {'metallicFactor': metal, 'roughnessFactor': rough}
    mat = {'name': name, 'pbrMetallicRoughness': spec, 'doubleSided': True,
           'extras': {'spectorKind': k}}
    if coat:
        mat['extensions'] = {'KHR_materials_clearcoat': {
            'clearcoatFactor': coat, 'clearcoatRoughnessFactor': coat_rough}}
    if k == 11:
        # The PNG contains black ink with transparent surroundings. The
        # transfer UV origin is already at the top left, as in glTF.
        spec['baseColorTexture'] = {'index': 0}
        mat.update(alphaMode='MASK', alphaCutoff=.45)
    if k in OPACITY:
        spec['baseColorFactor'] = [1, 1, 1, OPACITY[k]]
        mat['alphaMode'] = 'BLEND'
    if k == 6:
        mat['emissiveFactor'] = [.31, .006, .002]
    if k == 10:
        mat['emissiveFactor'] = [.50, .56, .63]
    return mat


def read_car(path):
    binary = path.read_bytes()
    if binary.startswith(b'SDD1'):
        from asset_layout import unpack
        binary = unpack('car.bin', binary)
    nv, ni = struct.unpack_from('<II', binary)
    if not nv or not ni or ni % 3 or 8 + nv*48 + ni*4 != len(binary):
        raise ValueError('Invalid car.bin layout')
    v = np.frombuffer(binary, '<f4', nv*12, offset=8).reshape(-1, 12).copy()
    ids = np.frombuffer(binary, '<u4', ni, offset=8+nv*48).reshape(-1, 3).copy()
    if ids.max() >= nv or not np.isfinite(v).all():
        raise ValueError('Invalid vertex data')
    if np.any(np.ptp(v[ids, 9], axis=1)):
        raise ValueError('Material changes within a triangle')
    if not np.isin(v[:, 9], np.r_[0:len(FINISHES), 100:100+len(FINISHES)]).all():
        raise ValueError('Unsupported Comfort material')
    # Game +Y forward, Z up -> glTF -Z forward, Y up, lengths in metres.
    for base in (0, 3):
        v[:, base+1], v[:, base+2] = v[:, base+2].copy(), -v[:, base+1].copy()
    # Mirror inserts reflect the surrounding scene in the engine. Supply
    # silver backing for standard viewers with only environment lighting.
    mirror = (v[:, 9] == 2) & (np.abs(v[:, 2]) < 1)
    v[mirror, 6:9] = [.78, .82, .86]
    rgb = np.clip(v[:, 6:9], 0, 1)
    v[:, 6:9] = np.where(rgb < .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)
    a, b, c = v[ids, :3].transpose(1, 0, 2)
    reverse = (np.cross(b-a, c-a)*v[ids, 3:6].sum(1)).sum(1) < 0
    ids[reverse] = ids[reverse, ::-1]
    return v, ids


def pad(data, fill=b'\0'):
    return data + fill*((-len(data)) % 4)


class Model:
    def __init__(self, logo):
        self.blob = bytearray()
        self.doc = {
            'asset': {'version': '2.0', 'generator': 'SPECTOR Drive / Comfort'},
            'scene': 0, 'scenes': [{'nodes': [0]}],
            'nodes': [], 'meshes': [], 'accessors': [], 'bufferViews': [],
            'materials': [finish(k) for k in range(len(FINISHES))],
            'textures': [{'source': 0, 'sampler': 0}],
            'samplers': [{'magFilter': 9729, 'minFilter': 9987, 'wrapS': 33071, 'wrapT': 33071}],
            'extensionsUsed': ['KHR_materials_clearcoat'],
        }
        self.doc['images'] = [{'name': 'SPECTOR', 'mimeType': 'image/png',
                               'bufferView': self.chunk(logo)}]

    def chunk(self, data, target=None):
        view = {'buffer': 0, 'byteLength': len(data), 'byteOffset': len(self.blob)}
        if target:
            view['target'] = target
        self.doc['bufferViews'].append(view)
        self.blob.extend(pad(data))
        return len(self.doc['bufferViews']) - 1

    def accessor(self, data, kind, bounds=False):
        if kind == 'SCALAR':
            # glTF reserves the maximum representable index for restart.
            dtype, component = ('<u2', 5123) if data.max() < 65535 else ('<u4', 5125)
            array = np.asarray(data, dtype=dtype).ravel()
            target = 34963
        else:
            component, target = 5126, 34962
            array = np.asarray(data, dtype='<f4')
        entry = {'bufferView': self.chunk(array.tobytes(), target), 'count': len(array),
                 'type': kind, 'componentType': component}
        if bounds:
            entry.update(min=array.min(0).tolist(), max=array.max(0).tolist())
        self.doc['accessors'].append(entry)
        return len(self.doc['accessors']) - 1

    def node(self, name, parent=None, **fields):
        nodes = self.doc['nodes']
        if parent is not None:
            nodes[parent].setdefault('children', []).append(len(nodes))
        nodes.append({'name': name, **fields})
        return len(nodes) - 1

    def mesh(self, node, v, faces, origin):
        primitives = []
        kinds = v[faces[:, 0], 9]
        for kind in np.unique(kinds):
            k = int(kind) % 100
            source, local = np.unique(faces[kinds == kind].ravel(), return_inverse=True)
            block = v[source]
            attrs = {'POSITION': self.accessor(block[:, :3] - origin, 'VEC3', bounds=True),
                     'NORMAL': self.accessor(block[:, 3:6], 'VEC3')}
            if k == 11:
                attrs['TEXCOORD_0'] = self.accessor(block[:, 10:12], 'VEC2')
            else:
                attrs['COLOR_0'] = self.accessor(block[:, 6:9], 'VEC3')
            primitives.append({'material': k, 'attributes': attrs,
                               'indices': self.accessor(local, 'SCALAR')})
        if not primitives:
            raise ValueError('Missing geometry for ' + self.doc['nodes'][node]['name'])
        entry = self.doc['nodes'][node]
        entry['mesh'] = len(self.doc['meshes'])
        self.doc['meshes'].append({'name': entry['name'], 'primitives': primitives})

    def write(self, path):
        self.doc['buffers'] = [{'byteLength': len(self.blob)}]
        js = pad(json.dumps(self.doc, separators=(',', ':'), allow_nan=False).encode(), b' ')
        with path.open('wb') as f:
            f.write(struct.pack('<4sIII4s', b'glTF', 2, 28+len(js)+len(self.blob), len(js), b'JSON'))
            f.write(js)
            f.write(struct.pack('<I4s', len(self.blob), b'BIN\0'))
            f.write(self.blob)


def export(src, path):
    v, ids = read_car(src/'car.bin')
    logo = src/'logo.png'
    if not logo.exists():
        logo = Path(__file__).with_name('logo.png')
    model = Model(logo.read_bytes())
    root = model.node('SPECTOR Comfort', extras={
        'units': 'metres', 'forward': '-Z', 'up': '+Y',
        'wheelbase': HALF_BASE*2, 'trackWidth': HALF_TRACK*2, 'rollingRadius': RADIUS,
        'sourceVertices': len(v), 'sourceTriangles': len(ids)})
    # Match the material and bounds in scene.vert. The brake calipers are
    # steered with the hubs and are siblings of the rotating wheel nodes.
    x, y, z, k = v[:, [0, 1, 2, 9]].T
    caliper = ((k == 0) & (abs(abs(x)-.87932) < .030) &
               (abs(z-np.sign(z)*HALF_BASE-.19224) < .050) & (abs(y-.38448) < .100))
    if caliper.sum() != 4*77 or np.any(np.ptp(caliper[ids].astype(int), axis=1)):
        raise ValueError('Unexpected caliper layout')
    x, z, k, caliper = (value[ids[:, 0]] for value in (x, z, k, caliper))
    assigned = np.zeros(len(ids), dtype=np.uint8)

    def attach(node, mask, origin):
        model.mesh(node, v, ids[mask], origin)
        assigned[mask] += 1

    body = model.node('Body', root, translation=BODY_PIVOT)
    attach(body, (k < 100) & ~caliper & ~np.isin(k, [11, 15, *OPACITY]), BODY_PIVOT)
    # Separate panes let renderers order transparent objects by distance.
    for key in [11, 15, *OPACITY]:
        for side in ([-1, 1] if key in (12, 17, 18) else [0]):
            mask = k == key
            if side:
                mask &= side*x > 0
            name = FINISHES[key][0] + {-1: ' L', 1: ' R', 0: ''}[side]
            if mask.any():
                centre = v[ids[mask].ravel(), :3].mean(0, dtype=float)
                sub = model.node(name, body, translation=(centre-BODY_PIVOT).tolist())
                attach(sub, mask, centre)
    for side, sx in [('L', -1), ('R', 1)]:
        for axle, sz in [('F', -1), ('R', 1)]:
            label = axle + side
            pivot = [sx*HALF_TRACK, RADIUS, sz*HALF_BASE]
            region = (sx*x > 0) & (sz*z > 0)
            hub = model.node('Hub '+label, root, translation=pivot,
                             extras={'steerable': axle == 'F', 'steerAxis': '-Y'})
            wheel = model.node('Wheel '+label, hub, extras={'forwardSpinAxis': '-X'})
            attach(wheel, region & (k >= 100), pivot)
            attach(model.node('Caliper '+label, hub), region & caliper, pivot)
    if not np.all(assigned == 1):
        raise ValueError('Every source triangle must be exported exactly once')
    model.write(path)
    print(f'{path}: {len(ids)} triangles, {len(model.doc["meshes"])} meshes, {path.stat().st_size} bytes')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    export(args.directory, args.output)
