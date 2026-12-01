#!/usr/bin/env python3
import json
import os
import re
import urllib.error
import urllib.request
from pathlib import Path

VERSION = r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)"
RELEASE_MARKER = re.compile(r"<!-- mihomo-manager-build:(\d+);core:(v" + VERSION + r") -->")
CORE_TAG = re.compile(r"android-v(" + VERSION + r")-b([1-9]\d*)-core-(v" + VERSION + r")")


def request_releases(repo, endpoint, token=None):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "Mihomo-Manager-release"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases{endpoint}", headers=headers)
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response), response.headers.get("Link", "")


def latest(repo, token=None):
    try:
        return request_releases(repo, "/latest", token)[0]
    except urllib.error.HTTPError as error:
        if error.code == 404 and repo != "MetaCubeX/mihomo":
            return None
        raise


def published_cores(repo, token):
    page = 1
    while True:
        releases, links = request_releases(repo, f"?per_page=100&page={page}", token)
        for release in releases:
            match = CORE_TAG.fullmatch(release.get("tag_name", ""))
            marker = RELEASE_MARKER.search(release.get("body") or "")
            if (match and marker and match[2] == marker[1] and match[3] == marker[2]
                    and release.get("draft") is False and release.get("prerelease") is True):
                yield int(match[2]), match[3]
        if 'rel="next"' not in links:
            return
        page += 1


def version_parts(value):
    if not re.fullmatch(VERSION, value):
        raise ValueError(f"需要正式版本号：{value}")
    return tuple(map(int, value.split(".")))


def plan():
    spec = Path("pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*(" + VERSION + r")\+(\d+)\s*$", spec, re.MULTILINE)
    if match is None:
        raise ValueError("pubspec.yaml 缺少应用版本或构建号")
    version, code = match[1], int(match[2])
    core = Path("assets/mihomo.version").read_text(encoding="utf-8").strip()
    if not core.startswith("v"):
        raise ValueError("内核版本缺少 v 前缀")
    version_parts(core[1:])
    weekly = os.environ.get("WEEKLY") == "true"
    publish = os.environ.get("PUBLISH") == "true"
    if publish and os.environ.get("REPOSITORY_PRIVATE") == "true":
        raise ValueError("自更新正式发布需要可由客户端访问的公开 GitHub 仓库")
    rebuild = False
    repo, token = os.environ["GITHUB_REPOSITORY"], os.environ.get("GH_TOKEN")
    previous = latest(repo, token) if publish or weekly else None
    source = ""
    previous_version, previous_code, previous_core = (0, 0, 0), 0, core
    if previous:
        tag = previous.get("tag_name", "")
        marker = RELEASE_MARKER.search(previous.get("body") or "")
        if not tag.startswith("v") or marker is None:
            raise ValueError("上一版缺少可比较的版本或 Android 构建记录")
        previous_version, previous_code, previous_core = version_parts(tag[1:]), int(marker[1]), marker[2]
        for core_code, published_core in published_cores(repo, token):
            previous_code = max(previous_code, core_code)
            if version_parts(published_core[1:]) > version_parts(previous_core[1:]):
                previous_core = published_core

    if weekly:
        if publish and previous is None:
            print("请先发布首个带自更新器的正式应用版本。")
            return {"needed": "false"}
        upstream = latest("MetaCubeX/mihomo")
        upstream_tag = upstream.get("tag_name", "")
        if not upstream_tag.startswith("v") or upstream.get("draft") or upstream.get("prerelease"):
            raise ValueError("上游未返回正式内核版本")
        upstream_version = version_parts(upstream_tag[1:])
        if upstream_version <= version_parts(previous_core[1:]):
            print("上游正式内核版本无需更新。")
            return {"needed": "false"}
        if previous:
            source = previous["tag_name"]
            version = source[1:]
        code, core = (previous_code if previous else code) + 1, upstream_tag
        rebuild = True
    elif publish:
        if os.environ.get("GITHUB_REF_NAME") != f"v{version}":
            raise ValueError("正式发布的标签必须与 pubspec.yaml 版本一致")
        if version_parts(version) <= previous_version or code <= previous_code:
            raise ValueError("应用版本与 Android 构建号必须同时递增")
        if version_parts(core[1:]) < version_parts(previous_core[1:]):
            core, rebuild = previous_core, True

    if not 0 < code <= 2_100_000_000:
        raise ValueError("Android 构建号不在有效范围内")
    return {
        "needed": "true",
        "version": version,
        "android_version": f"{version}-{core}" if weekly else version,
        "code": str(code),
        "core": core,
        "rebuild": str(rebuild).lower(),
        "publish": str(publish).lower(),
        "tag": f"android-v{version}-b{code}-core-{core}" if weekly else f"v{version}",
        "source": source,
    }


if __name__ == "__main__":
    outputs = plan()
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        for name, value in outputs.items():
            file.write(f"{name}={value}\n")
