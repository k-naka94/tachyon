"""Draws every sound in the app from scratch, so there is nothing to license.
All of it sits in A major with an open fifth, so any sound can play over the orbit."""
import numpy as np, wave, sys, os
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','sounds'); rng=np.random.default_rng(7)
def save(name,x,rate,peak):
    x=x/np.abs(x).max()*peak; d=(x*32767+(rng.random(x.shape)-rng.random(x.shape))*.5).round().astype('<i2')
    with wave.open(f'{OUT}/{name}.wav','wb') as w: w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate); w.writeframes(d.tobytes())
def noise(n,rate,shape):            # noise with a chosen spectrum; repeats without a seam
    f=np.fft.rfftfreq(n,1/rate); return np.stack([np.fft.irfft(shape(f)*np.exp(2j*np.pi*rng.random(len(f))),n) for _ in range(2)],1)
def bump(c,w): return lambda f: np.exp(-(np.log2(np.maximum(f,1)/c)/w)**2)
def norm(x): return x/np.sqrt((x**2).mean())
# ---- orbits: loops, so every movement fits a whole number of times ----
R=24000; L=14; n=R*L; t=np.arange(n)/R
def lfo(k,ph=0): return np.sin(2*np.pi*(k*t/L+ph))
def tone(hz,level,k,ph,spread=.25):
    hz=round(hz*L)/L; drift=.9*lfo(1,ph)              # slow chorus between the ears
    a=level*(.72+.28*lfo(k,ph)); pan=spread*lfo(2,ph+.3)
    return np.stack([a*(1-pan)*np.sin(2*np.pi*hz*t+drift),a*(1+pan)*np.sin(2*np.pi*hz*t-drift+.6)],1)
pan=.38*lfo(2)[:,None]*np.array([[1,-1]])
air=norm(noise(n,R,bump(620,.75)))*(.62+.38*lfo(2,.25))[:,None]*(1+pan)
light=tone(220,.50,2,0)+tone(329.6,.34,3,.2)+tone(440,.13,2,.55)+tone(659.3,.07,3,.8)+tone(110,.34,1,.4)+air*.085
save('orbit-light',light,R,.30)
low=norm(noise(n,R,bump(170,.7)))*(.6+.4*lfo(4,.1))[:,None]*(1+pan)
beat=(.70+.30*lfo(4))[:,None]                          # the turning is felt more than heard
heavy=(tone(55,.62,1,.1,.05)+tone(110,.66,2,.35,.12)+tone(165,.30,2,.6)+tone(82.5,.28,1,.7,.05))*beat
heavy=np.tanh(heavy*.9)+low*.11+tone(277.2,.045,3,.15)
save('orbit-heavy',heavy,R,.42)
# ---- one-shots ----
S=48000
def span(s): return np.arange(int(S*s))/S
def sweep(x,f0,f1,width):           # moving band of noise, made from overlapping grains
    n=len(x); N=2048; H=512; win=np.hanning(N); y=np.zeros(n+N); f=np.fft.rfftfreq(N,1/S)
    for i in range(0,n-N,H):
        c=f0*(f1/f0)**(i/(n-N)); y[i:i+N]+=np.fft.irfft(np.fft.rfft(x[i:i+N]*win)*np.exp(-(np.log2(np.maximum(f,1)/c)/width)**2))*win
    return y[:n]
def glass(hz,T,decay,level,at=0,bright=1):
    t=span(T); k=np.maximum(t-at,0); on=(t>=at)*(1-np.exp(-k/.0035))
    parts=[(1,1,1),(2.0,.30*bright,.55),(2.756,.16*bright,.34),(5.40,.05*bright,.16)]
    return level*on*sum(a*np.exp(-k/(decay*d))*np.sin(2*np.pi*hz*m*k) for m,a,d in parts)
def room(x,T,wet,length=1.5):       # a soft, dark space around the sound
    n=int(S*T); t=span(length); out=np.zeros((n,2)); dry=x if x.ndim==2 else np.stack([x,x],1); m=min(n,len(dry)); out[:m]+=dry[:m]
    for c in range(2):
        ir=rng.standard_normal(len(t))*np.exp(-t/(length/5.5)); F=np.fft.rfft(ir,2*n+len(t)); f=np.fft.rfftfreq(2*n+len(t),1/S)
        F*=1/(1+(f/3200)**2)*(f/(f+180)); w=np.fft.irfft(np.fft.rfft(dry[:,c],2*n+len(t))*F)[:n]; out[:,c]+=w/np.abs(w).max()*np.abs(dry).max()*wet
    fade=int(S*.08); out[-fade:]*=np.linspace(1,0,fade)[:,None]**2; return out
# send: drawn in, then a soft landing. Ends on the fifth, which leaves it open.
T=1.25; t=span(T); hit=.50
x=sweep(rng.standard_normal(len(t)),420,2900,.55); x=x/np.abs(x).max()*np.where(t<hit,(t/hit)**2.4,np.exp(-(t-hit)/.045))*.50
ph=2*np.pi*np.cumsum(np.where(t<hit,165*2**(1.0*(t/hit)**2),330))/S; x+=.20*np.sin(ph)*np.where(t<hit,(t/hit)**2,np.exp(-(t-hit)/.05))
k=np.maximum(t-hit,0); x+=(t>=hit)*.62*np.sin(2*np.pi*(58*k+46*.05*(1-np.exp(-k/.05))*1.6))*np.exp(-k/.13)*(1-np.exp(-k/.003))
x+=glass(659.3,T,.30,.17,hit+.015,.7)
save('send',room(x,1.7,.22),S,.50)
# done: the same note, answered. Fifth, then home, with the third arriving last.
T=2.1; x=glass(659.3,T,.42,.30,0,.8)+glass(880,T,.75,.40,.115,.7)+glass(1108.7,T,.55,.13,.20,.5)+glass(440,T,.8,.17,.115,.3)
save('done',room(x,2.6,.34,1.9),S,.42)
# back: two soft notes stepping down, with a breath outwards.
T=1.0; t=span(T); x=glass(659.3,T,.20,.26,0,.4)+glass(493.9,T,.34,.28,.13,.3)
b=sweep(rng.standard_normal(len(t)),1900,380,.5); x+=b/np.abs(b).max()*.13*np.exp(-((t-.13)/.13)**2)
save('back',room(x,1.4,.24),S,.36)
# arrive: someone is offering something. One clear note and its octave.
T=1.3; x=glass(440,T,.34,.28,0,.5)+glass(659.3,T,.55,.30,.14,.5)
save('offer',room(x,1.8,.28),S,.36)
# pull: the layer that builds up during a longer transfer. It is played slower at first, a fourth
# down, and rises to this pitch at the end, where `done` picks up the same notes.
L=8; n=R*L; t=np.arange(n)/R; pan=.3*lfo(1)[:,None]*np.array([[1,-1]])
draw=norm(noise(n,R,bump(1150,.45)))*(.6+.4*lfo(8,.1))[:,None]*(1+pan)
pull=(tone(220,.30,1,.3,.1)+tone(440,.42,2,0)+tone(659.3,.34,2,.5)+tone(880,.10,3,.2))*(.80+.20*lfo(16))[:,None]
save('pull',pull+draw*.12,R,.34)
