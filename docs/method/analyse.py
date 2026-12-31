import json, numpy as np
from PIL import Image
rng=np.random.default_rng(1)
def lin(c): c=np.asarray(c,float)/255; return np.where(c<=.04045,c/12.92,((c+.055)/1.055)**2.4)
def load(n): return np.asarray(Image.open(n+".jpg").convert("RGB"))
def project(p,cam,look,w,h):
    cam,look,p=map(lambda v:np.asarray(v,float),(cam,look,p)); f=look-cam; f/=np.linalg.norm(f); r=np.cross(f,[0,1,0]); r/=np.linalg.norm(r); u=np.cross(r,f)
    d=p-cam; z=d@f; s=(h/2)/np.tan(np.radians(35)); return w/2+d@r/z*s, h/2-d@u/z*s
def sample(img,p,cam,look,k=3):
    h,w=img.shape[:2]; x,y=project(p,cam,look,w,h); x,y=int(round(x)),int(round(y)); assert k<=x<w-k and k<=y<h-k,(p,x,y); return lin(img[y-k:y+k+1,x-k:x+k+1]).mean((0,1))
# ---- path tracer over boxes ----
class Scene:
    def __init__(s,boxes,sun=None,sunc=None): s.lo=np.array([b[0] for b in boxes],float); s.hi=np.array([b[1] for b in boxes],float); s.al=np.array([b[2] for b in boxes],float); s.em=np.array([b[3] for b in boxes],float); s.sun=sun; s.sunc=sunc
    def hit(s,o,d):
        inv=1/np.where(np.abs(d)<1e-9,1e-9,d); t=np.full(len(o),np.inf); idx=np.full(len(o),-1); nn=np.zeros_like(o)
        for i in range(len(s.lo)):
            a=(s.lo[i]-o)*inv; b=(s.hi[i]-o)*inv; n=np.minimum(a,b); m=np.maximum(a,b); tn=n.max(1); tf=m.min(1); ok=(tn<=tf)&(tn>1e-4)&(tn<t); ax=n.argmax(1); t=np.where(ok,tn,t); idx=np.where(ok,i,idx); nv=np.zeros_like(o); nv[np.arange(len(o)),ax]=-np.sign(d[np.arange(len(o)),ax]); nn=np.where(ok[:,None],nv,nn)
        return t,idx,nn
    def direct(s,p,n):
        if s.sun is None: return np.zeros((len(p),3))
        c=np.maximum(n@s.sun,0); _,i,_=s.hit(p+n*1e-3,np.repeat(s.sun[None],len(p),0)); return (c*(i<0))[:,None]*s.sunc
def cosdir(n):
    u=rng.random((len(n),2)); r=np.sqrt(u[:,0]); a=2*np.pi*u[:,1]; t=np.where(np.abs(n[:,:1])>.5,[[0,1,0]],[[1,0,0]]); b=np.cross(n,t); b/=np.linalg.norm(b,axis=1,keepdims=True); c=np.cross(n,b); return b*(r*np.cos(a))[:,None]+c*(r*np.sin(a))[:,None]+n*np.sqrt(1-u[:,0])[:,None]
def irradiance(sc,p,n,N=60000,B=4,emit=True): # indirect irradiance/pi units: mean incoming radiance*pi/pi
    o=np.repeat(np.asarray(p,float)[None],N,0); nn=np.repeat(np.asarray(n,float)[None],N,0); th=np.ones((N,3)); L=np.zeros((N,3)); al=np.ones(N,bool)
    for b in range(B):
        d=cosdir(nn); t,i,m=sc.hit(o+nn*1e-3,d); al&=i>=0
        if not al.any(): break
        j=np.where(i<0,0,i); tt=np.where(np.isfinite(t),t,0); o=o+nn*1e-3+d*tt[:,None]; nn=np.where(al[:,None],m,nn); L+=np.where(al[:,None],th*sc.em[j],0); th=th*np.where(al[:,None],sc.al[j],0); L+=np.where(al[:,None],th*sc.direct(o,nn),0)
    return L.mean(0) # radiosity-style: incoming relative to a sun of unit irradiance
W=lin([235]*3); RED=lin([220,40,40]); G=lin([90]*3); CY=lin([60,220,255]); Z=[0,0,0]
sun=np.array([.7275550961,.5582726598,-.3987420797]); sun/=np.linalg.norm(sun); S=np.ones(3)
def box(c,s): c,s=np.array(c,float),np.array(s,float); return c-s/2,c+s/2
A=Scene([(*box((0,-.5,0),(64,1,64)),W,Z),(*box((-32.5,12,0),(1,24,64)),RED,Z)],sun,S)
C=Scene([(*box((0,-.5,0),(64,1,64)),W,Z),(*box((-32.5,7,0),(1,14,64)),W,Z),(*box((-16.5,14.5,0),(33,1,64)),W,Z)],sun,S)
N=Scene([(*box((0,-.5,0),(64,1,64)),W,Z),(*box((-32.5,8,0),(1,16,64)),G,Z),(*box((-31.5,8,0),(1,8,24)),Z,CY)])
out={}
# colour
off,on=load("colour_off"),load("colour_on"); cam,look=(0,48,6),(0,0,0); zs=(-12,-6,0,6,12); rows=[]
for dist in range(2,61,2):
    x=-32+dist; f=lambda im:np.mean([sample(im,(x,0,z),cam,look) for z in zs],0); a,b=f(off),f(on)
    e=irradiance(A,(x,0,0),(0,1,0),20000); dirc=sun[1]; ref=(dirc+e)/dirc
    rows.append((dist,a[0]/a[1],b[0]/b[1],a[0]/a[1]*ref[0]/ref[1]))
out["colour"]=rows
# neon
off,on=load("neon_off"),load("neon_on"); cam,look=(0,48,6),(0,0,0); rows=[]; lum=np.array([.2126,.7152,.0722])
for dist in range(3,61,2):
    x=-32+dist; f=lambda im:np.mean([sample(im,(x,0,z),cam,look) for z in (-6,-3,0,3,6)],0); a,b=f(off),f(on); e=irradiance(N,(x,0,0),(0,1,0),40000,3)
    rows.append((dist,a@lum,b@lum,e@lum,a[2]/a[0],b[2]/b[0]))
out["neon"]=rows
# shade
off,on=load("shade_off"),load("shade_on"); cam,look=(14,11,0),(-20,2,0)
pts={"Shaded floor":([(x,0,z) for x in (-29,-27,-25) for z in (-8,0,6)],(0,1,0)),"Back wall in shade":([(-32,y,z) for y in (2,4,6,9) for z in (-8,0,6)],(1,0,0)),"Ceiling":([(x,14,z) for x in (-24,-18,-12) for z in (-8,0,8)],(0,-1,0)),"Sunlit floor":([(x,0,z) for x in (-6,-3) for z in (-6,0,6)],(0,1,0))}
res={}
for k,(P,n) in pts.items():
    a=np.mean([sample(off,p,cam,look) for p in P],0)@lum; b=np.mean([sample(on,p,cam,look) for p in P],0)@lum; e=np.mean([irradiance(C,p,n,15000)@lum for p in P]); d=np.mean([C.direct(np.array([p],float),np.array([n],float))[0]@lum for p in P]); res[k]=(a,b,e,d)
out["shade"]=res
json.dump(out,open("data.json","w"))
print("colour dist off on ref"); [print("%d %.3f %.3f %.3f"%r) for r in out["colour"][::3]]
print("neon dist off on ref bo bn"); [print("%d %.3f %.3f %.4f %.2f %.2f"%r) for r in out["neon"][::3]]
print({k:[round(float(x),3) for x in v] for k,v in res.items()})
