import csv, math, struct, sys, collections
from PIL import Image
import wdt
RAW='../raw/'
import os, subprocess
def ensure(ids):
    ids=[str(i) for i in set(ids) if i and not os.path.exists(RAW+str(i))]
    if not ids: return
    open('../_want.txt','w').write(chr(10).join(ids))
    subprocess.run(['../dump/bin/Debug/net10.0/Dump.exe','fdidlist',RAW,'../_want.txt'],capture_output=True)
TILE=1600/3  # yards per terrain tile
mmt=collections.defaultdict(list)
for r in csv.DictReader(open('../ex/WMOMinimapTexture.csv')):
    mmt[int(r['WMOID'])].append((int(r['GroupNum']),int(r['BlockX']),int(r['BlockY']),int(r['FileDataID'])))

def wmo_tiles(e):
    """yield (fdid, affine pixel->placement fn, z) for a placed WMO"""
    r=wdt.wmo_root(open(RAW+str(e['id']),'rb').read())
    wid=struct.unpack_from('<I',r['mohd'],32)[0]
    a=math.radians(-e['rot'][1]); ca,sa=math.cos(a),math.sin(a); s=e['scale']/1024
    px0,pz0=e['pos'][0],e['pos'][2]
    def to_p(lx,ly):
        u,v=ly*s,lx*s
        return px0+u*ca-v*sa, pz0+u*sa+v*ca
    for g,bx,by,f in mmt.get(wid,[]):
        if g>=len(r['groups']): continue
        gi=r['groups'][g]
        yield f, gi, bx, by, to_p
def render(wdt_id, out, ppy=2.0, only_indoor=True):
    d=open(RAW+str(wdt_id),'rb').read()
    tiles=wdt.maid(d)
    ensure([t['obj0'] for t in tiles.values()]+[t['minimap'] for t in tiles.values()])
    placed={}
    for k,t in tiles.items():
        try: od=open(RAW+str(t['obj0']),'rb').read()
        except FileNotFoundError: continue
        for tag,b in wdt.chunks(od):
            if tag=='MODF':
                for e in wdt.modf(b): placed[e['uid']]=e
    for tag,b in wdt.chunks(d):
        if tag=='MODF':
            for e in wdt.modf(b): placed[e['uid']]=e
    ensure([e['id'] for e in placed.values()])
    items=[]
    for e in placed.values():
        try: items+=list(wmo_tiles(e))
        except FileNotFoundError: print('missing wmo',e['id'])
    ensure([it[0] for it in items])
    items=[it for it in items if os.path.exists(RAW+str(it[0]))]
    # bounds from wmo tiles (placement coords)
    pts=[]
    for f,gi,bx,by,to_p in items:
        for lx in (gi['bmin'][0],gi['bmax'][0]):
            for ly in (gi['bmin'][1],gi['bmax'][1]): pts.append(to_p(lx,ly))
    x0=min(p[0] for p in pts)-20; x1=max(p[0] for p in pts)+20
    z0=min(p[1] for p in pts)-20; z1=max(p[1] for p in pts)+20
    W,H=int((x1-x0)*ppy),int((z1-z0)*ppy)
    canvas=Image.new('RGBA',(W,H),(0,0,0,255))
    # terrain minimap underneath
    for k,t in tiles.items():
        row,col=divmod(k,64)
        tx,tz=col*TILE,row*TILE
        if tx>x1 or tx+TILE<x0 or tz>z1 or tz+TILE<z0 or not t['minimap']: continue
        try: im=Image.open(RAW+str(t['minimap'])).convert('RGBA')
        except Exception as ex: continue
        sz=int(TILE*ppy)
        canvas.alpha_composite(im.resize((sz,sz)), (0,0)) if False else canvas.paste(im.resize((sz,sz)),(int((tx-x0)*ppy),int((tz-z0)*ppy)))
    # wmo tiles, lower floors first
    items.sort(key=lambda it: it[1]['bmin'][2])
    items=[it for it in items if os.path.exists(RAW+str(it[0]))]
    for f,gi,bx,by,to_p in items:
        im=Image.open(RAW+str(f)).convert('RGBA'); w,h=im.size
        # pixel (u, v) with v from top: lx = xmin + (bx*256+u)/2, ly = ymin + (by*256 + h - v)/2
        def pix2screen(u,v):
            lx=gi['bmin'][0]+(bx*256+u)/2; ly=gi['bmin'][1]+(by*256+h-v)/2
            p=to_p(lx,ly); return ((p[0]-x0)*ppy,(p[1]-z0)*ppy)
        o=pix2screen(0,0); ex_=pix2screen(1,0); ey=pix2screen(0,1)
        A=((ex_[0]-o[0],ey[0]-o[0]),(ex_[1]-o[1],ey[1]-o[1]))
        det=A[0][0]*A[1][1]-A[0][1]*A[1][0]
        inv=((A[1][1]/det,-A[0][1]/det),(-A[1][0]/det,A[0][0]/det))
        # screen->pixel: p = inv*(s-o)
        coeffs=(inv[0][0],inv[0][1],-(inv[0][0]*o[0]+inv[0][1]*o[1]),inv[1][0],inv[1][1],-(inv[1][0]*o[0]+inv[1][1]*o[1]))
        layer=im.transform((W,H),Image.AFFINE,coeffs,resample=Image.BILINEAR)
        canvas.alpha_composite(layer)
    canvas.save(out); print(out,W,H,len(items),'wmo tiles')
if __name__=='__main__':
    render(int(sys.argv[1]), sys.argv[2])
