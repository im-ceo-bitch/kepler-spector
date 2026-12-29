"""Install generated models and Metal shader into the iOS project."""
from pathlib import Path
from PIL import Image
import shutil, hashlib
S=Path(__file__).resolve().parent
R=S.parents[1]
D=R/'Spector/Resources/SpectorDrive'
D.mkdir(exist_ok=True,parents=True)
for name in ['car.bin','road.bin','oasis.bin','canyon.bin','noise.rgba','shade.rg','stone.rgba','horn.wav','road.runs','canyon.runs','oasis.runs']:
 shutil.copyfile(S/name,D/name)
for name in ('logo','sign','reflection'):
 with Image.open(S/(name+'.png')) as im:
  (D/(name+'.rgba')).write_bytes(im.convert('RGBA').tobytes())
shutil.copyfile(S/'SpectorDrive.metal', R/'Spector/Features/SpectorDrive.metal')
from asset_layout import install
install(D)
