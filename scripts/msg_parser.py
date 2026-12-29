"""Shared pure-Python decoder for WeChat 4.x message payloads.

Turns raw XML app messages (type 49: quotes, links, files, merged forwards, mini-programs,
transfers, red packets) and system XML hints (type 10000/10002) into clean, readable text
so chat exports, word clouds, and MCP search stay free of raw XML noise.
"""
from __future__ import annotations

import html
import re
from typing import Dict

KIND_LABELS: Dict[int, str] = {
    1: "文本",
    3: "图片",
    34: "语音",
    42: "名片",
    43: "视频",
    47: "表情",
    48: "位置",
    49: "应用消息",
    50: "通话",
    10000: "系统消息",
    10002: "撤回",
}

_GROUP_PREFIX_RE = re.compile(r"^[a-zA-Z0-9_@.-]{1,90}:\r?\n")
_TAG_RE = re.compile(r"<[^>]+>")
_CDATA_RE = re.compile(r"<!\[CDATA\[(.*?)\]\]>", re.S)


def _xml_raw_field(xml: str, tag: str) -> str:
    m = re.search(rf"<{tag}(?:\s[^>]*)?>(.*?)</{tag}>", xml, re.S | re.I)
    return m.group(1) if m else ""


def _xml_field(xml: str, tag: str) -> str:
    val = _xml_raw_field(xml, tag)
    if not val:
        return ""
    cm = _CDATA_RE.fullmatch(val.strip())
    if cm:
        val = cm.group(1)
    return html.unescape(_TAG_RE.sub("", val)).strip()


def _xml_attr(xml: str, tag: str, attr: str) -> str:
    m = re.search(rf"<{tag}\b[^>]*\b{attr}=[\"']([^\"']*)[\"']", xml, re.I)
    return html.unescape(m.group(1)).strip() if m else ""


def strip_group_prefix(text: str) -> str:
    return _GROUP_PREFIX_RE.sub("", text, count=1)


def _parse_app_message(xml: str) -> str:
    app_type = _xml_field(xml, "type")
    title = _xml_field(xml, "title")
    des = _xml_field(xml, "des")
    refer_raw = _xml_raw_field(xml, "refermsg")
    source_name = _xml_field(xml, "sourcedisplayname")

    if app_type == "57":
        # Reply / quote message
        quote_text = _xml_field(refer_raw, "content") if refer_raw else ""
        if "<msg" in quote_text or "<?xml" in quote_text:
            quote_text = _xml_field(quote_text, "title") or "消息"
        quote_snip = quote_text.replace("\n", " ")[:40]
        if title and quote_snip:
            return f"{title}（回复：{quote_snip}）"
        return title or "[引用消息]"
    if app_type == "6":
        return f"[文件] {title}" if title else "[文件]"
    if app_type == "19":
        return f"[合并转发] {title}" if title else "[合并转发的聊天记录]"
    if app_type in ("33", "36"):
        label = source_name or "小程序"
        return f"[{label}] {title}" if title else f"[{label}]"
    if app_type == "2000":
        fee = _xml_field(xml, "feedesc")
        return f"[转账] {fee}" if fee else "[转账]"
    if app_type == "2001":
        wish = _xml_field(xml, "sendertitle") or title
        return f"[红包] {wish}" if wish else "[红包]"
    if app_type == "5":
        return f"[链接] {title}" if title else f"[链接] {des[:40]}" if des else "[链接]"
    if app_type == "3":
        return f"[音乐] {title}" if title else "[音乐]"
    if app_type == "4":
        return f"[视频链接] {title}" if title else "[视频链接]"
    if app_type == "51":
        return f"[视频号] {title or des[:40]}" if (title or des) else "[视频号]"
    if app_type == "62":
        return "[拍一拍]"

    if title:
        return title
    if des:
        return des[:80]
    return "[应用消息]"


def _parse_system_message(raw: str, base_type: int) -> str:
    if "<" not in raw:
        return raw.strip()
    template = _xml_field(raw, "template")
    if template:
        cleaned = re.sub(r"\$\{[^}]+\}", "", template).strip()
        if cleaned:
            return cleaned
    if base_type == 10002 or "revokemsg" in raw:
        replaced = _xml_field(raw, "replacemsg")
        return replaced or "撤回了一条消息"
    stripped = html.unescape(_TAG_RE.sub("", raw)).strip()
    return stripped or "[系统消息]"


def format_message_text(raw: str, base_type: int, *, is_group: bool = False) -> str:
    """Return human-readable text for any WeChat message type."""
    text = raw or ""
    if is_group and base_type in (1, 49):
        text = strip_group_prefix(text)

    if base_type == 1:
        return text
    if base_type == 49:
        return _parse_app_message(text) if "<" in text else (text.strip() or "[应用消息]")
    if base_type in (10000, 10002):
        return _parse_system_message(text, base_type)
    if base_type == 48:
        label = _xml_attr(text, "location", "label") or _xml_attr(text, "location", "poiname")
        return f"[位置] {label}" if label else "[位置]"
    if base_type == 42:
        nick = _xml_attr(text, "msg", "nickname")
        return f"[名片] {nick}" if nick else "[名片]"
    if base_type == 50:
        return "[通话]"
    if base_type == 3:
        return "[图片]"
    if base_type == 34:
        return "[语音]"
    if base_type == 43:
        return "[视频]"
    if base_type == 47:
        return "[表情]"

    kind_label = KIND_LABELS.get(base_type, "消息")
    return text.strip() if (text.strip() and "<" not in text) else f"[{kind_label}]"


def is_clean_keyword_text(text: str, base_type: int) -> bool:
    """True when `text` is meaningful conversational text suitable for word clouds."""
    if base_type != 1:
        return False
    t = (text or "").strip()
    return bool(t) and not t.startswith("<") and not t.startswith("[")
