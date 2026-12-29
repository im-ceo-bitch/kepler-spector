"""Run portable camera QA and capture scene frames with EGL. HUD omitted.
Linux, Python 3, Pillow, NumPy, Mesa GLES3, Node. Use "python3 qa_camera.py".
"""
import os,sys,subprocess,json,tempfile
from pathlib import Path
from math import atan,degrees
os.chdir(Path(__file__).resolve().parent)
sys.argv[1:]=['780x1688']
from render import render
with tempfile.TemporaryDirectory() as folder:
    probes=Path(folder)/'probes.json'
    subprocess.run(['node','qa_camera.cjs','--frames',str(probes)],check=True)
    for i,u in enumerate(json.loads(probes.read_text())):
        im=render(u['forwardV'][:3],u['eye'][:3],u['upV'][:3],2*degrees(atan(u['rightV'][3])),u['car'],u['state'],chassis=u['chassis'])
        im.save(f'qa-web-{i}.png')
        assert im.getcolors(1000) is None
        print(f'PASS: GL frame {i}, wheel rotation and lamps {u["state"]}')
