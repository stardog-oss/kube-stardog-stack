#!/usr/bin/env python3
"""Build a deterministic, dependency-free zipapp without contacting a registry."""
from pathlib import Path
import argparse
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument("output", type=Path)
args = parser.parse_args()
source = Path(__file__).parent / "stardog_auth"
args.output.parent.mkdir(parents=True, exist_ok=True)
with args.output.open("wb") as stream:
    stream.write(b"#!/usr/bin/env python3\n")
    with zipfile.ZipFile(stream, "w", compression=zipfile.ZIP_STORED) as archive:
        entries = {str(Path("stardog_auth") / p.name): p.read_bytes() for p in source.glob("*.py")}
        entries["__main__.py"] = b"from stardog_auth.__main__ import main\nraise SystemExit(main())\n"
        for name, data in sorted(entries.items()):
            entry = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
            entry.external_attr = 0o644 << 16
            archive.writestr(entry, data)
args.output.chmod(0o755)
