#!/usr/bin/env python3
"""Increment the project marketing version and/or its local build number."""
import argparse
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent


def increment(source: str, kind: str) -> str:
    version_pattern = r"(?m)^([ \t]*MARKETING_VERSION:[ \t]*)['\"]?(\d+)\.(\d+)\.(\d+)['\"]?[ \t]*$"
    build_pattern = r"(?m)^([ \t]*CURRENT_PROJECT_VERSION:[ \t]*)['\"]?(\d+)['\"]?[ \t]*$"
    versions = list(re.finditer(version_pattern, source))
    builds = list(re.finditer(build_pattern, source))
    if len(versions) != 1 or len(builds) != 1:
        raise ValueError("project.yml must contain exactly one version and one integer build")
    version = versions[0]
    major, minor, patch = (int(value) for value in version.group(2, 3, 4))
    if kind == "major":
        major, minor, patch = major + 1, 0, 0
    elif kind == "minor":
        minor, patch = minor + 1, 0
    elif kind == "patch":
        patch += 1
    elif kind != "build":
        raise ValueError("unknown version increment")
    source = re.sub(version_pattern, lambda match: f"{match.group(1)}'{major}.{minor}.{patch}'", source, count=1)
    source = re.sub(build_pattern, lambda match: f"{match.group(1)}'{int(match.group(2)) + 1}'", source, count=1)
    return source


def main() -> None:
    parser = argparse.ArgumentParser(description="Повысить версию или номер сборки приложения")
    parser.add_argument("kind", choices=("major", "minor", "patch", "build"))
    parser.add_argument("--file", type=pathlib.Path, default=ROOT / "project.yml")
    args = parser.parse_args()
    source = args.file.read_text(encoding="utf-8")
    result = increment(source, args.kind)
    args.file.write_text(result, encoding="utf-8", newline="\n")
    for line in result.splitlines():
        if "MARKETING_VERSION:" in line or "CURRENT_PROJECT_VERSION:" in line:
            print(line.strip())


if __name__ == "__main__":
    main()
