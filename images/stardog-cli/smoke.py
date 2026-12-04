"""Offline runtime checks executed at build time and as the final runtime user."""
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys


def main():
    if sys.version_info < (3, 10) or os.getuid() == 0:
        raise RuntimeError("Python >=3.10 and a non-root runtime are required")
    if not ssl.create_default_context().get_ca_certs():
        raise RuntimeError("Python CA roots are not loaded")
    root = Path("/opt/stardog-auth")
    sys.path.insert(0, str(root / "stardog-auth.pyz"))
    from stardog_auth import Runner  # noqa: F401
    info = json.loads((root / "build-info.json").read_text())
    subprocess.run(["java", "-version"], capture_output=True, check=True, timeout=30)
    for tool in ("stardog", "stardog-admin"):
        output = subprocess.run(["/opt/stardog/bin/" + tool, "version"], capture_output=True,
                                text=True, check=True, timeout=60)
        if not re.search(r"(?<![\w.-])" + re.escape(info["cli_version"]) + r"(?![\w.-])", output.stdout):
            raise RuntimeError("CLI version does not match the verified build input")
    for command in (["stardog-admin", "help", "db", "backup"],
                    ["stardog-admin", "help", "server", "backup"],
                    ["stardog-admin", "help", "db", "list"],
                    [sys.executable, str(root / "stardog-auth.pyz"), "--help"]):
        subprocess.run(command, capture_output=True, check=True, timeout=60)
    print("CLI image offline checks passed; provider exchanges and real backup compatibility require integration validation.")


if __name__ == "__main__":
    main()
