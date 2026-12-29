"""Install generated models and Metal shader into the iOS project."""
from pathlib import Path
from PIL import Image
import shutil, hashlib
S=Path(__file__).resolve().parent
R=S.parents[1]
D=R/'Spector/Resources/SpectorDrive'
D.mkdir(exist_ok=True,parents=True)
for name in ['car.bin','road.bin','oasis.bin','canyon.bin','noise.rgba','shade.rg','stone.rgba','horn.wav']:
 shutil.copyfile(S/name,D/name)
for name in ('logo','sign','reflection'):
 with Image.open(S/(name+'.png')) as im:
  (D/(name+'.rgba')).write_bytes(im.convert('RGBA').tobytes())
shutil.copyfile(S/'SpectorDrive.metal', R/'Spector/Features/SpectorDrive.metal')
files=['car.bin','road.bin','canyon.bin','oasis.bin','noise.rgba','shade.rg','logo.rgba','sign.rgba','reflection.rgba','stone.rgba','horn.wav']
(D/'SHA256SUMS').write_text(''.join(hashlib.sha256((D/f).read_bytes()).hexdigest()+'  '+f+'\n' for f in files))
