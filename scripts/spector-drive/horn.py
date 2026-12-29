"""A short original dual-diaphragm horn effect for a button press."""
import math, wave, struct
with wave.open('horn.wav','wb') as f:
 f.setparams((1,2,44100,0,'NONE','NONE'))
 def diaphragm(t,frequency):
  phi=2*math.pi*frequency*(t+.0006*(math.exp(-95*t)-1))
  return math.tanh(1.55*math.sin(phi)+.42*math.sin(2*phi)+.2*math.sin(3*phi))
 for i in range(17640):
  t=i/44100
  env=(1-math.exp(-t*182))*math.exp(-max(0,t-.245)*38)
  signal=diaphragm(t,413)+.84*diaphragm(t,518)
  f.writeframesraw(struct.pack('<h',int(10600*env*signal)))
