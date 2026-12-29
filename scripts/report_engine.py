"""Year / Quarter / Multi-Year interactive HTML report generator with pure-SVG word cloud.

Zero third-party dependencies, zero external CDN requests. Designed to look like a calm,
screenshot-worthy personal memory capsule rather than a spreadsheet dump.
"""
from __future__ import annotations

from collections import Counter
import datetime as dt
import html
import json
import math
from pathlib import Path
import re
from typing import Any, Dict, List, Optional, Tuple

import chat_reader
import source_registry as sr

STOPWORDS = {
    "的", "了", "是", "我", "你", "他", "她", "它", "们", "在", "有", "和", "就", "不", "也", "都", "而", "及",
    "与", "着", "或", "一个", "没有", "我们", "你们", "他们", "这个", "那个", "什么", "怎么", "可以", "因为",
    "所以", "但是", "如果", "就是", "还是", "觉得", "知道", "现在", "今天", "明天", "昨天", "时候", "已经",
    "自己", "这样", "那样", "非常", "真的", "然后", "而且", "虽然", "不过", "一下", "一点", "有点", "哈哈",
    "哈哈哈", "好的", "收到", "谢谢", "嗯嗯", "啊啊", "哦哦", "好的吧", "不是", "不会", "不能", "不要",
    "应该", "可能", "还有", "其他", "那个", "这里", "那里", "这边", "那边", "咱们", "大家", "一下下",
    "the", "and", "for", "that", "this", "with", "you", "your", "are", "was", "have", "from", "not", "but",
    "http", "https", "com", "www", "png", "jpg", "gif", "xml", "msg", "appmsg", "type", "title", "url",
    "微信", "图片", "语音", "视频", "表情", "动画表情", "撤回", "了一条消息", "拍了拍", "链接", "文件",
}

CJK_SEQ_RE = re.compile(r"[\u4e00-\u9fff]{2,}")
LATIN_WORD_RE = re.compile(r"[A-Za-z][A-Za-z0-9_'-]{2,}")
URL_RE = re.compile(r"https?://\S+")


def extract_keywords(texts: List[str], top_k: int = 48) -> List[Tuple[str, int]]:
    """Lightweight dependency-free keyword extractor for Chinese + English chat text."""
    counts: Counter = Counter()
    for raw in texts:
        if not raw or raw.startswith("<msg") or raw.startswith("["):
            continue
        cleaned = URL_RE.sub(" ", raw)
        for seq in CJK_SEQ_RE.findall(cleaned):
            if 2 <= len(seq) <= 5:
                if seq not in STOPWORDS:
                    counts[seq] += 1
            else:
                # Extract 2..4-char CJK n-grams for longer Chinese runs so key phrases stay intact.
                limit = min(len(seq), 40)
                for n in (2, 3, 4):
                    for i in range(0, limit - n + 1):
                        tok = seq[i : i + n]
                        if tok not in STOPWORDS:
                            counts[tok] += 1
        for word in LATIN_WORD_RE.findall(cleaned):
            low = word.lower()
            if low not in STOPWORDS and len(low) <= 20:
                counts[low] += 1
    # Prefer longer repeated phrases and suppress shorter fragments fully contained in them.
    items = sorted(
        ((w, c) for w, c in counts.items() if c >= 2),
        key=lambda item: (item[1], len(item[0])),
        reverse=True,
    )[: top_k * 5]
    chosen: List[Tuple[str, int]] = []
    for word, cnt in items:
        if any(word != kept and word in kept and kept_cnt >= cnt * 0.7 for kept, kept_cnt in chosen):
            continue
        chosen.append((word, cnt))
        if len(chosen) >= top_k:
            break
    if not chosen:
        chosen = [(w, c) for w, c in counts.most_common(top_k)]
    return chosen


def period_bounds(scope: str, value: str = "") -> Tuple[Optional[dt.date], Optional[dt.date], str]:
    """Resolve `year` / `quarter` / `multi_year` / `all` into `(since, until, label)`."""
    s = (scope or "year").strip().lower()
    today = dt.datetime.now(chat_reader.TZ).date()
    if s == "all":
        return None, None, "全部时光"
    if s == "year":
        y = int(value) if value.isdigit() else today.year
        return dt.date(y, 1, 1), dt.date(y, 12, 31), f"{y} 年度回顾"
    if s == "quarter":
        m = re.fullmatch(r"(\d{4})-?Q([1-4])", value.strip().upper()) if value else None
        if m:
            y, q = int(m.group(1)), int(m.group(2))
        else:
            y, q = today.year, ((today.month - 1) // 3) + 1
        start_m = (q - 1) * 3 + 1
        end_m = start_m + 2
        if end_m == 12:
            until = dt.date(y, 12, 31)
        else:
            until = dt.date(y, end_m + 1, 1) - dt.timedelta(days=1)
        return dt.date(y, start_m, 1), until, f"{y} 年第 {q} 季度回顾"
    if s == "multi_year":
        m = re.fullmatch(r"(\d{4})\s*[-~:]\s*(\d{4})", value.strip()) if value else None
        if m:
            y1, y2 = int(m.group(1)), int(m.group(2))
            if y1 > y2:
                y1, y2 = y2, y1
            return dt.date(y1, 1, 1), dt.date(y2, 12, 31), f"{y1}–{y2} 多年合集"
        return dt.date(today.year - 2, 1, 1), dt.date(today.year, 12, 31), f"{today.year - 2}–{today.year} 多年合集"
    raise sr.DeskError("INVALID_SCOPE", f"不支持的报告周期: {scope!r}")


def _longest_streak(day_strings: List[str]) -> int:
    if not day_strings:
        return 0
    days = sorted({dt.date.fromisoformat(d) for d in day_strings})
    best = cur = 1
    for i in range(1, len(days)):
        if (days[i] - days[i - 1]).days == 1:
            cur += 1
            best = max(best, cur)
        else:
            cur = 1
    return best


def compute_report_stats(
    rows: List[Dict[str, Any]],
    *,
    title: str,
    owner_label: str = "",
) -> Dict[str, Any]:
    """Compute summary metrics, monthly buckets, 24h distribution, top chats, and word cloud."""
    if not rows:
        raise sr.DeskError("EXPORT_EMPTY", "该时间范围内没有消息，无法生成报告。")

    monthly: Counter = Counter()
    yearly: Counter = Counter()
    hourly = [0] * 24
    by_conv: Counter = Counter()
    by_kind: Counter = Counter()
    days: List[str] = []
    text_pool: List[str] = []
    sent_count = 0

    for r in rows:
        t = r["time"]
        days.append(t[:10])
        monthly[t[:7]] += 1
        yearly[t[:4]] += 1
        try:
            hr = int(t[11:13])
            if 0 <= hr < 24:
                hourly[hr] += 1
        except (ValueError, IndexError):
            pass
        by_conv[r["conversation"]] += 1
        by_kind[r["kind"]] += 1
        if r.get("is_self"):
            sent_count += 1
        if r.get("msg_type") == 1:
            text_pool.append(r.get("text") or "")

    peak_hour = max(range(24), key=lambda h: hourly[h])
    earliest = min(r["time"] for r in rows)
    latest = max(r["time"] for r in rows)
    keywords = extract_keywords(text_pool, top_k=44)
    return {
        "title": title,
        "owner_label": owner_label,
        "total_messages": len(rows),
        "sent_count": sent_count,
        "received_count": len(rows) - sent_count,
        "active_days": len(set(days)),
        "longest_streak": _longest_streak(days),
        "conversation_count": len(by_conv),
        "peak_hour": peak_hour,
        "earliest_time_iso": earliest,
        "latest_time_iso": latest,
        "monthly": sorted(monthly.items()),
        "yearly": sorted(yearly.items()),
        "hourly": hourly,
        "top_conversations": by_conv.most_common(12),
        "message_types": by_kind.most_common(8),
        "keywords": keywords,
    }


def _render_wordcloud_svg(keywords: List[Tuple[str, int]]) -> str:
    if not keywords:
        return '<div class="empty">暂无足够文本生成词云</div>'
    max_c = keywords[0][1]
    min_c = keywords[-1][1]
    equal_freq = max_c == min_c
    span = max(1, max_c - min_c)
    palette = ["#0d9488", "#0f766e", "#2563eb", "#4f46e5", "#0891b2", "#334155", "#059669"]
    cx, cy = 420.0, 175.0
    placed: List[Tuple[float, float, float, float]] = []
    elements: List[str] = []

    for idx, (word, count) in enumerate(keywords):
        ratio = 0.65 if equal_freq else (count - min_c) / span
        size = int(15 + ratio * 38)
        est_w = len(word) * size * (0.98 if any("\u4e00" <= ch <= "\u9fff" for ch in word) else 0.58) + 12
        est_h = size * 1.25
        angle = idx * 0.65
        placed_xy: Optional[Tuple[float, float]] = None
        for step in range(280):
            r = step * 1.9
            theta = angle + step * 0.37
            x = cx + r * math.cos(theta) * 1.55
            y = cy + r * math.sin(theta) * 0.78
            if x - est_w / 2 < 8 or x + est_w / 2 > 832 or y - est_h / 2 < 8 or y + est_h / 2 > 342:
                continue
            box = (x - est_w / 2, y - est_h / 2, x + est_w / 2, y + est_h / 2)
            if any(not (box[2] < b[0] or box[0] > b[2] or box[3] < b[1] or box[1] > b[3]) for b in placed):
                continue
            placed.append(box)
            placed_xy = (x, y)
            break
        if placed_xy is None:
            continue
        color = palette[idx % len(palette)]
        opacity = f"{0.68 + ratio * 0.32:.2f}"
        elements.append(
            f'<text x="{placed_xy[0]:.1f}" y="{placed_xy[1]:.1f}" text-anchor="middle" '
            f'dominant-baseline="middle" font-size="{size}" font-weight="{600 if ratio > 0.4 else 500}" '
            f'fill="{color}" opacity="{opacity}"><title>{html.escape(word)} · {count} 次</title>{html.escape(word)}</text>'
        )
    return f'<svg viewBox="0 0 840 350" class="wordcloud" role="img" aria-label="词云">{"".join(elements)}</svg>'


def _render_bars(items: List[Tuple[str, int]], max_items: int = 24) -> str:
    subset = items[-max_items:] if len(items) > max_items else items
    if not subset:
        return ""
    peak = max(v for _, v in subset) or 1
    bars = []
    for label, value in subset:
        pct = max(4.0, value / peak * 100.0)
        bars.append(
            f'<div class="bar-col" title="{html.escape(label)} · {value:,} 条">'
            f'<div class="bar" style="height:{pct:.1f}%"></div>'
            f'<span>{html.escape(label[-5:] if len(label) > 5 else label)}</span></div>'
        )
    return f'<div class="bars">{"".join(bars)}</div>'


def render_report_html(stats: Dict[str, Any]) -> str:
    title = html.escape(stats["title"])
    owner = html.escape(stats.get("owner_label") or "我的微信")
    top_conv_html = "".join(
        f'<li><span class="rank">{i}</span><span class="name">{html.escape(name)}</span>'
        f'<span class="count">{cnt:,}</span></li>'
        for i, (name, cnt) in enumerate(stats["top_conversations"], 1)
    )
    hourly_pairs = [(f"{h:02d}", v) for h, v in enumerate(stats["hourly"])]
    word_svg = _render_wordcloud_svg(stats["keywords"])
    month_bars = _render_bars(stats["monthly"], max_items=24)
    hour_bars = _render_bars(hourly_pairs, max_items=24)
    fav_word = html.escape(stats["keywords"][0][0]) if stats["keywords"] else "—"
    top_friend = html.escape(stats["top_conversations"][0][0]) if stats["top_conversations"] else "—"
    span = f"{stats['earliest_time_iso'][:10]} — {stats['latest_time_iso'][:10]}"

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title} · {owner}</title>
<style>
  :root {{
    --bg: radial-gradient(1200px 600px at 10% -10%, #ccfbf1 0%, transparent 60%),
          radial-gradient(900px 500px at 95% 5%, #e0e7ff 0%, transparent 55%),
          #f4f7f9;
    --glass: rgba(255,255,255,.68);
    --line: rgba(255,255,255,.85);
    --ink: #102029;
    --muted: #5a6d78;
    --accent: #0d9488;
  }}
  * {{ box-sizing: border-box; }}
  body {{ margin:0; padding:36px 20px 64px; background:var(--bg); color:var(--ink);
          font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","PingFang SC",sans-serif; }}
  .wrap {{ max-width:940px; margin:0 auto; display:grid; gap:20px; }}
  .card {{ background:var(--glass); backdrop-filter:blur(28px) saturate(140%);
           -webkit-backdrop-filter:blur(28px) saturate(140%);
           border:1px solid var(--line); border-radius:24px; padding:26px 28px;
           box-shadow:0 18px 48px rgba(15,35,45,.07), inset 0 1px 0 rgba(255,255,255,.9); }}
  .hero {{ padding:40px 36px; }}
  .hero .eyebrow {{ color:var(--accent); font-weight:600; font-size:13px; letter-spacing:.08em; }}
  .hero h1 {{ margin:10px 0 8px; font-size:44px; letter-spacing:-.03em; }}
  .hero p {{ margin:0; color:var(--muted); font-size:15px; }}
  .grid4 {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(175px,1fr)); gap:16px; }}
  .metric b {{ display:block; font-size:34px; letter-spacing:-.03em; margin-bottom:4px; }}
  .metric span {{ color:var(--muted); font-size:13px; }}
  h2 {{ margin:0 0 14px; font-size:19px; letter-spacing:-.01em; }}
  .wordcloud {{ width:100%; height:auto; display:block; }}
  .bars {{ display:flex; align-items:flex-end; gap:6px; height:170px; padding-top:10px; }}
  .bar-col {{ flex:1; height:100%; display:flex; flex-direction:column; justify-content:flex-end; align-items:center; gap:6px; }}
  .bar {{ width:100%; border-radius:8px 8px 4px 4px; background:linear-gradient(180deg,#14b8a6,#0f766e); opacity:.86; transition:.2s; }}
  .bar-col:hover .bar {{ opacity:1; transform:scaleY(1.03); }}
  .bar-col span {{ font-size:10px; color:var(--muted); white-space:nowrap; }}
  .two {{ display:grid; grid-template-columns:1.2fr 1fr; gap:20px; }}
  @media (max-width:740px) {{ .two {{ grid-template-columns:1fr; }} .hero h1 {{ font-size:34px; }} }}
  ol.ranks {{ list-style:none; padding:0; margin:0; display:grid; gap:9px; }}
  ol.ranks li {{ display:flex; align-items:center; gap:12px; padding:10px 14px; border-radius:14px; background:rgba(255,255,255,.55); }}
  ol.ranks .rank {{ width:24px; height:24px; display:grid; place-items:center; border-radius:50%; background:rgba(13,148,136,.12); color:var(--accent); font-weight:700; font-size:12px; }}
  ol.ranks .name {{ flex:1; font-weight:600; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }}
  ol.ranks .count {{ font-variant-numeric:tabular-nums; color:var(--muted); font-size:13px; }}
  .highlights {{ display:grid; gap:12px; }}
  .pill {{ padding:14px 16px; border-radius:16px; background:rgba(255,255,255,.58); }}
  .pill small {{ display:block; color:var(--muted); font-size:12px; }}
  .pill strong {{ display:block; font-size:20px; margin-top:4px; }}
  footer {{ text-align:center; color:var(--muted); font-size:12px; padding-top:8px; }}
</style>
</head>
<body>
<div class="wrap">
  <section class="card hero">
    <div class="eyebrow">WECHAT DESK · {owner}</div>
    <h1>{title}</h1>
    <p>{html.escape(span)} · 本地离线生成，所有数据从未离开你的设备。</p>
  </section>

  <section class="grid4">
    <div class="card metric"><b>{stats['total_messages']:,}</b><span>总消息数</span></div>
    <div class="card metric"><b>{stats['active_days']:,}</b><span>活跃天数</span></div>
    <div class="card metric"><b>{stats['longest_streak']:,}</b><span>最长连续天数</span></div>
    <div class="card metric"><b>{stats['conversation_count']:,}</b><span>对话人数 / 群聊</span></div>
  </section>

  <section class="card">
    <h2>高频词云</h2>
    {word_svg}
  </section>

  <section class="card">
    <h2>时间走势</h2>
    {month_bars}
  </section>

  <section class="two">
    <div class="card">
      <h2>聊得最多</h2>
      <ol class="ranks">{top_conv_html}</ol>
    </div>
    <div class="card">
      <h2>专属印记</h2>
      <div class="highlights">
        <div class="pill"><small>最常联系</small><strong>{top_friend}</strong></div>
        <div class="pill"><small>年度热词</small><strong>{fav_word}</strong></div>
        <div class="pill"><small>最活跃时段</small><strong>{stats['peak_hour']:02d}:00 — {(stats['peak_hour']+1)%24:02d}:00</strong></div>
        <div class="pill"><small>我发出 / 收到</small><strong>{stats['sent_count']:,} / {stats['received_count']:,}</strong></div>
      </div>
    </div>
  </section>

  <section class="card">
    <h2>24 小时作息</h2>
    {hour_bars}
  </section>

  <footer>Generated locally by WeChat Desk</footer>
</div>
</body>
</html>
"""


def generate_report(
    cache_dir: Path,
    output_html: Path,
    *,
    scope: str = "year",
    value: str = "",
    owner_label: str = "",
    source_id: str = "",
    bundle_id: str = "",
    account_id: str = "",
) -> Dict[str, Any]:
    since, until, title = period_bounds(scope, value)
    rows, _shards, _dups = chat_reader.read_messages(
        cache_dir,
        source_id=source_id,
        bundle_id=bundle_id,
        account_id=account_id,
        since=since,
        until=until,
        newest_first=False,
    )
    stats = compute_report_stats(rows, title=title, owner_label=owner_label or account_id)
    doc = render_report_html(stats)
    output_html.parent.mkdir(parents=True, exist_ok=True)
    output_html.write_text(doc, encoding="utf-8")
    return {
        "output": str(output_html),
        "title": title,
        "scope": scope,
        "since": since.isoformat() if since else None,
        "until": until.isoformat() if until else None,
        "total_messages": stats["total_messages"],
        "active_days": stats["active_days"],
        "longest_streak": stats["longest_streak"],
        "peak_hour": stats["peak_hour"],
        "top_keyword": stats["keywords"][0][0] if stats["keywords"] else None,
    }
