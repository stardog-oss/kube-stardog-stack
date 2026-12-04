#!/usr/bin/env python3
"""Verify an official CLI archive and prepare a minimal Docker build context."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import zipfile


class InvalidInput(ValueError):
    pass


def pinned_image(value):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:/-]*@sha256:[0-9a-f]{64}", value):
        raise InvalidInput("Runtime image must be digest-pinned.")
    return value


def version(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9][A-Za-z0-9._-]*)?", value):
        raise InvalidInput("Versions must be explicit release versions, not latest.")
    return value


def image_reference(cli_version, image_version, architecture):
    version(cli_version)
    version(image_version)
    if architecture not in {"amd64", "arm64"}:
        raise InvalidInput("Unsupported client image architecture.")
    # Docker tags do not permit SemVer's + separator. Preserve uniqueness rather
    # than silently mapping two different versions onto the same image tag.
    tag = f"{image_version}-cli{cli_version}-{architecture}"
    if len(tag) > 128 or not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", tag):
        raise InvalidInput("Versions must form a valid Docker tag without + metadata.")
    return "stardog-cli-auth:" + tag


def prepare(archive, expected_sha256, cli_version, image_version, runtime_image, java_image, output, repo):
    version(cli_version)
    version(image_version)
    pinned_image(runtime_image)
    pinned_image(java_image)
    if not re.fullmatch(r"[0-9a-f]{64}", expected_sha256):
        raise InvalidInput("CLI checksum must be a lowercase SHA-256 digest.")
    digest = hashlib.sha256()
    with archive.open("rb") as source:
        for chunk in iter(lambda: source.read(1048576), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected_sha256:
        raise InvalidInput("CLI archive checksum mismatch; no image context was created.")
    if output.exists():
        raise InvalidInput("Build context already exists; choose a new empty output path.")
    with zipfile.ZipFile(archive) as source:
        members = source.infolist()
        files = {}
        total = 0
        if len(members) > 100000:
            raise InvalidInput("CLI archive has too many entries.")
        for member in members:
            name = PurePosixPath(member.filename)
            mode = member.external_attr >> 16
            kind = stat.S_IFMT(mode)
            if name.is_absolute() or ".." in name.parts or "\\" in member.filename:
                raise InvalidInput("CLI archive contains an unsafe path.")
            if kind not in {0, stat.S_IFREG, stat.S_IFDIR}:
                raise InvalidInput("CLI archive links and special entries are not supported.")
            if mode & 0o7000:
                raise InvalidInput("CLI archive contains special permission bits.")
            if not member.is_dir():
                key = name.as_posix()
                if key in files:
                    raise InvalidInput("CLI archive contains duplicate file paths.")
                total += member.file_size
                if total > 4 * 1024**3:
                    raise InvalidInput("CLI archive exceeds the extraction size limit.")
                files[key] = member
        roots = set()
        for name in files:
            path = PurePosixPath(name)
            if path.parts[-2:] == ("bin", "stardog"):
                roots.add(path.parent.parent)
        roots = [root for root in roots if (root / "bin/stardog-admin").as_posix() in files]
        if len(roots) != 1:
            raise InvalidInput("CLI archive must contain one bin/stardog and bin/stardog-admin installation.")
        root = roots[0]
        selected = []
        for name, member in files.items():
            try:
                relative = PurePosixPath(name).relative_to(root)
            except ValueError:
                raise InvalidInput("CLI archive has files outside its installation directory.") from None
            # Distribute the client only, not a full server archive or private files.
            if relative.parts[0] in {"server", "data", "lib"} or "license-key" in relative.name.lower():
                raise InvalidInput("Expected a CLI-only archive without server data, native libs or license keys.")
            selected.append((relative, member))
        output.mkdir(parents=True)
        try:
            installation = output / "cli"
            installation.mkdir()
            for relative, member in selected:
                target = installation / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                with source.open(member) as src, target.open("wb") as dest:
                    shutil.copyfileobj(src, dest)
                target.chmod(0o755 if (member.external_attr >> 16) & 0o111 else 0o644)
            for tool in ("stardog", "stardog-admin"):
                if not os.access(installation / "bin" / tool, os.X_OK):
                    raise InvalidInput("CLI launchers must be executable in the official archive.")
            shutil.copy2(repo / "images/stardog-cli/Dockerfile", output / "Dockerfile")
            shutil.copy2(repo / "tools/stardog-auth/build.py", output / "build.py")
            shutil.copy2(repo / "images/stardog-cli/smoke.py", output / "smoke.py")
            shutil.copytree(repo / "tools/stardog-auth/stardog_auth", output / "stardog_auth",
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
            metadata = {"cli_version": cli_version, "image_version": image_version,
                        "cli_sha256": expected_sha256, "runtime_image": runtime_image,
                        "java_image": java_image,
                        "providers": [], "supported_operations": "remote-cli"}
            (output / "build-info.json").write_text(json.dumps(metadata, indent=2) + "\n")
        except BaseException:
            shutil.rmtree(output)
            raise
    return metadata


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--cli-version", required=True)
    parser.add_argument("--image-version", required=True)
    parser.add_argument("--runtime-image", required=True)
    parser.add_argument("--java-image", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        prepare(args.archive, args.sha256, args.cli_version, args.image_version,
                args.runtime_image, args.java_image, args.output, Path(__file__).resolve().parents[2])
    except (InvalidInput, OSError, zipfile.BadZipFile):
        parser.exit(1, "CLI image context preparation failed. Check the archive, checksum, layout and output path.\n")
    print("Verified CLI archive; prepared image context. No image was published.")


if __name__ == "__main__":
    main()
