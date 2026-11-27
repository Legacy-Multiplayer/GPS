"""Create small route fixtures and run the pure Lua GPS checks."""

import argparse
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lua", default="lua", help="Lua 5.3+ executable")
    args = parser.parse_args()

    root = Path(__file__).resolve().parent.parent

    nodes = {
        1: {"position": (0, 0, 0), "edges": {2: 100, 3: 10}},
        2: {"position": (100, 0, 0), "edges": {4: math.hypot(90, 10)}},
        3: {"position": (0, 10, 0), "edges": {4: 10}},
        4: {"position": (10, 10, 0), "edges": {}},
        5: {"position": (-50, 0, 0), "edges": {}},
    }
    # Small independent binary fixture; no GTA converter is needed for checks.
    records = bytearray()
    edges = bytearray()
    indices = {node_id: index for index, node_id in enumerate(nodes)}
    for node_id, node in nodes.items():
        records.extend(struct.pack("<IfffIHH", node_id, *node["position"],
                                   len(edges) // 8, len(node["edges"]), 0))
        for target, cost in node["edges"].items():
            edges.extend(struct.pack("<If", indices[target], cost))
    payload = records + edges
    valid = struct.pack("<4sHHIIII", b"LGPS", 1, 24, len(nodes), len(edges) // 8,
                        len(payload), zlib.crc32(payload)) + payload

    def rewrite_checksum(data):
        data = bytearray(data)
        struct.pack_into("<I", data, 20, zlib.crc32(data[24:]))
        return data

    with tempfile.TemporaryDirectory(prefix="legacy-gps-checks-") as temporary:
        folder = Path(temporary)
        (folder / "valid.node").write_bytes(valid)
        (folder / "other.node").write_bytes(valid)
        (folder / "truncated.node").write_bytes(valid[:-1])

        corrupt = bytearray(valid)
        corrupt[-1] ^= 1
        (folder / "checksum.node").write_bytes(corrupt)

        wrong_version = bytearray(valid)
        struct.pack_into("<H", wrong_version, 4, 999)
        (folder / "version.node").write_bytes(wrong_version)

        invalid_edge = bytearray(valid)
        struct.pack_into("<I", invalid_edge, 24 + len(nodes) * 24, 99999)
        (folder / "edge.node").write_bytes(rewrite_checksum(invalid_edge))

        duplicate = bytearray(valid)
        struct.pack_into("<I", duplicate, 24 + 24, 1)
        (folder / "duplicate.node").write_bytes(rewrite_checksum(duplicate))

        invalid_position = bytearray(valid)
        struct.pack_into("<f", invalid_position, 24 + 4, float("nan"))
        (folder / "nan.node").write_bytes(rewrite_checksum(invalid_position))

        invalid_range = bytearray(valid)
        struct.pack_into("<I", invalid_range, 24 + 16, 10)
        (folder / "range.node").write_bytes(rewrite_checksum(invalid_range))

        subprocess.run([args.lua, "tests/check-gps.lua", str(folder)], cwd=root, check=True)


if __name__ == "__main__":
    main()
