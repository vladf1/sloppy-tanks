"""Inventory all hybrid maps and independently reconstruct their raw opaque streams.

Reads existing exports only. Run from the repository root with Python 3.9+.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import runpy
import struct

if not __debug__:
    raise RuntimeError("Run without -O. Assertions verify the exports.")

# Reuse exact source comparisons against the unaliased original Bodies GLB.
packing = runpy.run_path("roblox/tools/experiments/verify-house-packing.py")
Model = packing["Model"]
MODELS, INDEXES = packing["MODELS"], packing["INDEXES"]
LEVELS = packing["LEVELS"]
ASSETS = json.loads(Path("roblox/assets/models.json").read_text())["groups"]
LEVEL_DATA = Path("roblox/src/shared/LevelData.luau").read_text()
MODEL_DATA = Path("roblox/src/shared/ModelAssets.luau").read_text()
COVER = re.compile(r"^\t\t\[(\d+)\] = \{")
BOX = re.compile(r"box = \{ ([^}]+) \}")
IDENTITY = (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0)
PIVOT_TOLERANCE = 0.001


def module_hash(index):
    return re.search(r'\bhash = "([0-9a-f]+)"', index)[1]


def boxes(index):
    return [None] + [[float(x) for x in s.split(",")] for s in BOX.findall(index)]


def source_stats(index, placements):
    definitions = index.split("\n\tchunks = {\n", 1)[1].split("\n\t},", 1)[0]
    lines = [None, *definitions.splitlines()]
    source_ids = [source for pairs in placements.values() for _, source in pairs]
    reps, distinct = set(), set(source_ids)
    data_bytes = alias_count = 0
    for part in source_ids:
        line = lines[part]
        data_bytes += int(re.search(r"\{ \d+, (\d+),", line)[1])
        alias = re.search(r"\btemplate = (\d+)", line)
        if alias:
            template = int(alias[1])
            assert 0 < template < part and "template = " not in lines[template]
            assert packing["SURFACE"].findall(line) == packing["SURFACE"].findall(lines[template])
            assert BOX.search(line)[1].split(",")[3:] == BOX.search(lines[template])[1].split(",")[3:]
            alias_count += 1
            reps.add(template)
        else:
            reps.add(part)
    return dict(placements=len(source_ids), sourceIds=len(distinct),
                templatePlacements=alias_count, distinctWithTemplates=len(reps),
                bodyBytesByPlacement=data_bytes)


def stream(original, model, chunk, placements, original_boxes, skin_box):
    # Exact raw attribute and rebased index equality, joint names and weights.
    vertices, triangles = packing["compare_batch"](original, model, chunk, placements)
    node, primitive = model.parts[chunk]
    assert set(node) == {"mesh", "name", "skin"}
    assert len(model.meta["meshes"][node["mesh"]]["primitives"]) == 1
    attrs = primitive["attributes"]
    uv = "TEXCOORD_0" in attrs
    widths = {"POSITION": 12, "NORMAL": 12, "COLOR_0": 4}
    if uv:
        widths["TEXCOORD_0"] = 8
    assert set(attrs) == set(widths) | {"JOINTS_0", "WEIGHTS_0"}
    assert model.accessor(attrs["COLOR_0"])["normalized"]
    assert model.accessor(primitive["indices"])["componentType"] == 5123
    assert model.accessor(attrs["JOINTS_0"])["componentType"] == 5121
    assert model.accessor(attrs["WEIGHTS_0"])["componentType"] == 5126

    skin = model.meta["skins"][node["skin"]]
    root, *children = skin["joints"]
    assert model.meta["nodes"][root] == {"name": "r" + str(chunk), "children": children}
    assert len(children) == len(placements)
    matrices = model.data(skin["inverseBindMatrices"])
    assert len(matrices) == 64 * (1 + len(children))
    metadata = bytearray()
    error = 0
    for i, slot in enumerate(skin["joints"]):
        joint = model.meta["nodes"][slot]
        assert "rotation" not in joint and "scale" not in joint and "matrix" not in joint
        x, y, z = joint.get("translation", (0, 0, 0))
        actual = struct.unpack_from("<16f", matrices, 64 * i)
        expected = struct.unpack("<16f", struct.pack("<16f", *IDENTITY, -x, -y, -z, 1))
        assert actual == expected, (chunk, i, "inverse bind")
        if i == 0:
            continue
        body, source = placements[i - 1]
        anchor = original_boxes[source][:3] if body else [0, 0, 0]
        error = max(error, math.dist((-x, y, -z), anchor))
        # Derive run length from the source geometry rather than the skin slots.
        count = original.accessor(original.parts[source][1]["attributes"]["POSITION"])["count"]
        assert 0 < count <= 65535
        metadata.extend(struct.pack("<Hfff", count, -x, y, -z))
    assert error < PIVOT_TOLERANCE, (chunk, error)

    raw = hashlib.sha256(metadata)
    size = len(metadata)
    for name, width in widths.items():
        data = model.data(attrs[name])
        assert len(data) == vertices * width
        if name == "COLOR_0":
            assert bytes(data[3::4]) == b"\xff" * vertices
        raw.update(data)
        size += len(data)
    indices = model.data(primitive["indices"])
    assert len(indices) == triangles * 6
    raw.update(indices)
    repeated = copies = 0
    for a, b, c in struct.iter_unpack("<HHH", indices):
        assert max(a, b, c) < vertices
        duplicates = int(a == b) + int(c == a or c == b)
        repeated += duplicates > 0
        copies += duplicates
    position = model.accessor(attrs["POSITION"])
    lo, hi = position["min"], position["max"]
    box = [(a + b) * sign / 2 for a, b, sign in zip(lo, hi, (-1, 1, -1))]
    box.extend(b - a for a, b in zip(lo, hi))
    assert len(box) == len(skin_box) == 6
    assert max(abs(a - b) for a, b in zip(box, skin_box)) < 0.00001
    return dict(chunk=chunk, bodies=[b for b, _ in placements], sources=[s for _, s in placements],
                box=skin_box, vertices=vertices, triangles=triangles, uvs=uv,
                repeatedFaces=repeated, extraVertices=copies, maxPivotError=error,
                bytes=size + len(indices), rawSha256=raw.hexdigest())


def verify(level):
    cover = LEVEL_DATA.split("\n\t" + level + " = {")[1].split("\n\t\tcover = {")[1].split("\n\t\t},")[0]
    kinds = re.findall(r'^\t\t\t\{ kind = "(\w+)"', cover, re.M)
    wanted, raw = packing["houses"](level, True)
    assert {i for i, kind in enumerate(kinds, 1) if kind == "House"} == wanted.keys()
    prefix = f"HouseHybrid_{level}_"
    names = {f.stem for f in MODELS.glob(prefix + "*.glb")}
    assert names == {f.stem for f in INDEXES.glob(prefix + "*.luau")}
    assert names == {name for name in ASSETS if name.startswith(prefix)}
    assert bool(wanted) == bool(names)
    if not names:
        assert not (MODELS / f"Bodies_{level}.glb").exists()
        assert not (INDEXES / f"Bodies_{level}.luau").exists()
        return dict(level=level, houses=0, skins=0, stockPlacements=0,
                    rawPlacements=0, joints=0, hybridPlacements=0, bytes=0,
                    shards=[], report=[])
    source_name = "Bodies_" + level
    original = Model(MODELS / (source_name + ".glb"))
    index = (INDEXES / (source_name + ".luau")).read_text()
    source_hash = module_hash(index)
    original_boxes = boxes(index)
    source_surfaces = packing["surfaces"](index)
    all_parts = {owner: parts | raw[owner] for owner, parts in wanted.items()}
    assert all(not (raw[h] & wanted[h]) for h in wanted)
    assert all(src in original.parts for pairs in all_parts.values() for _, src in pairs)
    stock = source_stats(index, all_parts)
    selected = source_stats(index, wanted)
    retained = source_stats(index, raw)
    houses = len(wanted)
    report, shards = [], []
    for name in sorted(names):
        asset = ASSETS[name]
        path = MODELS / (name + ".glb")
        assert path.stat().st_size == asset["bytes"] <= 16_000_000
        assert hashlib.sha256(path.read_bytes()).hexdigest() == asset["hash"]
        skin = Model(path)
        text = (INDEXES / (name + ".luau")).read_text()
        skin_hash = module_hash(text)
        assert f'sourceHash = "{source_hash}"' in text and skin_hash == asset["module"]
        assert name + ' = { id = ' + asset["assetId"] + ', hash = "' + skin_hash + '" }' in MODEL_DATA
        surfaces = packing["surfaces"](text)
        skin_boxes = boxes(text)
        batch, seen, owner = None, set(), None
        start = len(report)
        for line in text.splitlines():
            current = COVER.match(line)
            if current:
                assert not batch
                owner = int(current[1])
                batch = wanted.pop(owner)
                continue
            match = packing["BATCH"].search(line)
            if not match:
                continue
            chunk = int(match[1])
            bodies, sources = map(packing["numbers"], match.groups()[1:])
            assert chunk not in seen and len(bodies) == len(sources) > 0
            seen.add(chunk)
            placements = list(zip(bodies, sources))
            for pair in placements:
                batch.remove(pair)
                assert surfaces[chunk] == source_surfaces[pair[1]]
            row = stream(original, skin, chunk, placements, original_boxes, skin_boxes[chunk])
            report.append(dict(group=name, hash=skin_hash, owner=owner, **row))
        assert not batch and seen == skin.parts.keys()
        rows = report[start:]
        shards.append(dict(group=name, skins=len(rows), joints=sum(len(r["sources"]) for r in rows),
                           payloadBytes=sum(r["bytes"] for r in rows), **asset))
    assert not wanted and sum(len(r["sources"]) for r in report) == selected["placements"]
    return dict(level=level, sourceHash=source_hash, sourceUploaded=source_name in ASSETS,
                houses=houses, skins=len(report), stockPlacements=stock["placements"],
                rawPlacements=retained["placements"], joints=selected["placements"],
                hybridPlacements=retained["placements"] + len(report),
                stock=stock, raw=retained, selected=selected, shards=shards, report=report,
                bytes=sum(r["bytes"] for r in report), vertices=sum(r["vertices"] for r in report),
                triangles=sum(r["triangles"] for r in report), peakJoints=max(len(r["sources"]) for r in report),
                maxPivotError=max(r["maxPivotError"] for r in report),
                repeatedFaces=sum(r["repeatedFaces"] for r in report))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("levels", nargs="*", metavar="LEVEL")
    parser.add_argument("--pins", type=Path, help="Optional Neighborhood kit inventory.json")
    args = parser.parse_args()
    result = {}
    for level in args.levels or LEVELS:
        assert level in LEVELS and level not in result, level
        result[level] = verify(level)
    if args.pins:
        pins = json.loads(args.pins.read_text())
        current = result["Neighborhood"]
        assert pins["sourceHash"] == current["sourceHash"]
        rows = {(r["group"], r["chunk"]): r for r in current["report"]}
        for pin in pins["report"]:
            row = rows.pop((pin["group"], pin["chunk"]))
            for key in ("hash", "owner", "sources", "bodies", "box", "bytes", "rawSha256"):
                assert row[key] == pin[key], (pin["group"], pin["chunk"], key)
        assert not rows
    print(json.dumps(result, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
