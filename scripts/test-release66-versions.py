#!/usr/bin/env python3
"""Check literal source plists, project settings and final build workflow agree."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import re


PUBLIC68_YAML_SHA256 = "875ea3ab163187d5cb1071d0d04db22975c0768aab773d37c0d4fbd9e6d3bb8c"
PRIVATE_MARKER = b"  mirsa-69-private:\n"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_versions(root, private69=False):
    expected = ("3.3.1", "8.544.71" if private69 else "8.544.68")
    for relative in ["ios-app/Info.plist", "MirsaLiveActivity/Info.plist"]:
        meta = plistlib.loads((root / relative).read_bytes())
        require((meta.get("CFBundleShortVersionString"), meta.get("CFBundleVersion")) == expected, relative)
    project = (root / "project.yml").read_text()
    for key, value in zip(["MARKETING_VERSION", "CURRENT_PROJECT_VERSION"], expected):
        require(re.findall(r'^\s*' + key + r':\s*"([^"]+)"', project, re.M) == [value], key)
    workflow = (root / ".github/workflows/final-bundle25.yml").read_text()
    # Public workflow stays at .68 even when private source metadata is .69.
    require(re.findall(r'^\s*MIRSA_RELEASE_BUILD:\s*"([^"]+)"', workflow, re.M) == ["8.544.68"],
            "public GitHub release workflow must remain .68")
    if private69:
        import yaml
        data = (root / "codemagic.yaml").read_bytes()
        require(data.count(PRIVATE_MARKER) == 1, "expected one appended private69 workflow")
        original, _ = data.split(PRIVATE_MARKER, 1)
        require(hashlib.sha256(original).hexdigest() == PUBLIC68_YAML_SHA256,
                "original private68 workflow bytes changed")
        config = yaml.safe_load(data)
        require(set(config) == {"workflows"}, "unexpected Codemagic root configuration")
        require(set(config["workflows"]) == {"mirsa-68-private", "mirsa-69-private"}, "unexpected workflows")
        private = config["workflows"]["mirsa-69-private"]
        require(type(private.get("max_build_duration")) is int and private["max_build_duration"] == 46,
                "private69 hard cap must be 46 minutes")
        require(private.get("instance_type") == "mac_mini_m2", "private69 requires M2")
        require(private.get("environment", {}).get("vars", {}).get("MIRSA_RELEASE_BUILD") == "8.544.71",
                "private69 CI version must be 8.544.71")
        require("triggering" not in private and "publishing" not in private,
                "private69 must not automatically trigger or publish")
        for step in private.get("scripts", []):
            text = step.get("script", "")
            require("MIRSA_RELEASE_BUILD=8.544.68" not in text, "private69 script resets build to .68")
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--private69", action="store_true", help="Require strict private69 source and CI alignment")
    args = parser.parse_args()
    expected = check_versions(Path(__file__).resolve().parents[1], private69=args.private69)
    print("PASS release66 literal main/extension plists, project and CI build alignment", *expected)


if __name__ == "__main__":
    main()
