"""Package the Lua utility, road pack and examples without local build files."""

import argparse
import hashlib
from pathlib import Path
import re
import zipfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?", args.tag):
        parser.error("Use a version tag such as v1.0.0")

    root = Path(__file__).resolve().parents[2]
    output = root / "dist"
    output.mkdir(exist_ok=True)
    archive = output / f"GPS-{args.tag}.zip"
    sources = [root / name for name in ("README.md", "LICENSE")]
    for folder in ("includes", "examples", "resources", "docs/images"):
        sources.extend(
            path for path in (root / folder).rglob("*")
            if path.is_file() and "__pycache__" not in path.parts and path.suffix != ".pyc"
        )

    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as package:
        for path in sorted(sources):
            package.write(path, path.relative_to(root).as_posix())

    with zipfile.ZipFile(archive) as package:
        assert package.testzip() is None, "Invalid release archive"
        assert package.read("resources/routes.node") == (root / "resources/routes.node").read_bytes()
        assert not any(name.startswith(("tools/", ".github/", "tests/")) for name in package.namelist())

    checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
    (output / "SHA256SUMS").write_text(f"{checksum}  {archive.name}\n", encoding="utf-8")
    print(f"Prepared {archive.name} ({archive.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
