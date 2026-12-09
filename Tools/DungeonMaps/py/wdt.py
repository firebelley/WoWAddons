import struct, sys
def chunks(d):
    i=0
    while i+8<=len(d):
        tag=d[i:i+4][::-1].decode('latin1'); n=struct.unpack_from('<I',d,i+4)[0]
        yield tag, d[i+8:i+8+n]; i+=8+n
def maid(wdt):
    """tile index -> dict of fdids"""
    out={}
    for tag,b in chunks(wdt):
        if tag=='MAID':
            for k in range(4096):
                e=struct.unpack_from('<8I',b,k*32)
                if any(e): out[k]=dict(zip(['root','obj0','obj1','tex0','lod','map','mapn','minimap'],e))
    return out
def modf(b):
    res=[]
    for k in range(len(b)//64):
        e=struct.unpack_from('<II3f3f6fHHHH',b,k*64)
        res.append(dict(id=e[0],uid=e[1],pos=e[2:5],rot=e[5:8],ext=e[8:14],flags=e[14],doodad=e[15],nameset=e[16],scale=e[17]))
    return res
def wmo_root(d):
    r={'groups':[],'gfid':[]}
    for tag,b in chunks(d):
        if tag=='MOHD':
            v=struct.unpack_from('<7I',b); r['nGroups']=v[1]
            r['wmoID']=struct.unpack_from('<I',b,0x1C+12+12+4)[0] if False else None
            r['mohd']=b
        elif tag=='MOGI':
            for k in range(len(b)//32):
                e=struct.unpack_from('<I6fi',b,k*32); r['groups'].append(dict(flags=e[0],bmin=e[1:4],bmax=e[4:7],name=e[7]))
        elif tag=='GFID':
            r['gfid']=list(struct.unpack_from('<%dI'%(len(b)//4),b))
    return r
