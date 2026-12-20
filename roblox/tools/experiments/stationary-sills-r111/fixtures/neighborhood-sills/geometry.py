"""Repack only fixed leveling stubs from the source GLB. No exporter or upload."""
import hashlib, json, math, re, runpy, struct
from collections import Counter, defaultdict
from pathlib import Path

if not __debug__: raise RuntimeError("geometry checks require assertions")
dest=Path(__file__).resolve().parent
rawdir=dest/"raw"
rawdir.mkdir(exist_ok=True)
p=runpy.run_path("roblox/tools/experiments/verify-house-packing.py")
model=p["Model"]
name="Neighborhood"
def read(prefix): return (p["INDEXES"] / (prefix+"_"+name+".luau")).read_text()
source=p["MODELS"] / "Bodies_Neighborhood.glb"
sha=hashlib.sha256(source.read_bytes()).hexdigest()
assert sha=='c4fd80639abfd590c597a2e31c3b2d4f995c87bbaf55612c9a2777ea3b6032ca'
body=model(source)
index=read("Bodies")
assert 'hash = "ec1d48784f5fdbc3"' in index and "template =" not in index
surfaces=p["surfaces"](index)
bounds=[None]+[[float(n) for n in x.split(",")] for x in re.findall(r"box = \{ ([^}]+) \}",index)]
# A second exact source for pivots and orientation. The check validates every
# packed slot's material, source, names, weights, attributes, and oriented indices.
pivots={}
for filename in sorted(p["MODELS"].glob("HouseHybrid_Neighborhood_*.glb")):
    sidecar=(p["INDEXES"]/(filename.stem+".luau")).read_text()
    assert 'sourceHash = "ec1d48784f5fdbc3"' in sidecar
    alt=model(filename)
    alt_surfaces=p["surfaces"](sidecar)
    for line in sidecar.splitlines():
        h=re.match(r"^\t\t\[(\d+)\] = \{",line)
        if h: owner=int(h[1])
        batch=p["BATCH"].search(line)
        if not batch: continue
        chunk=int(batch[1])
        pairs=list(zip(p["numbers"](batch[2]),p["numbers"](batch[3])))
        p["compare_batch"](body,alt,chunk,pairs)
        skin=alt.meta["skins"][alt.parts[chunk][0]["skin"]]
        for (b,src),node in zip(pairs,skin["joints"][1:]):
            assert surfaces[src]==alt_surfaces[chunk]
            x,y,z=alt.meta["nodes"][node].get("translation",(0,0,0))
            assert (owner,b,src) not in pivots
            pivots[owner,b,src]=(-x,y,-z)
assert len(pivots)==1085
owners={}
report=[]
selected,remaining=Counter(),Counter()
maxerror=0
for key,entry in p["HOUSE"].findall(read("Ruins")):
    if not re.search(r"^\t\tplinth = ",entry,re.M) or re.search(r"^\t\ttower = true,",entry,re.M): continue
    owner=int(key)
    bases=p["numbers"](re.search(r"^\t\truin = \{([^}]*)\}",entry,re.M)[1])
    rows=re.findall(r"^\t\t\t\{ (first = .*?) chunks = \{([^}]*)\}",entry,re.M)
    groups=defaultdict(list)
    extra,motion,original=[],{},[]
    for b,(fields,chunks) in enumerate(rows,1):
        flags=set(re.findall(r"(\w+) = true",fields))
        for src in p["numbers"](chunks):
            original.append([b,src,src])
            if "stub" not in flags:
                extra.append(src)
                if "roof" in flags and flags & {"floor","sheet"}: motion[str(src)]=[b,src]
                continue
            surface=tuple(surfaces[src])
            assert len(surface)<=1 and (not surface or surface[0].startswith("material = "))
            groups[surface].append((b,src))
            selected[src]+=1
    retained=bases+extra
    remaining.update(retained)
    per={"stock":bases+[x[1] for x in original],"original":original,"motion":motion,"raw":retained,"rigs":[]}
    owners[key]=per
    assert len(per["stock"])==len(set(per["stock"]))
    for surface,pairs in groups.items():
        chunk=len(report)+1
        assert len(set(b for b,_ in pairs))==len(pairs)
        slots=bytearray(); streams=defaultdict(list); verts=0; corners=[]; uvs=None
        lo=[math.inf]*3; hi=[-math.inf]*3; offsets=[]
        for b,src in pairs:
            node,prim=body.parts[src]
            assert set(node)=={"name","mesh"} and len(body.meta["meshes"][node["mesh"]]["primitives"])==1
            attrs=prim["attributes"]
            if uvs is None: uvs="TEXCOORD_0" in attrs
            widths={"POSITION":12,"NORMAL":12,"COLOR_0":4}
            if uvs: widths["TEXCOORD_0"]=8
            assert set(attrs)==set(widths)
            pos=body.accessor(attrs["POSITION"])
            n=pos["count"]
            for attr,width in widths.items():
                data=body.data(attrs[attr])
                assert len(data)==width*n
                if attr=="COLOR_0":
                    assert body.accessor(attrs[attr])["normalized"] and bytes(data[3::4])==b"\xff"*n
                streams[attr].append(data)
            lo=[min(a,b) for a,b in zip(lo,pos["min"])]
            hi=[max(a,b) for a,b in zip(hi,pos["max"])]
            pivot=pivots[owner,b,src]
            offsets.append(pivot)
            error=math.dist(pivot,bounds[src][:3])
            maxerror=max(maxerror,error)
            assert error<0.001
            slots.extend(struct.pack("<Hfff",n,*pivot))
            k=body.accessor(prim["indices"])["count"]
            indices=body.indices(prim,0,k)
            assert k%3==0 and max(indices)<n
            corners.extend(verts+j for j in indices)
            verts+=n
        box=[(a+b)*sign/2 for a,b,sign in zip(lo,hi,(-1,1,-1))]+[b-a for a,b in zip(lo,hi)]
        assert 0<verts<32768 and len(corners)//3<=19000 and len(pairs)<255
        raw=bytes(slots)+b"".join(b"".join(streams[attr]) for attr in widths)+struct.pack(f"<{len(corners)}H",*corners)
        assert len(raw)==len(pairs)*14+verts*sum(widths.values())+2*len(corners)
        slot=dict(chunk=chunk,bodies=[b for b,_ in pairs],sources=[src for _,src in pairs])
        per["rigs"].append(slot)
        row=dict(**slot,owner=owner,material=surface[0].split('"')[1] if surface else None,
            box=box,pivots=offsets,vertices=verts,triangles=len(corners)//3,uvs=uvs,bytes=len(raw),
            rawSha256=hashlib.sha256(raw).hexdigest(),prefix=f"S{chunk:02}",group="Sills")
        report.append(row)
        (rawdir/row["prefix"]).write_bytes(raw)
assert len(owners)==37 and len(report)==95
assert not (selected.keys() & remaining.keys())
assert len(selected)==706 and sum(selected.values())==708
assert len(remaining)==1311 and sum(remaining.values())==1313
assert sum(len(p["motion"]) for p in owners.values())==340
stats={n:sum(r[n] for r in report) for n in ("vertices","triangles","bytes")}
stats.update(peakVertices=max(r["vertices"] for r in report),peakTriangles=max(r["triangles"] for r in report),
             maxPivotError=maxerror,sources=len(selected),refs=sum(selected.values()),rigs=len(report),rawURIs=len(remaining))
print(stats)
(dest/"geometry.json").write_text(json.dumps(dict(owners=owners,report=report,stats=stats,sourceHash="ec1d48784f5fdbc3",glbSha=sha),separators=(",",":")))
