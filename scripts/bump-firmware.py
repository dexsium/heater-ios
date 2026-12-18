#!/usr/bin/env python3
"""Bump only the cloud ESP32 firmware, without changing the iOS version."""
import argparse
import pathlib
import re

FIRMWARE = pathlib.Path(__file__).resolve().parent.parent / "firmware"
VERSION = re.compile(r'(?m)^\+String version = "(\d+)\.(\d+)\.(\d+)";$')
BUILD = re.compile(r'(?m)^    cJSON_AddNumberToObject\(root, "firmwareBuild", (\d+)\);$')


def bump(folder: pathlib.Path, kind: str, dry_run: bool = False) -> str:
    patch = folder / "cloud-runtime.patch"
    header = folder / "wifi_join.h"
    source = patch.read_text(encoding="utf-8")
    info = header.read_text(encoding="utf-8")
    versions, builds = VERSION.findall(source), BUILD.findall(info)
    if len(versions) != 1 or len(builds) != 1:
        raise ValueError("Ожидается одна версия прошивки и один номер сборки")
    major, minor, fix = map(int, versions[0])
    build = int(builds[0]) + 1
    if kind == "major":
        major, minor, fix = major + 1, 0, 0
    elif kind == "minor":
        minor, fix = minor + 1, 0
    elif kind == "patch":
        fix += 1
    elif kind != "build":
        raise ValueError("Неизвестный шаг версии")
    if build > 2147483647:
        raise ValueError("Номер сборки вне допустимого диапазона")
    version = f"{major}.{minor}.{fix}"
    if not dry_run:
        if kind != "build":
            patch.write_text(VERSION.sub(f'+String version = "{version}";', source), encoding="utf-8", newline="\n")
        try:
            header.write_text(BUILD.sub(f'    cJSON_AddNumberToObject(root, "firmwareBuild", {build});', info),
                              encoding="utf-8", newline="\n")
        except OSError:
            if kind != "build":
                patch.write_text(source, encoding="utf-8", newline="\n")
            raise
    return f"{version} (сборка {build})"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Повысить версию или номер сборки прошивки ESP32")
    parser.add_argument("kind", choices=("major", "minor", "patch", "build"))
    parser.add_argument("--dry-run", action="store_true", help="Показать результат без записи")
    args = parser.parse_args()
    print(bump(FIRMWARE, args.kind, args.dry_run))
