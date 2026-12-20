"""Build and round-trip a rigid-skin prototype for Village cottage 7.

Uses the exact exported moving geometry. The resulting file is a local
prototype. It does not replace or update any Roblox asset.
"""
from argparse import ArgumentParser
from collections import defaultdict
from pathlib import Path
import json
import re
import struct

ROOT = Path("roblox")
parser = ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path, help="Destination for the local GLB")
TARGET = parser.parse_args().output
HOUSE = 7
MAX_VERTICES = 60_000
MAX_TRIANGLES = 19_000


def read_glb(path):
    raw = path.read_bytes()
    assert raw[:4] == b"glTF"
    n, kind = struct.unpack_from("<II", raw, 12)
    assert kind == 0x4E4F534A
    return json.loads(raw[20:20+n]), raw[28+n:]


def data_at(model, binary, index):
    a = model["accessors"][index]
    b = model["bufferViews"][a["bufferView"]]
    start = b["byteOffset"]
    return binary[start:start+b["byteLength"]]


def save_glb(meta, binary, path):
    blob = json.dumps(meta, separators=(",", ":")).encode()
    blob += b" " * (-len(blob) % 4)
    binary += b"\0" * (-len(binary) % 4)
    path.write_bytes(
        struct.pack("<5I", 0x46546C67, 2, 28+len(blob)+len(binary), len(blob), 0x4E4F534A)
        + blob + struct.pack("<2I", len(binary), 0x004E4942) + binary
    )

source = ROOT/"src/meshes"
model, bits = read_glb(ROOT/"build/models/Bodies_Village.glb")
input_primitives = {
    int(n["name"][1:]): model["meshes"][n["mesh"]]["primitives"][0]
    for n in model["nodes"]
}
ruins = (source/"Ruins_Village.luau").read_text()
footings = (source/"Footings_Village.luau").read_text()
chunk_lines = (source/"Bodies_Village.luau").read_text().split("chunks = {",1)[1].split("\n\t},",1)[0]
material_keys = [
    (re.search(r'material = "(\w+)"', line) or [None,""])[1]
    for line in chunk_lines.splitlines()
    if re.match(r"\t\t\{ \d",line)
]

def house_section(text):
    return re.search(rf"\n\t+\[{HOUSE}\] = (.*?)(?=\n\t+\[\d+\]|\n\}}$)",text,re.S|re.M)[1]

covered = {
    int(identifier)
    for group in re.findall(r"sources = \{([^}]+)\}",house_section(footings))
    for identifier in re.findall(r"\d+",group)
}
by_surface = defaultdict(list)
for body, parts in enumerate(re.findall(r"^\s*\{ first = .*?chunks = \{([^}]+)\}",house_section(ruins),re.M),1):
    for identifier in map(int,re.findall(r"\d+",parts)):
        if identifier in covered:
            continue
        original = input_primitives[identifier]
        by_surface[material_keys[identifier-1],tuple(sorted(original["attributes"]))].append((body,identifier))

mesh_out = {
    "asset": {"version":"2.0","generator":"Sloppy Tanks local rigid house prototype"},
    "scene": 0, "scenes": [{"nodes":[]}], "nodes": [], "skins": [],
    "meshes": [], "bufferViews": [], "accessors": [], "buffers": [{}],
    "materials": [{"doubleSided":False,"pbrMetallicRoughness":{"metallicFactor":0,"roughnessFactor":1}}],
}
buffer = bytearray()
def accessor(raw, count, component, shape, **other):
    buffer.extend(b"\0" * (-len(buffer) % 4))
    view = {"buffer":0, "byteOffset":len(buffer), "byteLength":len(raw)}
    buffer.extend(raw)
    mesh_out["bufferViews"].append(view)
    mesh_out["accessors"].append({
        "bufferView":len(mesh_out["bufferViews"])-1,"count":count,"componentType":component,"type":shape,**other
    })
    return len(mesh_out["accessors"])-1

manifest = []
for (material, attributes), rows in by_surface.items():
    joint_index = {body:i+1 for i,body in enumerate(dict.fromkeys(b for b,_ in rows))}
    values = {semantic:bytearray() for semantic in attributes}
    joints, weights, indices = bytearray(), bytearray(), bytearray()
    pivots, source_map = {}, []
    vertex_base = 0
    lower = [float("inf")]*3
    upper = [-float("inf")]*3
    for body, identifier in rows:
        item = input_primitives[identifier]
        a = model["accessors"][item["attributes"]["POSITION"]]
        n = a["count"]
        for i in range(3):
            lower[i]=min(lower[i],a["min"][i])
            upper[i]=max(upper[i],a["max"][i])
        pivots.setdefault(body,[(x+y)/2 for x,y in zip(a["min"],a["max"])])
        vertex_at = {semantic:len(values[semantic]) for semantic in attributes}
        for semantic in attributes:
            values[semantic].extend(data_at(model,bits,item["attributes"][semantic]))
        joints.extend(bytes((joint_index[body],0,0,0))*n)
        weights.extend(bytes((255,0,0,0))*n)
        src_acc=model["accessors"][item["indices"]]
        src_code={5123:"<H",5125:"<I"}[src_acc["componentType"]]
        index_at=len(indices)
        indices.extend(b"".join(struct.pack("<I",vertex_base+i[0]) for i in struct.iter_unpack(src_code,data_at(model,bits,item["indices"]))))
        source_map.append((identifier,vertex_base,vertex_at,index_at,src_acc["count"]))
        vertex_base+=n
    assert vertex_base<=MAX_VERTICES and len(indices)//12<=MAX_TRIANGLES and len(pivots)<256
    root_index = len(mesh_out["nodes"])
    mesh_out["nodes"].append({"name":f"root{root_index}","children":[]})
    roots = mesh_out["nodes"][root_index]["children"]
    inverse = bytearray(struct.pack("<16f",1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1))
    for body, pivot in pivots.items():
        roots.append(len(mesh_out["nodes"]))
        mesh_out["nodes"].append({"name":f"r{root_index}_b{body}","translation":pivot})
        x,y,z=pivot
        inverse.extend(struct.pack("<16f",1,0,0,0,0,1,0,0,0,0,1,0,-x,-y,-z,1))
    mesh_index = len(mesh_out["meshes"])
    primitive = {"attributes":{},"material":0}
    for semantic, raw in values.items():
        original = model["accessors"][input_primitives[rows[0][1]]["attributes"][semantic]]
        fields={"normalized":True} if original.get("normalized") else {}
        if semantic == "POSITION":
            fields.update(min=lower, max=upper)
        primitive["attributes"][semantic]=accessor(raw,vertex_base,original["componentType"],original["type"],**fields)
    primitive["attributes"]["JOINTS_0"]=accessor(joints,vertex_base,5121,"VEC4")
    primitive["attributes"]["WEIGHTS_0"]=accessor(weights,vertex_base,5121,"VEC4",normalized=True)
    primitive["indices"]=accessor(indices,len(indices)//4,5125,"SCALAR")
    mesh_out["meshes"].append({"name":material or "painted","primitives":[primitive]})
    mesh_out["skins"].append({
        "joints":[root_index,*roots],"skeleton":root_index,
        "inverseBindMatrices":accessor(inverse,len(roots)+1,5126,"MAT4"),
    })
    node_index=len(mesh_out["nodes"])
    mesh_out["nodes"].append({"name":f"moving{mesh_index}","mesh":mesh_index,"skin":mesh_index})
    mesh_out["scenes"][0]["nodes"].extend([root_index,node_index])
    manifest.append(source_map)
mesh_out["buffers"][0]["byteLength"]=len(buffer)
save_glb(mesh_out,buffer,TARGET)

# Check raw corner attributes and winding after rebasing every independent body.
packed, binary = read_glb(TARGET)
for mesh_id, placements in enumerate(manifest):
    dst = packed["meshes"][mesh_id]["primitives"][0]
    dst_idx = data_at(packed,binary,dst["indices"])
    for identifier, vertex_base, at, idx_at, count in placements:
        original=input_primitives[identifier]
        for semantic, ptr in original["attributes"].items():
            raw=data_at(model,bits,ptr)
            assert data_at(packed,binary,dst["attributes"][semantic])[at[semantic]:at[semantic]+len(raw)]==raw
        src_code={5123:"<H",5125:"<I"}[model["accessors"][original["indices"]]["componentType"]]
        expected=tuple(x[0]+vertex_base for x in struct.iter_unpack(src_code,data_at(model,bits,original["indices"])))
        assert struct.unpack_from(f"<{count}I",dst_idx,idx_at)==expected
print(f"{sum(map(len,manifest))} original chunks → {len(manifest)} moving skins, with byte-identical vertex attributes and index order")
print("triangles",sum(packed["accessors"][m["primitives"][0]["indices"]]["count"]//3 for m in packed["meshes"]))
print(TARGET, TARGET.stat().st_size, "bytes")
