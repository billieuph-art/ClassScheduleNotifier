#!/usr/bin/env python3
"""Read the XcodeGen version, or prepare the next Classio release."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "project.yml"
MARKETING = r'(?m)^    MARKETING_VERSION: "(\d+)\.(\d+)"$'
BUILD = r'(?m)^    CURRENT_PROJECT_VERSION: "(\d+)"$'
TAG = re.compile(r"classio-(\d+)\.(\d+)-(\d+)")


def current(source):
    versions = re.findall(MARKETING, source)
    builds = re.findall(BUILD, source)
    if len(versions) != 1 or len(builds) != 1:
        raise SystemExit("Expected one MARKETING_VERSION and one CURRENT_PROJECT_VERSION in project.yml")
    return (*map(int, versions[0]), int(builds[0]))


def following(version):
    major, minor, build = version
    return major, minor + 1, build + 1


def tag(version):
    major, minor, build = version
    return f"classio-{major}.{minor}-{build}"


def previous():
    refs = subprocess.check_output(["git", "tag", "--list", "classio-*"], cwd=ROOT, text=True)
    releases = [tuple(map(int, m.groups())) for ref in refs.splitlines() if (m := TAG.fullmatch(ref))]
    if not releases:
        raise SystemExit("No previous Classio release found. Fetch tags with git fetch --tags.")
    return max(releases, key=lambda value: value[2])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--next", action="store_true", help="Advance both versions once after publication")
    modes.add_argument("--check", action="store_true", help="Check against the latest published tag")
    args = parser.parse_args()

    source = PROJECT.read_text()
    version = current(source)
    if args.next:
        latest = previous()
        if version != latest:
            raise SystemExit(f"Refusing to skip a version. Latest tag is {tag(latest)}, project is {tag(version)}")
        version = following(version)
        major, minor, build = version
        source = re.sub(MARKETING, f'    MARKETING_VERSION: "{major}.{minor}"', source)
        source = re.sub(BUILD, f'    CURRENT_PROJECT_VERSION: "{build}"', source)
        PROJECT.write_text(source)
    elif args.check:
        expected = following(previous())
        if version != expected:
            raise SystemExit(f"Expected {tag(expected)}, got {tag(version)}. Run Scripts/release_version.py --next.")

    major, minor, build = version
    print(f"version={major}.{minor}")
    print(f"build={build}")
    print(f"tag={tag(version)}")


if __name__ == "__main__":
    main()
