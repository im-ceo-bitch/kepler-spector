#!/usr/bin/env python3
"""Exercise the actual Comfort vertex path, including normals, in Mesa GLES 3.
Run with Python 3, NumPy and Pillow on a machine with libEGL and libGLESv2.
No files are written. This does not replace compiling Metal with Xcode.
"""
import ctypes as C
from math import cos, sin, atan2
from pathlib import Path
import os
import sys

import numpy as np

os.environ["SPECTOR_PREVIEW_BUNDLE"] = "1"
sys.argv[1:] = ["490x400"]
import render as gl
from metal import generate

root = Path(__file__).resolve().parent
metal = generate()
assert metal == (root/"SpectorDrive.metal").read_text()
assert metal == (root.parents[1]/"Spector/Features/SpectorDrive.metal").read_text()


half_track,half_base,radius,clearance=[
    (.82236,1.48096,.34888,.042),(.75955,1.3875,.331,.023),
    (.801799,1.432468,.32932,.012),(.799988,1.341858,.3830975,.032)][gl.SLOT]
def check_raster():
    # A change in steering alone must move only the front wheels.
    def frame(steer, pitch=0, roll=0, brake=0):
        return np.asarray(gl.frame(y=100, angle=100, radius=6.5, height=1.55, pitch=7,
                                   hfov=54, chassis=(steer, pitch, roll, 0), spin=0,
                                   brake=brake), dtype=np.int16)
    base = frame(0)
    motion = np.max(np.abs(frame(.39) - base), axis=2) > 5
    assert np.count_nonzero(motion) > 500
    assert not motion[:, gl.w // 2:].any()
    tilt = np.max(np.abs(frame(0, -.029, -.035) - base), axis=2) > 5
    assert np.count_nonzero(tilt) > np.count_nonzero(motion)
    if not gl.SLOT: assert np.count_nonzero(frame(0, brake=1)[:, :, 0] - base[:, :, 0] > 8) > 20
    def lights(angle, head=1, turn=0, brake=0):
        return np.asarray(gl.frame(y=112,angle=angle,radius=6.4,height=1.15,pitch=4.6,
                          hfov=44,chassis=(0,0,0,head),spin=0,turn=turn,brake=brake),dtype=np.int16)[:,:,:3]
    dark, low, high = (lights(180,head=i) for i in range(3))
    assert ((low-dark)[:,:,2]>20).sum()>40
    assert ((high-low)[:,:,2]>10).sum()>40
    rear = lights(0)
    assert ((lights(0,brake=1)-rear)[:,:,0]>35).sum()>125
    for a,off in [(0,rear),(180,low)]:
        l,r,h = [(lights(a,turn=i)-off)[:,:,1]>40 for i in (-1,1,2)]
        print(a, "indicators L / R",l.sum(), r.sum())
        assert min(l.sum(),r.sum())>15
        assert not np.logical_and(l,r).any()
        assert np.array_equal(h,np.logical_or(l,r))
        assert (np.nonzero(l)[1].mean()<np.nonzero(r)[1].mean()) == (a==0)
    print('PASS: low and high beam, brake lamps, independent left/right indicators and hazards, front and rear.')
    assert gl.glerr() == 0


def read_vertices():
    # Read the uploaded buffer. The input is the same mesh as in the draw call.
    vao, _ = gl.assets["car"]
    gl.bindVAO(vao)
    vbo = gl.I()
    get_attr(0, 0x889F, C.byref(vbo))  # GL_VERTEX_ATTRIB_ARRAY_BUFFER_BINDING
    gl.bindBuf(0x8892, vbo.value)
    nbytes = gl.I()
    get_buffer(0x8892, 0x8764, C.byref(nbytes))  # GL_BUFFER_SIZE
    assert nbytes.value > 0 and nbytes.value % 48 == 0
    return read_back(0x8892, nbytes.value, 12)


def read_back(target, nbytes, columns):
    data = map_buffer(target, 0, nbytes, 1)  # GL_MAP_READ_BIT
    assert data, hex(gl.glerr())
    result = np.frombuffer(C.string_at(data, nbytes), '<f4').reshape(-1, columns)
    assert unmap_buffer(target)
    return result


def capture(steer, pitch, roll, spin):
    for uniform, values in (
        (b'eye', (0, -7, 2, gl.SLOT)), (b'forwardV', (0, 1, 0, 0)),
        (b'rightV', (1, 0, 0, 1)), (b'upV', (0, 0, 1, 1)),
        (b'car', (0, 0, 1, 0)), (b'state', (cos(spin), sin(spin), 0, 0)),
        (b'chassis', (steer, pitch, roll, 0)),
    ):
        index = gl.loc(gl.p, uniform)
        assert index >= 0
        gl.v4(index, 1, (gl.F*4)(*values))
    start(0)  # GL_POINTS
    gl.drawArrays(0, 0, len(vertices))
    end()
    assert gl.glerr() == 0
    return read_back(output, len(vertices) * 24, 6)


def check_pose(steer, pitch, roll, spin):
    mesh = capture(steer, pitch, roll, spin)
    assert np.isfinite(mesh).all()
    position = mesh[:, :3]
    normal = mesh[:, 3:]
    # Recover rigid body transform independently, including orientation signs.
    limit = clearance / max(clearance, 1.481*abs(pitch) + .95*abs(roll))
    a = atan2(pitch*limit, 1)
    b = atan2(roll*limit, 1)
    Rx = np.array([[1, 0, 0], [0, cos(a), -sin(a)], [0, sin(a), cos(a)]])
    Ry = np.array([[cos(b), 0, sin(b)], [0, 1, 0], [-sin(b), 0, cos(b)]])
    origin = np.array([0, 0, .47])
    body = ~(rolling | caliper)
    want = origin + (vertices[body, :3] - origin) @ (Ry @ Rx).T
    np.testing.assert_allclose(position[body], want, atol=2e-6)
    np.testing.assert_allclose(normal[body], vertices[body, 3:6] @ (Ry @ Rx).T, atol=2e-6)
    assert position[body, 2].min() > .05
    for side in [-1, 1]:
        for axle in [-1, 1]:
            quadrant = (vertices[:, 0]*side > 0) & (vertices[:, 1]*axle > 0)
            hub = np.array([side*half_track, axle*half_base, radius])
            angle = atan2(2*half_base*sin(steer), 2*half_base*cos(steer)-hub[0]*sin(steer)) if axle > 0 else 0
            yaw = np.array([[cos(angle), sin(angle), 0], [-sin(angle), cos(angle), 0], [0, 0, 1]])
            wheel = np.array([[1, 0, 0], [0, cos(spin), sin(spin)], [0, -sin(spin), cos(spin)]])
            for segment, transform in ((caliper, yaw), (rolling, yaw @ wheel)):
                mask = segment & quadrant
                assert mask.any()
                expected = hub + (vertices[mask, :3]-hub) @ transform.T
                np.testing.assert_allclose(position[mask], expected, atol=3e-6)
                np.testing.assert_allclose(normal[mask], vertices[mask, 3:6] @ transform.T, atol=3e-6)
            # 72 tread segments and circumferential grooves in car.py.
            assert abs(position[rolling & quadrant, 2].min()) < (.003 if gl.SLOT else .0008)


if __name__ == "__main__":
    check_raster()
    get_attr = gl.fn(gl.G, 'glGetVertexAttribiv', None, [gl.U, gl.U, C.POINTER(gl.I)])
    get_buffer = gl.fn(gl.G, 'glGetBufferParameteriv', None, [gl.U, gl.U, C.POINTER(gl.I)])
    map_buffer = gl.fn(gl.G, 'glMapBufferRange', gl.P, [gl.U, C.c_ssize_t, C.c_ssize_t, gl.U])
    unmap_buffer = gl.fn(gl.G, 'glUnmapBuffer', gl.B, [gl.U])
    vertices = read_vertices()
    rolling = (vertices[:, 9] >= 100) & (vertices[:, 9] < 200)
    # This unique grey paint in car.py identifies the non-rotating brake calipers
    # independently of the shader's geometric mask.
    caliper = np.max(abs(vertices[:, 6:9] - np.array([85, 88, 97]) / 255), axis=1) < 1e-5
    if gl.SLOT:
        caliper = vertices[:,9] >= 200
        assert np.count_nonzero(caliper)>0
    else:
        assert caliper.sum() == 4*77 and not (caliper & rolling).any()

    capture_fields = gl.fn(gl.G, 'glTransformFeedbackVaryings', None, [gl.U, gl.I, C.POINTER(gl.S), gl.U])
    bind_output = gl.fn(gl.G, 'glBindBufferBase', None, [gl.U, gl.U, gl.U])
    start = gl.fn(gl.G, 'glBeginTransformFeedback', None, [gl.U])
    end = gl.fn(gl.G, 'glEndTransformFeedback', None, [])
    gl.useProgram(0)
    capture_fields(gl.p, 2, (gl.S*2)(b'P', b'N'), 0x8C8C)  # GL_INTERLEAVED_ATTRIBS
    gl.link(gl.p)
    linked = gl.I()
    gl.getProgram(gl.p, 0x8B82, C.byref(linked))
    assert linked.value
    gl.useProgram(gl.p)
    output = 0x8C8E  # GL_TRANSFORM_FEEDBACK_BUFFER
    buffer = gl.U()
    gl.genBuf(1, C.byref(buffer))
    gl.bindBuf(output, buffer)
    gl.bufferData(output, len(vertices)*24, None, 0x88E9)
    bind_output(output, 0, buffer)
    gl.enable(0x8C89)  # GL_RASTERIZER_DISCARD
    check_pose(0, 0, 0, 0)
    for i in range(16):
        sign = lambda bit: 1 if i & (1 << bit) else -1
        check_pose(sign(0)*.44, sign(1)*.029, sign(2)*.035, i*.374)
    print("PASS: GLES 3 raster checks, 17 poses x", len(vertices),
          "vertices incl. wheel contact, Ackermann steering, brakes, suspension and normals.")
    print("PASS: GLSL-to-Metal source parity, no native Metal runtime in this test.")
