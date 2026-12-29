"""Prepare phase-aligned engine orders and seamless asphalt/air grains.
Input is the original SPECTOR-Comfort.wav sound design sketch (48 kHz stereo).
The iOS target ships the resulting bank, never a recording of a scripted run.
"""
from pathlib import Path
import sys, wave
import numpy as np
from scipy.signal import butter, sosfiltfilt, resample_poly
ROOT = Path(__file__).resolve().parents[2]
RES = ROOT/'Spector/Resources/SpectorDrive'

def read(file, rate):
    with wave.open(str(file), 'rb') as f:
        assert f.getframerate() == rate and f.getsampwidth() == 2
        return np.frombuffer(f.readframes(f.getnframes()),'<i2').reshape(-1,f.getnchannels()).astype(float)/32768

def scaled(x, rms):
    x=x-x.mean()
    return np.clip(x*(rms/np.std(x)),-.98,.98)

def bank(source, output):
    a=read(source,48000)
    assert a.shape==(768000,2), 'Use the uncompressed 16-second Comfort sketch'
    content=[]
    # For each two-revolution crank cycle, preserve the measured order envelope
    # while phase-aligning cylinders. A common phase keeps crossfades coherent.
    phase=np.linspace(0,2*np.pi,1024,endpoint=False)
    window=np.hanning(9600)
    t=(np.arange(len(window))-4800)/48000
    for j,(time,firing,slope) in enumerate([(1.15,59,3),(3.16,87,22),(4.07,111,30),(6.82,122,15),(4.85,129,10)]):
        s=int(time*48000)
        sample=a[s-4800:s+4800].mean(axis=1)
        order=2*np.pi*(firing*t+.5*slope*t*t)/4
        harmonics=np.arange(1,41)
        gains=np.abs(np.exp(1j*np.outer(harmonics,order))@(window*sample))
        gains/=gains[3]
        # Keep the original engine's warm fundamental; add quiet intake and
        # combustion detail for small speakers when the engine is under load.
        gains=np.minimum(gains,.16/np.sqrt(harmonics/4))
        gains[3]=1
        gains[[1,5,7,11,15,19,23,27]] += [.052,.046,.17,.093,.046,.024,.015,.009]
        gains[1::2]*=.85
        if j==0:gains[[1,5]]+=[.26,.22]
        gains[7:]*=.86+j*.18
        cycle=sum(g*np.cos(n*phase+n*n*.127) for n,g in zip(harmonics,gains))
        content.append(scaled(cycle,.305))
    # Repurpose residual road texture and air after throttle lift. Equal-power
    # tail-to-head wrap. The two channels and sources run at different rates.
    for ch,bounds in enumerate(((185,5000),(125,1500),(1100,7600))):
        piece=a[480000:592000,ch%2]
        sos=butter(3,bounds,btype='bandpass',fs=48000,output='sos')
        x=resample_poly(sosfiltfilt(sos,piece),1,3)[1100:1100+32768+2048]
        theta=np.linspace(0,np.pi/2,2048)
        x[:2048]=x[:2048]*np.sin(theta)+x[-2048:]*np.cos(theta)
        content.append(scaled(x[:32768],.20))
    horn=read(RES/'horn.wav',44100)[:,0]
    content.append(resample_poly(horn,160,147))
    pcm=np.round(np.clip(np.concatenate(content),-.999,.999)*32767).astype('<i2')
    assert len(pcm)==1024*5+3*32768+19200
    output.write_bytes(b'SD01'+pcm.tobytes())

if __name__=='__main__':
    bank(sys.argv[1],Path(sys.argv[2]) if len(sys.argv)>2 else RES/'comfort.sdb')
