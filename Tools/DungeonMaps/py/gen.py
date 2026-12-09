"""Builds FireDungeonMap's Data.lua from the local WoW Forever install.

For every dungeon/raid map: finds the placed WMOs, their minimap tiles
(WMOMinimapTexture) and the terrain minimap tiles (WDT MAID), groups the WMO
tiles into clusters (separate wings), and writes tile FileDataIDs + positions.

Map space: yards, x = east, y = south (placement x / z), so north is up.
"""
import csv, math, os, struct, sys, collections
from PIL import Image
import wdt
from stitch import ensure, RAW, mmt

TILE = 1600 / 3          # yards per terrain tile
GAP = 60                 # WMO tiles closer than this join one cluster
KEEP = 0.12              # drop clusters smaller than this share of the biggest
TERRAIN = False          # draw outdoor terrain under the dungeon (off: plain black)

def rows(name):
    return list(csv.DictReader(open('../ex/%s.csv' % name, encoding='utf8')))

areas = {int(r['ID']): r['AreaName_lang'] for r in rows('AreaTable')}
wmoarea = {}
for r in rows('WMOAreaTable'):
    name = r['AreaName_lang'] or areas.get(int(r['AreaTableID']), '')
    wmoarea[(int(r['WMOID']), int(r['NameSetID']), int(r['WMOGroupID']))] = name

def group_unique_id(fdid):
    try: d = open(RAW + str(fdid), 'rb').read()
    except FileNotFoundError: return None
    for tag, b in wdt.chunks(d):
        if tag == 'MOGP': return struct.unpack_from('<I', b, 56)[0]

def placements(wdt_data, tiles):
    placed = {}
    srcs = [wdt_data]
    for t in tiles.values():
        p = RAW + str(t['obj0'])
        if os.path.exists(p): srcs.append(open(p, 'rb').read())
    for d in srcs:
        for tag, b in wdt.chunks(d):
            if tag == 'MODF':
                for e in wdt.modf(b): placed[(e['uid'], e['id'], e['pos'])] = e
    return list(placed.values())

def wmo_tiles(e):
    r = wdt.wmo_root(open(RAW + str(e['id']), 'rb').read())
    wid = struct.unpack_from('<I', r['mohd'], 32)[0]
    want = [(g, bx, by, f) for g, bx, by, f in mmt.get(wid, []) if g < len(r['groups'])]
    if not want: return []
    ensure([f for *_, f in want] + [r['gfid'][g] for g, *_ in want if g < len(r['gfid'])])
    a = math.radians(-e['rot'][1]); ca, sa = math.cos(a), math.sin(a); s = e['scale'] / 1024
    px0, pz0 = e['pos'][0], e['pos'][2]
    def to_p(lx, ly):
        u, v = ly * s, lx * s
        return px0 + u * ca - v * sa, pz0 + u * sa + v * ca
    out = []
    for g, bx, by, f in want:
        if not os.path.exists(RAW + str(f)): continue   # listed but not in this build
        gi = r['groups'][g]
        w, h = Image.open(RAW + str(f)).size
        def P(u, v):  # image pixel (v from top) -> map yards
            lx = gi['bmin'][0] + (bx * 256 + u) / 2
            ly = gi['bmin'][1] + (by * 256 + h - v) / 2
            return to_p(lx, ly)
        c = P(w / 2, h / 2); o = P(0, 0); ex = P(1, 0); ey = P(0, 1)
        A = (ex[0] - o[0], ey[0] - o[0], ex[1] - o[1], ey[1] - o[1])
        assert A[0] * A[3] - A[1] * A[2] > 0, 'mirrored tile'
        rot = math.atan2(-A[2], A[0])          # counter-clockwise on screen
        corners = [P(0, 0), P(w, 0), P(0, h), P(w, h)]
        uid = group_unique_id(r['gfid'][g]) if g < len(r['gfid']) else None
        name = ''
        if uid is not None:
            name = wmoarea.get((wid, e['nameset'], uid)) or wmoarea.get((wid, 0, uid)) or ''
        out.append(dict(f=f, cx=c[0], cy=c[1], w=w / 2, h=h / 2, rot=rot, z=gi['bmin'][2],
                        box=(min(p[0] for p in corners), min(p[1] for p in corners),
                             max(p[0] for p in corners), max(p[1] for p in corners)),
                        mass=w * h, name=name))
    return out

def clusters(tiles):
    n = len(tiles); parent = list(range(n))
    def find(i):
        while parent[i] != i: parent[i] = parent[parent[i]]; i = parent[i]
        return i
    for i in range(n):
        a = tiles[i]['box']
        for j in range(i + 1, n):
            b = tiles[j]['box']
            if a[0] - GAP < b[2] and b[0] - GAP < a[2] and a[1] - GAP < b[3] and b[1] - GAP < a[3]:
                parent[find(i)] = find(j)
    groups = collections.defaultdict(list)
    for i in range(n): groups[find(i)].append(tiles[i])
    cl = sorted(groups.values(), key=lambda g: -sum(t['mass'] for t in g))
    top = sum(t['mass'] for t in cl[0])
    return [g for g in cl if sum(t['mass'] for t in g) >= KEEP * top]

def build_map(r):
    wdt_id = int(r['WdtFileDataID'])
    ensure([wdt_id])
    if not os.path.exists(RAW + str(wdt_id)): return None
    d = open(RAW + str(wdt_id), 'rb').read()
    tiles = wdt.maid(d)
    ensure([t['obj0'] for t in tiles.values()] + [t['minimap'] for t in tiles.values()])
    places = placements(d, tiles)
    ensure([e['id'] for e in places])
    wt = []
    for e in places:
        if os.path.exists(RAW + str(e['id'])): wt += wmo_tiles(e)
    if not wt: return None
    out = []
    for g in clusters(wt):
        x0 = min(t['box'][0] for t in g) - 20; y0 = min(t['box'][1] for t in g) - 20
        x1 = max(t['box'][2] for t in g) + 20; y1 = max(t['box'][3] for t in g) + 20
        terrain = []
        for k, t in tiles.items():
            row, col = divmod(k, 64); tx, ty = col * TILE, row * TILE
            if TERRAIN and t['minimap'] and os.path.exists(RAW + str(t['minimap'])) and tx < x1 and tx + TILE > x0 and ty < y1 and ty + TILE > y0:
                terrain.append(dict(f=t['minimap'], x=tx - x0, y=ty - y0))
        names = collections.Counter(t['name'] for t in g if t['name'])
        g.sort(key=lambda t: t['z'])          # lower floors first
        out.append(dict(w=x1 - x0, h=y1 - y0, names=[n for n, _ in names.most_common()],
                        terrain=terrain,
                        wmo=[dict(t, cx=t['cx'] - x0, cy=t['cy'] - y0) for t in g]))
    return out

def lua_str(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'

def write_lua(maps, path, build):
    L = ['-- Generated by Tools/DungeonMaps/regenerate.sh from build %s. Do not edit.' % build,
         '-- [mapID] = { name, parts = { { w, h, names, terrain = {fdid, x, y, ...}, wmo = {fdid, cx, cy, w, h, rot, ...} } } }',
         'local _, ns = ...', 'ns.TERRAIN_SIZE = %.4f' % TILE, 'ns.Maps = {']
    for mid, (name, parts) in sorted(maps.items()):
        L.append('[%d] = { name = %s, parts = {' % (mid, lua_str(name)))
        for p in parts:
            ter = ','.join('%d,%d,%d' % (t['f'], round(t['x']), round(t['y'])) for t in p['terrain'])
            wmo = ','.join('%d,%.1f,%.1f,%g,%g,%.4f' % (t['f'], t['cx'], t['cy'], t['w'], t['h'], t['rot']) for t in p['wmo'])
            L.append('  { w = %d, h = %d, names = { %s },' % (round(p['w']), round(p['h']), ', '.join(lua_str(n) for n in p['names'][:12])))
            L.append('    terrain = { %s },' % ter)
            L.append('    wmo = { %s } },' % wmo)
        L.append('} },')
    L.append('}')
    open(path, 'w', encoding='utf8', newline='\n').write('\n'.join(L) + '\n')

def preview(part, path, ppy=1.0):
    """Draw a part the way the addon will (WoW SetRotation semantics)."""
    W, H = int(part['w'] * ppy), int(part['h'] * ppy)
    im = Image.new('RGBA', (W, H), (0, 0, 0, 255))
    s = int(TILE * ppy)
    for t in part['terrain']:
        im.paste(Image.open(RAW + str(t['f'])).convert('RGBA').resize((s, s)), (int(t['x'] * ppy), int(t['y'] * ppy)))
    for t in part['wmo']:
        tex = Image.open(RAW + str(t['f'])).convert('RGBA').resize((max(1, int(t['w'] * 2 * ppy / 2)), max(1, int(t['h'] * 2 * ppy / 2))))
        tex = tex.rotate(math.degrees(t['rot']), resample=Image.BILINEAR, expand=True)
        layer = Image.new('RGBA', (W, H), (0, 0, 0, 0))
        layer.paste(tex, (int(t['cx'] * ppy - tex.size[0] / 2), int(t['cy'] * ppy - tex.size[1] / 2)))
        im.alpha_composite(layer)
    im.save(path)

if __name__ == '__main__':
    out_lua = sys.argv[1]; build = sys.argv[2]; prev = sys.argv[3] if len(sys.argv) > 3 else None
    maps = {}
    for r in rows('Map'):
        if r['InstanceType'] not in ('1', '2') or r['WdtFileDataID'] == '0': continue
        try: parts = build_map(r)
        except Exception as ex:
            print('FAIL', r['ID'], r['MapName_lang'], repr(ex)[:120]); continue
        if not parts: print('skip', r['ID'], r['MapName_lang']); continue
        maps[int(r['ID'])] = (r['MapName_lang'], parts)
        print(r['ID'], r['MapName_lang'], [(len(p['wmo']), len(p['terrain']), p['names'][:2]) for p in parts])
        if prev:
            for i, p in enumerate(parts): preview(p, os.path.join(prev, '%s_%d.png' % (r['ID'], i)), ppy=0.75)
    write_lua(maps, out_lua, build)
    print('wrote', out_lua, os.path.getsize(out_lua), 'bytes')
