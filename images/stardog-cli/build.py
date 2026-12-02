#!/usr/bin/env python3
"""Build, smoke-test and export a local client image. Never pushes or publishes."""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

from prepare import image_reference, prepare


def run(command, **kwargs):
    return subprocess.run(command, check=True, **kwargs)


def build(args):
    repo = Path(__file__).resolve().parents[2]
    name = image_reference(args.cli_version, args.image_version, args.architecture)
    archive_name = name.replace(":", "-") + ".tar.gz"
    if args.output.exists():
        raise ValueError("Choose a new output directory; existing artifacts are never overwritten.")
    with tempfile.TemporaryDirectory(prefix="stardog-cli-build-") as directory:
        context = Path(directory) / "context"
        metadata = prepare(args.archive, args.sha256, args.cli_version, args.image_version,
                           args.runtime_image, args.java_image, context, repo)
        run(["docker", "build", "--platform=linux/"+args.architecture, "--network=none",
             "--build-arg", "RUNTIME_IMAGE="+args.runtime_image,
             "--build-arg", "JAVA_IMAGE="+args.java_image,
             "--build-arg", "CLI_VERSION="+args.cli_version,
             "--build-arg", "IMAGE_VERSION="+args.image_version,
             "--tag", name, str(context)])
        run(["docker", "run", "--rm", "--platform=linux/"+args.architecture,
             "--network=none", "--read-only", "--tmpfs", "/tmp:rw,nosuid,nodev",
             "--tmpfs", "/var/opt/stardog:rw,nosuid,nodev,uid=100000,gid=100000",
             "--cap-drop=ALL", "--security-opt=no-new-privileges",
             "--entrypoint", "python3", name, "/opt/stardog-auth/smoke.py"])
        image = json.loads(run(["docker", "image", "inspect", name], capture_output=True).stdout)[0]
        if image["Architecture"] != args.architecture or image["Os"] != "linux":
            raise ValueError("Built image platform does not match the requested platform.")
        args.output.mkdir(parents=True)
        target = args.output / archive_name
        # docker save preserves image configuration/layers/tags; export/import does not.
        with target.open("wb") as raw:
            with gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as compressed:
                with subprocess.Popen(["docker", "image", "save", name], stdout=subprocess.PIPE) as process:
                    try:
                        for chunk in iter(lambda: process.stdout.read(1048576), b""):
                            compressed.write(chunk)
                        if process.wait() != 0:
                            raise RuntimeError("Docker image archive export failed.")
                    finally:
                        process.stdout.close()
        checksum = hashlib.sha256()
        with target.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1048576), b""):
                checksum.update(chunk)
        metadata.update(image_reference=name, image_id=image["Id"], architecture=args.architecture,
                        archive=archive_name, archive_sha256=checksum.hexdigest(),
                        release_ready=False)
        (args.output / "build-info.json").write_text(json.dumps(metadata, indent=2)+"\n")
        (args.output / "SHA256SUMS").write_text(checksum.hexdigest()+"  "+archive_name+"\n")
        print("Built and tested local image archive: "+str(target))
        print("No registry push or GitHub Release publication was performed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--cli-version", required=True)
    parser.add_argument("--image-version", required=True)
    parser.add_argument("--runtime-image", required=True)
    parser.add_argument("--java-image", required=True)
    parser.add_argument("--architecture", choices=("amd64", "arm64"), default="amd64")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        build(args)
    except (OSError, ValueError, subprocess.CalledProcessError, RuntimeError):
        parser.exit(1, "Client image build failed; no image was published. Check the preceding validation/build output.\n")


if __name__ == "__main__":
    main()
