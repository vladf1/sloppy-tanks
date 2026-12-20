"""Compare each exported house skin against its original body mesh and index."""

from argparse import ArgumentParser
from collections import Counter
import json
from pathlib import Path
import re
import struct

LEVELS = ("Village", "Neighborhood", "StressTest", "Superstress", "Harbor", "Quarry")
MODELS = Path("roblox/build/models")
INDEXES = Path("roblox/src/meshes")
INDEX_CODES = {5123: "H", 5125: "I"}
HOUSE = re.compile(r"^\t\[(\d+)\] = \{\n(.*?)^\t\},", re.M | re.S)
BATCH = re.compile(
    r"chunk = (\d+), bodies = \{([^}]*)\}, sources = \{([^}]*)\}"
)
SURFACE = re.compile(r'(?:material = "\w+"|image = \d+|seeThrough = true)')


class Model:
    def __init__(self, path):
        raw = path.read_bytes()
        assert raw[:4] == b"glTF", path
        size, kind = struct.unpack_from("<II", raw, 12)
        assert kind == 0x4E4F534A, path
        self.meta = json.loads(raw[20:20 + size])
        self.binary = memoryview(raw)[28 + size:]
        self.parts = {
            int(node["name"][1:]): (node, self.meta["meshes"][node["mesh"]]["primitives"][0])
            for node in self.meta["nodes"]
            if "mesh" in node
        }

    def accessor(self, pointer):
        return self.meta["accessors"][pointer]

    def data(self, pointer):
        accessor = self.accessor(pointer)
        view = self.meta["bufferViews"][accessor["bufferView"]]
        assert not accessor.get("byteOffset") and "byteStride" not in view
        start = view["byteOffset"]
        return self.binary[start:start + view["byteLength"]]

    def indices(self, primitive, first, count):
        pointer = primitive["indices"]
        code = INDEX_CODES[self.accessor(pointer)["componentType"]]
        return struct.unpack_from(f"<{count}{code}", self.data(pointer), first * struct.calcsize(code))


def numbers(text):
    return [int(value) for value in re.findall(r"\d+", text)]


def surfaces(index):
    chunks = index.split("\n\tchunks = {\n", 1)[1].split("\n\t},", 1)[0]
    return [None, *(SURFACE.findall(line) for line in chunks.splitlines())]


def houses(level, hybrid):
    path = INDEXES / f"Ruins_{level}.luau"
    if not path.is_file():
        return {}, {}
    packed, ordinary = {}, {}
    for cover, entry in HOUSE.findall(path.read_text()):
        if not re.search(r"^\t\tplinth = ", entry, re.M) or re.search(r"^\t\ttower = true,", entry, re.M):
            continue
        ruin = re.search(r"^\t\truin = \{([^}]*)\}", entry, re.M)[1]
        rows = re.findall(r"^\t\t\t\{ (first = .*?) chunks = \{([^}]*)\}", entry, re.M)
        expected = {(0, source) for source in numbers(ruin)}
        raw = set()
        by_coarse = {}
        for body, (fields, chunks) in enumerate(rows, 1):
            flags = set(re.findall(r"(\w+) = true", fields))
            fixed = bool(flags & {"stub", "brick", "glass"})
            untinted_shatter = "roof" in flags and bool(flags & {"sheet", "floor"})
            target = expected if not hybrid or fixed or untinted_shatter else raw
            target.update((body, source) for source in numbers(chunks))
            group = re.search(r"coarse = ([1-9]\d*)", fields)
            if group and not fixed:
                by_coarse.setdefault(group[1], set()).add(untinted_shatter)
        if hybrid:
            assert all(len(key) == 1 for key in by_coarse.values()), (level, cover)
        packed[int(cover)], ordinary[int(cover)] = expected, raw
    return packed, ordinary


def compare_batch(original, packed, mesh, pairs):
    node, draw = packed.parts[mesh]
    skin = packed.meta["skins"][node["skin"]]
    names = [packed.meta["nodes"][joint]["name"] for joint in skin["joints"]]
    assert names == [f"r{mesh}", *(f"b{mesh}_{i}" for i in range(1, len(pairs) + 1))]
    attrs = draw["attributes"]
    joints = packed.data(attrs["JOINTS_0"])
    weights = packed.data(attrs["WEIGHTS_0"])
    rigid_weight = struct.pack("<4f", 1, 0, 0, 0)
    vertices = corners = 0
    for slot, (_, source) in enumerate(pairs, 1):
        _, body = original.parts[source]
        src_attrs = body["attributes"]
        assert src_attrs.keys() == attrs.keys() - {"JOINTS_0", "WEIGHTS_0"}
        count = original.accessor(src_attrs["POSITION"])["count"]
        for name, accessor in src_attrs.items():
            source_type = original.accessor(accessor)
            target_type = packed.accessor(attrs[name])
            for field in ("type", "componentType", "normalized"):
                assert source_type.get(field) == target_type.get(field)
            data = original.data(accessor)
            assert len(data) % count == 0
            start = vertices * (len(data) // count)
            assert packed.data(attrs[name])[start:start + len(data)] == data, (mesh, source, name)
        assert joints[vertices * 4:(vertices + count) * 4] == bytes((slot, 0, 0, 0)) * count
        assert weights[vertices * 16:(vertices + count) * 16] == rigid_weight * count
        size = original.accessor(body["indices"])["count"]
        expected = tuple(vertices + index for index in original.indices(body, 0, size))
        assert packed.indices(draw, corners, size) == expected, (mesh, source, "indices")
        vertices += count
        corners += size
    assert packed.accessor(attrs["POSITION"])["count"] == vertices
    assert packed.accessor(draw["indices"])["count"] == corners and corners % 3 == 0
    return vertices, corners // 3


def verify(level, hybrid):
    expected, ordinary = houses(level, hybrid)
    stats = Counter(houses=len(expected), ordinary_placements=sum(map(len, ordinary.values())))
    prefix = "HouseHybrid" if hybrid else "HouseSkins"
    if expected:
        original = Model(MODELS / f"Bodies_{level}.glb")
        for cover, raw in ordinary.items():
            assert not raw & expected[cover], (level, cover)
            assert all(source in original.parts for _, source in raw), (level, cover)
        source_index = (INDEXES / f"Bodies_{level}.luau").read_text()
        source_hash = re.search(r'\bhash = "([0-9a-f]+)"', source_index)[1]
        source_surfaces = surfaces(source_index)
    for path in sorted(MODELS.glob(f"{prefix}_{level}_*.glb")):
        assert expected, path
        packed = Model(path)
        index = (INDEXES / f"{path.stem}.luau").read_text()
        assert f'sourceHash = "{source_hash}"' in index
        packed_surfaces = surfaces(index)
        stats.update(shards=1, glb_bytes=path.stat().st_size)
        assert path.stat().st_size <= 16_000_000, path
        batches = {}
        used_meshes = set()
        wanted = None
        for line in index.splitlines():
            house = re.match(r"^\t\t\[(\d+)\] = \{", line)
            if house:
                cover = int(house[1])
                wanted = expected.pop(cover)
                batches[cover] = wanted
                continue
            batch = BATCH.search(line)
            if not batch:
                continue
            mesh, bodies, sources = int(batch[1]), numbers(batch[2]), numbers(batch[3])
            assert len(bodies) == len(sources), (path, mesh)
            placements = list(zip(bodies, sources))
            assert wanted is not None and placements and set(placements) <= wanted, path
            assert mesh not in used_meshes, (path, mesh)
            used_meshes.add(mesh)
            for pair in placements:
                wanted.remove(pair)
                assert source_surfaces[pair[1]] == packed_surfaces[mesh], (path, cover, pair)
            vertices, triangles = compare_batch(original, packed, mesh, placements)
            stats.update(meshes=1, placements=len(placements), vertices=vertices, triangles=triangles)
        assert used_meshes == packed.parts.keys(), path
        assert all(not pieces for pieces in batches.values()), (path, batches)
    assert not expected, (level, expected.keys())
    return stats


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("levels", nargs="*", metavar="LEVEL")
    parser.add_argument("--hybrid", action="store_true")
    args = parser.parse_args()
    if unknown := set(args.levels) - set(LEVELS):
        parser.error("unknown level: " + ", ".join(sorted(unknown)))
    columns = ("houses", "meshes", "placements", "vertices", "triangles", "shards", "glb_bytes")
    if args.hybrid:
        columns += ("ordinary_placements",)
    print("level," + ",".join(columns))
    totals = Counter()
    for level in args.levels or LEVELS:
        result = verify(level, args.hybrid)
        print(level + "," + ",".join(str(result[key]) for key in columns))
        totals.update(result)
    print("Total," + ",".join(str(totals[key]) for key in columns))


if __name__ == "__main__":
    main()
