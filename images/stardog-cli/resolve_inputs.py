#!/usr/bin/env python3
"""Resolve reviewed build pins and optional manual workflow overrides."""
import argparse
import json
import os
from pathlib import Path
import re
from urllib.parse import urlsplit

from prepare import InvalidInput, image_reference, pinned_image

FIELDS = {"cli_url", "cli_sha256", "cli_version", "image_version", "python_image", "java_image"}


def resolve(path, overrides=None):
    values = json.loads(path.read_text())
    if not isinstance(values, dict) or set(values) != FIELDS:
        raise InvalidInput("Build pins must contain exactly the required input fields.")
    overrides = overrides or {}
    if set(overrides) - FIELDS:
        raise InvalidInput("Unknown build input override.")
    values.update({key: value for key, value in overrides.items() if value})
    if any(not isinstance(value, str) or not value or re.search(r"[\x00-\x20\x7f]", value) for value in values.values()):
        raise InvalidInput("Build inputs must be non-empty single-line strings without whitespace.")
    url = urlsplit(values["cli_url"])
    if url.scheme != "https" or url.netloc != "downloads.stardog.com" or url.query or url.fragment or not url.path.endswith(".zip"):
        raise InvalidInput("Use an official credential-free downloads.stardog.com HTTPS ZIP URL.")
    if not re.fullmatch(r"[0-9a-f]{64}", values["cli_sha256"]):
        raise InvalidInput("A reviewed CLI SHA-256 is required.")
    image_reference(values["cli_version"], values["image_version"], "amd64")
    pinned_image(values["python_image"])
    pinned_image(values["java_image"])
    values["artifact_name"] = f"stardog-cli-client-{values['image_version']}-cli{values['cli_version']}-amd64-validation"
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pins", type=Path, default=Path(__file__).with_name("build-inputs.json"))
    args = parser.parse_args()
    try:
        values = resolve(args.pins, {key: os.environ.get("INPUT_" + key.upper(), "") for key in FIELDS})
        if "GITHUB_OUTPUT" in os.environ:
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as stream:
                for key, value in sorted(values.items()):
                    stream.write(f"{key}={value}\n")
        print(f"Validated client image inputs: image {values['image_version']}, CLI {values['cli_version']}, linux/amd64")
    except (OSError, ValueError, TypeError):
        parser.exit(1, "Invalid client image build pins or workflow overrides; no image was built.\n")


if __name__ == "__main__":
    main()
