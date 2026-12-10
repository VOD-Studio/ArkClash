#!/usr/bin/env python3
"""将 release-please 生成的发版 PR 文件与标题/正文改写为手动指定的版本号。"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

SEMVER_RE = re.compile(r"^v?([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)$")


def normalize_version(raw: str) -> str:
    """校验并规范化版本号（允许可选前缀 v），不合法时抛出 ValueError。"""
    match = SEMVER_RE.fullmatch(raw.strip())
    if not match:
        raise ValueError(f"版本号不合法：{raw!r}（需要如 0.7.1 或 0.7.1-rc.1）")
    return match.group(1)


def rewrite_manifest(content: str, new_version: str) -> tuple[str, str]:
    """读取并更新 .release-please-manifest.json，返回 (旧版本, 新文本)。"""
    data = json.loads(content)
    old_version = data.get(".")
    if not isinstance(old_version, str) or not old_version:
        raise ValueError(".release-please-manifest.json 缺少根版本号 '.'")
    data["."] = new_version
    return old_version, json.dumps(data, ensure_ascii=False, indent=2) + "\n"


def rewrite_app_json5(content: str, old_version: str, new_version: str) -> str:
    """更新 AppScope/app.json5 中带 x-release-please-version 标记的 versionName。"""
    pattern = re.compile(
        r'("versionName"\s*:\s*")' + re.escape(old_version) + r'(".*x-release-please-version)'
    )
    updated, count = pattern.subn(rf"\g<1>{new_version}\g<2>", content, count=1)
    if count != 1:
        raise ValueError(f"未在 AppScope/app.json5 找到版本 {old_version}")
    return updated


def rewrite_changelog_heading(content: str, old_version: str, new_version: str) -> str:
    """只改写首个匹配旧版本的发布标题行（保留更早的历史版本记录）。"""
    esc = re.escape(old_version)
    linked = re.compile(
        rf"^(## \[){esc}(\]\([^)\n]*?\.{{3}}v){esc}(\)[^\n]*)$",
        re.MULTILINE,
    )
    updated, count = linked.subn(rf"\g<1>{new_version}\g<2>{new_version}\g<3>", content, count=1)
    if count == 1:
        return updated
    plain = re.compile(rf"^(## ){esc}(\b[^\n]*)$", re.MULTILINE)
    updated, count = plain.subn(rf"\g<1>{new_version}\g<2>", content, count=1)
    if count == 1:
        return updated
    raise ValueError(f"未在更新日志中找到版本标题 {old_version}")


def rewrite_pr_title(title: str, old_version: str, new_version: str) -> str:
    """改写发版 PR 标题中的版本号（如 chore(main): release 0.8.0 -> 0.7.1）。"""
    pattern = re.compile(r"(\brelease\s+)" + re.escape(old_version) + r"(\b)")
    updated, count = pattern.subn(rf"\g<1>{new_version}\g<2>", title, count=1)
    if count != 1:
        raise ValueError(f"未在 PR 标题 {title!r} 中找到版本 {old_version}")
    return updated


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="改写 release-please 发版 PR 版本号")
    parser.add_argument("--version", required=True, help="目标版本号（如 0.7.1）")
    parser.add_argument("--root", default=".", help="仓库根目录")
    parser.add_argument("--pr-title", default="", help="当前发版 PR 标题")
    parser.add_argument("--pr-body-in", default="", help="当前发版 PR 正文输入文件")
    parser.add_argument("--pr-body-out", default="", help="改写后的 PR 正文输出文件")
    parser.add_argument("--meta-out", default="", help="输出 JSON 元信息（oldVersion/newVersion/changed/prTitle）")
    args = parser.parse_args(argv)

    new_version = normalize_version(args.version)
    root = pathlib.Path(args.root)
    manifest_path = root / ".release-please-manifest.json"
    app_path = root / "AppScope" / "app.json5"
    changelog_path = root / "CHANGELOG.md"

    old_version, new_manifest = rewrite_manifest(manifest_path.read_text(encoding="utf-8"), new_version)
    changed = old_version != new_version

    new_title = args.pr_title
    if changed:
        new_app = rewrite_app_json5(app_path.read_text(encoding="utf-8"), old_version, new_version)
        new_changelog = rewrite_changelog_heading(changelog_path.read_text(encoding="utf-8"), old_version, new_version)
        manifest_path.write_text(new_manifest, encoding="utf-8")
        app_path.write_text(new_app, encoding="utf-8")
        changelog_path.write_text(new_changelog, encoding="utf-8")
        if args.pr_title:
            new_title = rewrite_pr_title(args.pr_title, old_version, new_version)
        if args.pr_body_in and args.pr_body_out:
            body_in = pathlib.Path(args.pr_body_in).read_text(encoding="utf-8")
            body_out = rewrite_changelog_heading(body_in, old_version, new_version)
            pathlib.Path(args.pr_body_out).write_text(body_out, encoding="utf-8")
    elif args.pr_body_in and args.pr_body_out:
        pathlib.Path(args.pr_body_out).write_text(
            pathlib.Path(args.pr_body_in).read_text(encoding="utf-8"), encoding="utf-8"
        )

    meta = {
        "oldVersion": old_version,
        "newVersion": new_version,
        "changed": changed,
        "prTitle": new_title,
    }
    if args.meta_out:
        pathlib.Path(args.meta_out).write_text(json.dumps(meta, ensure_ascii=False) + "\n", encoding="utf-8")
    else:
        print(json.dumps(meta, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except ValueError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        raise SystemExit(1)
