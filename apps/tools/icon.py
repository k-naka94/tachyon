import numpy as np, sys
from PIL import Image, ImageFilter
N=2048                       # working size, reduced at the end
Y,X=np.mgrid[0:N,0:N].astype(np.float32); X=(X+.5)/N; Y=(Y+.5)/N
def sm(a,b,x): t=np.clip((x-a)/(b-a),0,1); return t*t*(3-2*t)
rng=np.random.default_rng(4)
def hexc(h): return (np.array([int(h[i:i+2],16) for i in(1,3,5)])/255)**2.2
DEEP,ROYAL,LILAC,WHITE=hexc('#2a1160'),hexc('#6a35d6'),hexc('#b795ff'),hexc('#f6f0ff')
def ramp(v):                 # brightness to purple light
    v=np.clip(v,0,1.6)[...,None]
    return DEEP*np.minimum(v*2.2,1)*.9+ROYAL*sm(.15,.7,v)*1.1+LILAC*sm(.5,1.05,v)*.9+WHITE*sm(.85,1.5,v)*.9
def rings(r):                # fine streaks along the disc
    k=np.interp(r,np.linspace(0,1,90),np.convolve(rng.random(92),[.25,.5,.25],'valid')); return .45+.8*k
def hole(cx,cy,R,tilt=-.14):
    c,s=np.cos(tilt),np.sin(tilt); dx,dy=X-cx,Y-cy; x=(dx*c+dy*s)/R; y=(-dx*s+dy*c)/R
    d=np.hypot(x,y); light=np.zeros((N,N),np.float32)
    dop=np.clip(1.05-.38*x/1.6,.35,1.7)                       # one side brighter
    # lensed far side of the disc, wrapped round the globe
    a=d+.10*np.clip(y,0,1); halo=np.exp(-np.maximum(a-1.03,0)/.17)*sm(.97,1.04,d)
    light+=halo*.95*rings(np.clip((d-1)/.9,0,1))*dop*np.where(y<0,1,.72)
    light+=1.5*np.exp(-((d-1.035)/.022)**2)*dop                # thin bright edge
    back=(light*sm(.965,1.0,d))
    # near side of the disc, crossing in front
    e=np.hypot(x,(y-.10)/.25); front=sm(1.0,1.16,e)*np.exp(-np.maximum(e-1.14,0)/.42)*sm(-.02,.10,y-.10+.03)
    side=sm(1.0,1.16,e)*np.exp(-np.maximum(e-1.14,0)/.42)*sm(.98,1.1,d)
    disc=np.maximum(front,side)*rings(np.clip((e-1)/1.4,0,1))*dop*1.25
    return back,disc,d
def page(path,width,tex=2100):    # a sheet whose lower end is drawn out into the hole
    u=np.linspace(-1,1,tex); v=np.linspace(0,1,tex*2); U,V=np.meshgrid(u,v)
    cx,cy,nx,ny=path(V); w=width(V); x=cx+nx*U*w/2; y=cy+ny*U*w/2
    # look of the sheet
    ratio=1.0
    shade=.74-.22*V+.17*np.cos((U*.9+V*1.5)*3.1)+.22*np.exp(-((U+.5-V*.8)/.13)**2)
    col=shade[...,None]*np.array([.93,.94,1.0])
    t=V/FLAT                                                     # 0..1 on the readable part
    for k,(yy,ln) in enumerate([(.30,.62),(.45,.62),(.60,.62),(.75,.30)]):
        m=sm(.028,.018,np.abs(t-yy))*sm(.66,.63,np.abs(U))*(U<-.64+ln*2.05)
        col=col*(1-m[...,None]*.62)+m[...,None]*.62*np.array([.20,.13,.36])
    edge=sm(.93,.99,np.abs(U)); col=col+edge[...,None]*.16
    alpha=np.ones_like(U)
    # rounded top corner on the left, folded corner on the right
    f=.30; fx=(1-U)/2*ASPECT; fy=t; cut=(fx+fy)<f*.9; alpha[cut&(t<1)]=0
    fold=(fx<f*.9)&(fy<f*.9)&~cut
    col[fold]=np.array([.60,.58,.74])*(.75+.5*(fx+fy)[fold][:,None])
    qx=(U+1)/2*ASPECT; rr=.10; co=(qx<rr)&(fy<rr)&(np.hypot(qx-rr,fy-rr)>rr); alpha[co]=0
    purple=sm(.42,1,V)[...,None]; col=col*(1-purple*.55)+purple*.55*np.array([.66,.46,1.0])
    alpha=alpha*sm(1.0,.80,V)
    M=N; xi=(x*M).astype(int).ravel(); yi=(y*M).astype(int).ravel(); ok=(xi>=0)&(xi<M)&(yi>=0)&(yi<M)
    idx=(yi*M+xi)[ok]; cnt=np.bincount(idx,minlength=M*M); out=np.stack([np.bincount(idx,(col[...,c].ravel())[ok],M*M) for c in range(3)],-1)
    al=np.bincount(idx,alpha.ravel()[ok],M*M); q=np.maximum(cnt,1)
    return (out/q[:,None]).reshape(M,M,3).clip(0,1)**2.2,(al/q).reshape(M,M)
def bez(p0,p1,p2,p3):
    P=[np.array(p,float) for p in(p0,p1,p2,p3)]
    def f(V):
        a=1-V; B=(a**3,3*a*a*V,3*a*V*V,V**3); D=(-3*a*a,3*a*a-6*a*V,6*a*V-3*V*V,3*V*V)
        x=sum(b*p[0] for b,p in zip(B,P)); y=sum(b*p[1] for b,p in zip(B,P)); dx=sum(b*p[0] for b,p in zip(D,P)); dy=sum(b*p[1] for b,p in zip(D,P))
        n=np.hypot(dx,dy)+1e-6; return x,y,dy/n,-dx/n
    return f
FLAT=.58; ASPECT=.86
def squircle(m=.047,r=.225):
    q=np.maximum(np.abs(np.stack([X-.5,Y-.5]))-(.5-m-r),0); d=np.hypot(q[0],q[1])-r
    return sm(.0009,-.0009,d),d
def build(name,cx,cy,R,path,w0,pw,tilt,full=False):
    back,disc,d=hole(cx,cy,R,tilt); body,sd=squircle()
    if full: body=np.ones((N,N)); sd=-body               # to the edges, as an iPhone wants it
    img=np.ones((N,N,3))*hexc('#0b0910')+hexc('#2a1a4d')*(.55*np.exp(-((X-cx)**2+(Y-cy)**2)/.11))[...,None]
    img*=sm(.985,1.0,d)[...,None]                              # the black globe
    img+=ramp(back)
    wd=lambda V: w0*(.045+.955/(1+np.exp((V-.66)*pw)))*(1+.04*np.cos(V*9))
    pc,pa=page(path,wd)
    img=img*(1-np.clip(disc*1.4,0,1)[...,None])+ramp(disc)
    blur=lambda a,s: np.asarray(Image.fromarray((a*255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(s*N)),np.float32)/255
    sh=blur(np.roll(pa,(int(.018*N),int(-.008*N)),(0,1)),.016)   # shadow under the page
    img*=(1-.62*sh*(1-pa))[...,None]
    img=img*(1-pa[...,None])+pc*pa[...,None]
    edge=sm(-.0062,-.0045,sd)*sm(.0009,-.0009,sd); img+=edge[...,None]*(.30-.22*Y)[...,None]
    img=np.clip(img,0,None); img=img/(1+np.maximum(img-.75,0)*.6)
    o=np.clip(img,0,1)**(1/2.2)+(rng.random((N,N,1))-.5)/255
    a=np.concatenate([np.clip(o,0,1),body[...,None]],-1)
    im=Image.fromarray((a*255+.5).astype(np.uint8),'RGBA').resize((1024,1024),Image.LANCZOS); im.save(f'{name}.png'); return im
V=[('a',.5,.545,.325,bez((.50,.125),(.50,.36),(.50,.50),(.50,.70)),.33,15,-.12),
   ('b',.48,.545,.325,bez((.665,.165),(.585,.36),(.60,.60),(.415,.63)),.33,14,-.16),
   ('c',.5,.54,.33,bez((.405,.17),(.475,.38),(.60,.52),(.50,.68)),.36,14,.13)]
if sys.argv[1:]==['apple']:
    # The chosen icon for the iPhone and Mac apps.
    import json,os
    out=os.path.join(os.path.dirname(os.path.abspath(__file__)),'../apple/Tachyon/Assets.xcassets'); app=out+'/AppIcon.appiconset'; os.makedirs(app,exist_ok=True)
    phone=build('/tmp/phone',*V[1][1:],full=True).convert('RGB'); m=int(.047*1024)
    phone.crop((m,m,1024-m,1024-m)).resize((1024,1024),Image.LANCZOS).save(app+'/phone.png')
    mac=Image.new('RGBA',(1024,1024)); small=build('/tmp/mac',*V[1][1:]).resize((908,908),Image.LANCZOS); mac.paste(small,(58,58),small)
    images=[dict(filename='phone.png',idiom='universal',platform='ios',size='1024x1024')]
    for n in(16,32,128,256,512):
        for k in(1,2):
            f=f'mac-{n*k}.png'; mac.resize((n*k,n*k),Image.LANCZOS).save(f'{app}/{f}'); images.append(dict(filename=f,idiom='mac',scale=f'{k}x',size=f'{n}x{n}'))
    info=dict(author='xcode',version=1)
    json.dump(dict(images=images,info=info),open(app+'/Contents.json','w'),indent=2); json.dump(dict(info=info),open(out+'/Contents.json','w'),indent=2); sys.exit()
ims=[build(*v) for v in V]
S=Image.new('RGB',(1560,760),(42,44,49))
for i,im in enumerate(ims):
    S.paste(im.resize((500,500),Image.LANCZOS),(10+520*i,10),im.resize((500,500),Image.LANCZOS)); x=10+520*i
    for n in(128,64,48,32,22): q=im.resize((n,n),Image.LANCZOS); S.paste(q,(x,540),q); x+=n+16
S.save('sheet.png')
