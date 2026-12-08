#!/usr/bin/env python3
"""GitHub Release 正式发布后向 Telegram 群组/频道发送更新通知。

环境变量：
  TELEGRAM_BOT_TOKEN          机器人 Token（未设置时静默跳过，兼容未配置的 fork）
  TELEGRAM_CHAT_ID            目标群组/频道 ID（如 -1001234567890 或 @channel）
  TELEGRAM_TOPIC_ID           可选，话题群（Forum）的目标 message_thread_id
  TELEGRAM_NOTIFY_PRERELEASE  可选，设为 false 时跳过预发布通知（默认 true）
  RELEASE_TAG                 Release tag，如 v0.7.0
  RELEASE_NAME                可选，Release 标题
  RELEASE_URL                 GitHub Release 页面链接
  RELEASE_BODY                GitHub Release 正文
  RELEASE_PRERELEASE          true / false

支持 --dry-run 打印最终发送的 JSON 载荷而不发起网络请求，供宿主单测与本机调试。
"""
import argparse
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

# Telegram sendMessage 上限为 4096 字符，预留余量避免 HTML 实体展开后超长。
MAX_MESSAGE_CHARS = 3800
MAX_ATTEMPTS = 3

COMMENT_RE = re.compile(r"<!--.*?-->", re.S)
DETAILS_RE = re.compile(r"<details\b[^>]*>.*?</details>", re.I | re.S)
VERIFY_RE = re.compile(r"\n+###\s*校验\b.*$", re.S)
HEADING_RE = re.compile(r"^#{1,6}\s+(.+?)\s*$")
BULLET_RE = re.compile(r"^\s*[-*]\s+(.*\S)\s*$")
INLINE_CODE_RE = re.compile(r"`([^`\n]+)`")
BOLD_RE = re.compile(r"\*\*([^*\n]+)\*\*")
MD_LINK_RE = re.compile(r"\[([^\]\n]+)\]\((https?://[^)\s]+)\)")


def render_inline_html(text: str) -> str:
    """将行内轻量 Markdown 转为安全转义的 Telegram HTML。"""
    placeholders: list[str] = []

    def stash(fragment: str) -> str:
        token = f"\x00TG{len(placeholders)}\x00"
        placeholders.append(fragment)
        return token

    def replace_code(match: re.Match[str]) -> str:
        return stash(f"<code>{html.escape(match.group(1), quote=False)}</code>")

    def replace_link(match: re.Match[str]) -> str:
        label = html.escape(match.group(1), quote=False)
        href = html.escape(match.group(2), quote=True)
        return stash(f'<a href="{href}">{label}</a>')

    work = INLINE_CODE_RE.sub(replace_code, text)
    work = MD_LINK_RE.sub(replace_link, work)
    work = html.escape(work, quote=False)
    work = BOLD_RE.sub(r"<b>\1</b>", work)

    for idx, fragment in enumerate(placeholders):
        work = work.replace(f"\x00TG{idx}\x00", fragment)
    return work


def extract_user_notes(raw_body: str) -> list[str]:
    """裁掉隐藏标记、<details> 技术明细与校验段，转为 Telegram HTML 行列表。"""
    cleaned = COMMENT_RE.sub("", raw_body or "")
    cleaned = DETAILS_RE.sub("", cleaned)
    cleaned = VERIFY_RE.sub("", cleaned).strip()

    lines: list[str] = []
    for raw_line in cleaned.splitlines():
        stripped = raw_line.strip()
        if not stripped:
            if lines and lines[-1] != "":
                lines.append("")
            continue
        hm = HEADING_RE.match(stripped)
        if hm:
            if lines and lines[-1] != "":
                lines.append("")
            lines.append(f"<b>{html.escape(hm.group(1).strip(), quote=False)}</b>")
            continue
        bm = BULLET_RE.match(raw_line)
        if bm:
            lines.append(f"• {render_inline_html(bm.group(1).strip())}")
            continue
        lines.append(render_inline_html(stripped))

    while lines and lines[-1] == "":
        lines.pop()

    if not lines:
        return ["<b>体验优化</b>", "• 常规稳定性优化与问题修复"]
    return lines


def build_message(tag: str, prerelease: bool, release_url: str, raw_body: str) -> str:
    kind = "预发布" if prerelease else "正式发布"
    header = f"<b>ArkClash {html.escape(tag, quote=False)} {kind}</b>"
    footer_lines: list[str] = []
    if release_url.startswith(("https://", "http://")):
        href = html.escape(release_url, quote=True)
        footer_lines.append(f'<a href="{href}">查看 GitHub Release 与下载</a>')

    footer = "\n".join(footer_lines)
    # 留出标题、截断提示与底部链接的空间，按整行截断避免破坏 HTML 标签配对。
    ellipsis_line = "…（内容较长，完整更新日志请查看发布页）"
    overhead = len(header) + 2 + (len(footer) + 2 if footer else 0) + len(ellipsis_line) + 2
    budget = max(200, MAX_MESSAGE_CHARS - overhead)

    body_lines = extract_user_notes(raw_body)
    kept: list[str] = []
    used = 0
    truncated = False
    for line in body_lines:
        extra = len(line) + (1 if kept else 0)
        if used + extra > budget:
            truncated = True
            break
        kept.append(line)
        used += extra

    while kept and kept[-1] == "":
        kept.pop()
    if truncated:
        if kept:
            kept.append("")
        kept.append(ellipsis_line)

    parts = [header, "\n".join(kept)]
    if footer:
        parts.append(footer)
    return "\n\n".join(part for part in parts if part)


def parse_topic_id(raw: str) -> int | None:
    value = raw.strip()
    if not value:
        return None
    if not value.isdigit() or int(value) <= 0:
        raise ValueError("TELEGRAM_TOPIC_ID 必须为正整数")
    return int(value)


def build_payload(
    chat_id: str,
    tag: str,
    prerelease: bool,
    release_url: str,
    raw_body: str,
    topic_id: int | None = None,
) -> dict[str, object]:
    payload: dict[str, object] = {
        "chat_id": chat_id,
        "text": build_message(tag, prerelease, release_url, raw_body),
        "parse_mode": "HTML",
        "link_preview_options": {"is_disabled": True},
    }
    if topic_id is not None:
        payload["message_thread_id"] = topic_id
    if release_url.startswith("https://"):
        payload["reply_markup"] = {
            "inline_keyboard": [[{"text": "查看更新与下载", "url": release_url}]]
        }
    return payload


def sanitize(text: str, token: str) -> str:
    return text.replace(token, "***") if token else text


def send_telegram(token: str, payload: dict[str, object]) -> None:
    url = f"https://api.telegram.org/bot{token}/sendMessage"
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")

    for attempt in range(1, MAX_ATTEMPTS + 1):
        req = urllib.request.Request(
            url,
            data=data,
            headers={"Content-Type": "application/json; charset=utf-8"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                result = json.loads(resp.read().decode("utf-8"))
                if not result.get("ok"):
                    desc = str(result.get("description", "unknown error"))
                    raise RuntimeError(f"Telegram API 返回失败：{desc}")
                return
        except urllib.error.HTTPError as err:
            raw_err = err.read().decode("utf-8", errors="replace")
            retry_after = 0
            if err.code == 429:
                try:
                    retry_after = int(json.loads(raw_err).get("parameters", {}).get("retry_after", 5))
                except Exception:
                    retry_after = 5
            if attempt < MAX_ATTEMPTS and (err.code == 429 or err.code >= 500):
                delay = min(30, max(2, retry_after or attempt * 3))
                print(
                    f"Telegram 请求返回 HTTP {err.code}，{delay}s 后重试（{attempt}/{MAX_ATTEMPTS}）",
                    file=sys.stderr,
                )
                time.sleep(delay)
                continue
            safe_err = sanitize(raw_err, token)
            raise RuntimeError(f"Telegram 请求失败（HTTP {err.code}）：{safe_err}") from None
        except urllib.error.URLError as err:
            if attempt < MAX_ATTEMPTS:
                delay = attempt * 3
                print(
                    f"Telegram 网络异常，{delay}s 后重试（{attempt}/{MAX_ATTEMPTS}）",
                    file=sys.stderr,
                )
                time.sleep(delay)
                continue
            safe_reason = sanitize(str(err.reason), token)
            raise RuntimeError(f"Telegram 网络失败：{safe_reason}") from None


def main() -> int:
    ap = argparse.ArgumentParser(description="发送 ArkClash GitHub Release 通知到 Telegram")
    ap.add_argument("--dry-run", action="store_true", help="仅打印 JSON 载荷，不发起网络请求")
    args = ap.parse_args()

    token = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
    chat_id = os.environ.get("TELEGRAM_CHAT_ID", "").strip()
    tag = os.environ.get("RELEASE_TAG", "").strip()
    release_url = os.environ.get("RELEASE_URL", "").strip()
    raw_body = os.environ.get("RELEASE_BODY", "")
    prerelease = os.environ.get("RELEASE_PRERELEASE", "").strip().lower() == "true"
    notify_prerelease = os.environ.get("TELEGRAM_NOTIFY_PRERELEASE", "true").strip().lower() != "false"

    if prerelease and not notify_prerelease:
        print(f"已关闭预发布通知（TELEGRAM_NOTIFY_PRERELEASE=false），跳过 {tag}")
        return 0

    if not args.dry_run and (not token or not chat_id):
        print("未配置 TELEGRAM_BOT_TOKEN 或 TELEGRAM_CHAT_ID，跳过 Telegram 通知")
        return 0

    if not tag:
        print("缺少 RELEASE_TAG", file=sys.stderr)
        return 1

    try:
        topic_id = parse_topic_id(os.environ.get("TELEGRAM_TOPIC_ID", ""))
    except ValueError as err:
        print(str(err), file=sys.stderr)
        return 1

    payload = build_payload(
        chat_id=chat_id or "<dry-run>",
        tag=tag,
        prerelease=prerelease,
        release_url=release_url,
        raw_body=raw_body,
        topic_id=topic_id,
    )

    if args.dry_run:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        return 0

    try:
        send_telegram(token, payload)
    except RuntimeError as err:
        print(str(err), file=sys.stderr)
        return 1

    print(f"已发送 Telegram 发布通知：{tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
