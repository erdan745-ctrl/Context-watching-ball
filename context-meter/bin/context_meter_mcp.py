#!/usr/bin/env python3
"""Antigravity Context Meter — MCP App stdio server (Python 3 stdlib only).

Exposes:
  - Resource `ui://context-meter/app.html` (`text/html;profile=mcp-app`)
  - Tool `open_context_meter` (aux_pane + global entrypoints)
  - Tool `get_context_telemetry` (app-only live polling, hidden from model)
  - Tool `update_peak_budget` (app-only settings tweak, hidden from model)
"""

from __future__ import annotations

import json
import os
import re
import sys
import time
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
PLUGIN_ROOT = Path(os.environ.get("PLUGIN_ROOT", str(SCRIPT_DIR.parent)))
SETTINGS_PATH = PLUGIN_ROOT / "settings.json"
UI_HTML_PATH = Path(os.environ.get("CONTEXT_METER_HTML", str(PLUGIN_ROOT / "ui" / "app.html")))
BRAIN_DIR = Path(os.environ.get("ANTIGRAVITY_BRAIN_DIR", str(Path.home() / ".gemini" / "antigravity" / "brain")))

APP_URI = "ui://context-meter/app.html"
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.IGNORECASE)
USER_REQ_RE = re.compile(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", re.DOTALL)

DEFAULT_SETTINGS: dict[str, Any] = {
    "default_window_tokens": 1_000_000,
    "default_peak_budget_tokens": 200_000,
    "model_profiles": [
        {"match": "gemini", "window_tokens": 1_000_000, "peak_budget_tokens": 200_000},
        {"match": "claude.*1m", "window_tokens": 1_000_000, "peak_budget_tokens": 200_000},
        {"match": "claude", "window_tokens": 200_000, "peak_budget_tokens": 100_000},
        {"match": r"gpt-4\.1", "window_tokens": 1_000_000, "peak_budget_tokens": 200_000},
        {"match": "gpt-5|codex", "window_tokens": 400_000, "peak_budget_tokens": 160_000},
        {"match": "o1|o3|o4", "window_tokens": 200_000, "peak_budget_tokens": 100_000},
        {"match": "gpt-4o", "window_tokens": 128_000, "peak_budget_tokens": 64_000},
    ],
    "thresholds": {
        "warm_budget_ratio": 0.50,
        "compact_budget_ratio": 0.80,
        "reset_budget_ratio": 1.15,
        "warm_window_ratio": 0.25,
        "compact_window_ratio": 0.40,
        "reset_window_ratio": 0.60,
    },
    "bar_width": 10,
}

# In-memory cache keyed by str(transcript_path) -> (mtime_ns, size, parsed_dict)
_TRANSCRIPT_CACHE: dict[str, tuple[int, int, dict[str, Any]]] = {}


def load_settings(path: Path = SETTINGS_PATH) -> dict[str, Any]:
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                merged = dict(DEFAULT_SETTINGS)
                merged.update(data)
                return merged
        except Exception:
            pass
    return dict(DEFAULT_SETTINGS)


def save_settings(settings: dict[str, Any]) -> None:
    tmp = SETTINGS_PATH.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(settings, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(SETTINGS_PATH)


def resolve_model_profile(model_name: str, settings: dict[str, Any]) -> tuple[int, int, str]:
    lowered = (model_name or "").lower()
    for profile in settings.get("model_profiles", []):
        pattern = profile.get("match", "")
        if pattern and re.search(pattern, lowered):
            win = int(profile.get("window_tokens", settings["default_window_tokens"]))
            peak = int(profile.get("peak_budget_tokens", settings["default_peak_budget_tokens"]))
            bucket = "1m" if win >= 900_000 else ("200k" if win >= 180_000 else "other")
            return win, peak, bucket
    win = int(settings.get("default_window_tokens", 1_000_000))
    peak = int(settings.get("default_peak_budget_tokens", 200_000))
    return win, peak, ("1m" if win >= 900_000 else "200k")


def clean_title(raw_content: str) -> str:
    m = USER_REQ_RE.search(raw_content or "")
    text = m.group(1) if m else (raw_content or "")
    # Strip @[...] mention noise for readable short titles
    text = re.sub(r"@\[[^\]]*\]", "", text)
    text = re.sub(r"\s+", " ", text).strip()
    if not text:
        return "(无文本请求)"
    return text[:48] + ("…" if len(text) > 48 else "")


def parse_transcript(conv_id: str, transcript_path: Path, mtime_ns: int, size: int) -> dict[str, Any]:
    cache_key = str(transcript_path)
    cached = _TRANSCRIPT_CACHE.get(cache_key)
    if cached and cached[0] == mtime_ns and cached[1] == size:
        return cached[2]

    title = ""
    last_user_preview = ""
    is_side_question = False
    turns_count = 0
    compaction_count = 0
    last_compacted_step: int | None = None
    series: list[dict[str, Any]] = []
    latest_resp: dict[str, Any] | None = None
    first_step_index: int | None = None
    first_prompt_tokens = 0
    just_compacted = False
    last_model = "unknown"

    try:
        with transcript_path.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except Exception:
                    continue

                if not isinstance(entry, dict):
                    continue
                step_idx = entry.get("step_index")
                if first_step_index is None and isinstance(step_idx, int):
                    first_step_index = step_idx
                    if first_step_index > 2:
                        is_side_question = True

                etype = entry.get("type", "")
                if etype == "USER_INPUT":
                    turns_count += 1
                    c = str(entry.get("content") or "")
                    cleaned = clean_title(c)
                    if not title and cleaned != "(无文本请求)":
                        title = cleaned
                    if cleaned != "(无文本请求)":
                        last_user_preview = cleaned
                elif etype == "CHECKPOINT":
                    compaction_count += 1
                    just_compacted = True
                    if isinstance(step_idx, int):
                        last_compacted_step = step_idx
                    # `/compact` writes a CHECKPOINT step without an immediate PLANNER_RESPONSE.
                    # Drop displayed usage immediately to a calibrated post-compaction estimate
                    # until the next real PLANNER_RESPONSE supplies exact API telemetry.
                    pre_compact_used = latest_resp["usedTokens"] if latest_resp else 0
                    if pre_compact_used == 0:
                        ck_in = int(entry.get("input_tokens") or 0)
                        ck_cache = int(entry.get("cache_read_tokens") or 0)
                        pre_compact_used = ck_in + ck_cache
                    ckpt_chars = len(str(entry.get("content") or ""))
                    baseline_sys = first_prompt_tokens if 10_000 <= first_prompt_tokens <= 28_000 else 18_000
                    est_summary = max(1_200, int(ckpt_chars * 0.65))
                    est_used = baseline_sys + est_summary
                    ckpt_step = int(step_idx) if isinstance(step_idx, int) else len(series)
                    series.append(
                        {
                            "step": ckpt_step,
                            "used": est_used,
                            "input": est_used,
                            "cacheRead": 0,
                            "output": 0,
                            "cachePct": 0.0,
                            "compactedBefore": True,
                            "estimated": True,
                            "createdAt": entry.get("created_at") or "",
                        }
                    )
                    latest_resp = {
                        "step": ckpt_step,
                        "model": last_model,
                        "inputTokens": est_used,
                        "cacheReadTokens": 0,
                        "outputTokens": 0,
                        "promptTokens": est_used,
                        "usedTokens": est_used,
                        "cacheHitPct": 0.0,
                        "createdAt": entry.get("created_at") or "",
                        "isEstimatedPostCompact": True,
                        "preCompactTokens": pre_compact_used,
                    }
                elif etype == "PLANNER_RESPONSE":
                    if "input_tokens" in entry or "cache_read_tokens" in entry:
                        inp = int(entry.get("input_tokens") or 0)
                        cache_read = int(entry.get("cache_read_tokens") or 0)
                        out = int(entry.get("output_tokens") or 0)
                        prompt = inp + cache_read
                        used = prompt + out
                        if first_prompt_tokens == 0 and prompt > 0:
                            first_prompt_tokens = prompt
                        if entry.get("model"):
                            last_model = str(entry.get("model"))
                        cache_pct = round((cache_read / prompt * 100.0), 1) if prompt > 0 else 0.0
                        # Replace placeholder estimated checkpoint point if this is the first real response after it
                        was_compacted = just_compacted
                        if series and series[-1].get("estimated"):
                            series.pop()
                            was_compacted = True
                        point = {
                            "step": int(step_idx) if isinstance(step_idx, int) else len(series),
                            "used": used,
                            "input": inp,
                            "cacheRead": cache_read,
                            "output": out,
                            "cachePct": cache_pct,
                            "compactedBefore": was_compacted,
                            "estimated": False,
                            "createdAt": entry.get("created_at") or "",
                        }
                        series.append(point)
                        just_compacted = False
                        latest_resp = {
                            "step": point["step"],
                            "model": str(entry.get("model") or last_model or "unknown"),
                            "inputTokens": inp,
                            "cacheReadTokens": cache_read,
                            "outputTokens": out,
                            "promptTokens": prompt,
                            "usedTokens": used,
                            "cacheHitPct": cache_pct,
                            "createdAt": point["createdAt"],
                            "isEstimatedPostCompact": False,
                            "preCompactTokens": 0,
                        }
    except Exception as exc:
        sys.stderr.write(f"[context-meter] parse error for {transcript_path}: {exc}\n")

    delta_tokens = 0
    if len(series) >= 2:
        delta_tokens = series[-1]["used"] - series[-2]["used"]

    parsed = {
        "conversationId": conv_id,
        "shortId": conv_id[:8],
        "title": title or last_user_preview or f"Session {conv_id[:8]}",
        "isSideQuestion": is_side_question,
        "updatedAtMs": int(mtime_ns // 1_000_000),
        "turnsCount": turns_count,
        "modelCallsCount": len(series),
        "compactionCount": compaction_count,
        "lastCompactedStep": last_compacted_step,
        "latest": latest_resp,
        "deltaTokens": delta_tokens,
        "series": series[-28:],
    }

    if len(_TRANSCRIPT_CACHE) > 80:
        _TRANSCRIPT_CACHE.clear()
    _TRANSCRIPT_CACHE[cache_key] = (mtime_ns, size, parsed)
    return parsed


def enrich_conversation(parsed: dict[str, Any], settings: dict[str, Any]) -> dict[str, Any]:
    latest = parsed.get("latest")
    th = settings.get("thresholds", DEFAULT_SETTINGS["thresholds"])
    if not latest:
        win = int(settings.get("default_window_tokens", 1_000_000))
        peak = int(settings.get("default_peak_budget_tokens", 200_000))
        return {
            **parsed,
            "model": "待首轮响应",
            "profileBucket": "1m" if win >= 900_000 else "200k",
            "usedTokens": 0,
            "inputTokens": 0,
            "cacheReadTokens": 0,
            "outputTokens": 0,
            "promptTokens": 0,
            "cacheHitPct": 0.0,
            "windowTokens": win,
            "peakBudgetTokens": peak,
            "windowRatio": 0.0,
            "budgetRatio": 0.0,
            "level": "idle",
            "levelLabel": "等待对话数据",
            "recommendation": "当前会话尚无模型响应，发一条消息后自动更新。",
        }

    used = latest["usedTokens"]
    model = latest["model"]
    is_est_compact = bool(latest.get("isEstimatedPostCompact"))
    pre_compact_tokens = int(latest.get("preCompactTokens") or 0)
    win, peak, bucket = resolve_model_profile(model, settings)
    win_ratio = used / win if win > 0 else 0.0
    budget_ratio = used / peak if peak > 0 else 0.0

    if is_est_compact:
        level = "peak"
        level_label = "刚完成压缩"
        if pre_compact_tokens > 0:
            rec = (
                f"已从 {fmt_tokens(pre_compact_tokens)} 压缩至约 {fmt_tokens(used)}（估算值），"
                "下轮发送消息后自动校准为 API 精确 Token。"
            )
        else:
            rec = f"已完成 /compact（当前估算约 {fmt_tokens(used)}），下轮对话后自动校准为精确值。"
    elif budget_ratio >= th["reset_budget_ratio"] or win_ratio >= th["reset_window_ratio"]:
        level = "reset"
        level_label = "高危降智区"
        rec = "推理锐度显著下降，建议立即把结论落盘到文档并新开干净会话。"
    elif budget_ratio >= th["compact_budget_ratio"] or win_ratio >= th["compact_window_ratio"]:
        level = "compact"
        level_label = "最佳压缩点"
        rec = "已达最佳 /compact 水位，建议在底部聊天输入框手动输入 /compact 执行压缩。"
    elif budget_ratio >= th["warm_budget_ratio"] or win_ratio >= th["warm_window_ratio"]:
        level = "warm"
        level_label = "注意区"
        rec = "同一子任务可继续推进；若准备切换新阶段或新模块，建议先落盘换新窗。"
    else:
        level = "peak"
        level_label = "满血区"
        rec = "上下文纯净、信噪比高，可放心推进当前任务。"

    return {
        **parsed,
        "model": model,
        "profileBucket": bucket,
        "usedTokens": used,
        "inputTokens": latest["inputTokens"],
        "cacheReadTokens": latest["cacheReadTokens"],
        "outputTokens": latest["outputTokens"],
        "promptTokens": latest["promptTokens"],
        "cacheHitPct": latest["cacheHitPct"],
        "windowTokens": win,
        "peakBudgetTokens": peak,
        "windowRatio": round(win_ratio, 4),
        "budgetRatio": round(budget_ratio, 4),
        "level": level,
        "levelLabel": level_label,
        "recommendation": rec,
        "isEstimatedPostCompact": is_est_compact,
        "preCompactTokens": pre_compact_tokens,
    }


def collect_telemetry(
    requested_conv_id: str | None = None,
    auto_follow: bool = True,
    *,
    brain_dir: Path = BRAIN_DIR,
    settings_path: Path = SETTINGS_PATH,
) -> dict[str, Any]:
    settings = load_settings(settings_path)
    candidates: list[tuple[int, int, str, Path]] = []

    if brain_dir.is_dir():
        try:
            with os.scandir(brain_dir) as it:
                for entry in it:
                    if not entry.is_dir() or not UUID_RE.match(entry.name):
                        continue
                    tpath = Path(entry.path) / ".system_generated" / "logs" / "transcript.jsonl"
                    try:
                        st = tpath.stat()
                    except OSError:
                        continue
                    if st.st_size > 0:
                        candidates.append((st.st_mtime_ns, st.st_size, entry.name, tpath))
        except OSError as exc:
            sys.stderr.write(f"[context-meter] scan error: {exc}\n")

    candidates.sort(key=lambda x: x[0], reverse=True)
    top_candidates = candidates[:18]

    conversations: list[dict[str, Any]] = []
    by_id: dict[str, dict[str, Any]] = {}
    for mtime_ns, size, cid, tpath in top_candidates:
        parsed = parse_transcript(cid, tpath, mtime_ns, size)
        enriched = enrich_conversation(parsed, settings)
        by_id[cid] = enriched
        conversations.append(
            {
                "conversationId": cid,
                "shortId": enriched["shortId"],
                "title": enriched["title"],
                "isSideQuestion": enriched["isSideQuestion"],
                "usedTokens": enriched["usedTokens"],
                "windowTokens": enriched["windowTokens"],
                "peakBudgetTokens": enriched["peakBudgetTokens"],
                "level": enriched["level"],
                "levelLabel": enriched["levelLabel"],
                "isEstimatedPostCompact": enriched.get("isEstimatedPostCompact", False),
                "updatedAtMs": enriched["updatedAtMs"],
                "model": enriched["model"],
            }
        )

    # Also support explicitly requested ID outside top 18
    if requested_conv_id and requested_conv_id not in by_id and UUID_RE.match(requested_conv_id):
        tpath = brain_dir / requested_conv_id / ".system_generated" / "logs" / "transcript.jsonl"
        try:
            st = tpath.stat()
            parsed = parse_transcript(requested_conv_id, tpath, st.st_mtime_ns, st.st_size)
            by_id[requested_conv_id] = enrich_conversation(parsed, settings)
        except OSError:
            pass

    active: dict[str, Any] | None = None
    if requested_conv_id and not auto_follow and requested_conv_id in by_id:
        active = by_id[requested_conv_id]
    elif requested_conv_id and requested_conv_id in by_id and auto_follow is False:
        active = by_id[requested_conv_id]
    else:
        # Pick latest conversation that actually has model telemetry, falling back to very latest
        for item in conversations:
            if item["usedTokens"] > 0:
                active = by_id[item["conversationId"]]
                break
        if active is None and conversations:
            active = by_id[conversations[0]["conversationId"]]

    return {
        "serverTimeMs": int(time.time() * 1000),
        "autoFollow": auto_follow,
        "active": active,
        "conversations": conversations,
        "thresholds": settings.get("thresholds", DEFAULT_SETTINGS["thresholds"]),
        "settingsPath": str(settings_path),
    }


def fmt_tokens(n: int) -> str:
    if n >= 1_000_000:
        val = n / 1_000_000
        return f"{val:.1f}M" if val < 10 else f"{val:.0f}M"
    if n >= 1_000:
        val = n / 1_000
        return f"{val:.1f}k" if val < 100 else f"{val:.0f}k"
    return str(n)


def format_summary_text(data: dict[str, Any]) -> str:
    active = data.get("active")
    if not active:
        return "Context Meter: 未检测到活跃会话记录。"
    return (
        f"Context Meter ({active['shortId']}): "
        f"{fmt_tokens(active['usedTokens'])} / {fmt_tokens(active['windowTokens'])} "
        f"({active['windowRatio'] * 100:.1f}%) · "
        f"性能水位 {fmt_tokens(active['usedTokens'])}/{fmt_tokens(active['peakBudgetTokens'])} "
        f"({active['levelLabel']}) · KV Cache {active['cacheHitPct']:.0f}%"
    )


def handle_update_peak_budget(args: dict[str, Any]) -> dict[str, Any]:
    profile_bucket = str(args.get("profile", "1m"))
    new_budget = int(args.get("peakBudgetTokens", 200_000))
    new_budget = max(10_000, min(1_000_000, new_budget))
    settings = load_settings()

    if profile_bucket == "1m":
        settings["default_peak_budget_tokens"] = new_budget
        for p in settings.get("model_profiles", []):
            if int(p.get("window_tokens", 0)) >= 900_000:
                p["peak_budget_tokens"] = new_budget
    elif profile_bucket == "200k":
        for p in settings.get("model_profiles", []):
            win = int(p.get("window_tokens", 0))
            if 180_000 <= win < 900_000:
                p["peak_budget_tokens"] = new_budget

    save_settings(settings)
    return collect_telemetry(
        requested_conv_id=args.get("conversationId"),
        auto_follow=bool(args.get("autoFollow", True)),
    )


def read_ui_html() -> str:
    if UI_HTML_PATH.is_file():
        return UI_HTML_PATH.read_text(encoding="utf-8")
    return (
        "<!doctype html><html><body style='font-family:sans-serif;padding:16px'>"
        "<h3>Context Meter UI bundle missing</h3>"
        f"<p>Expected: {UI_HTML_PATH}</p></body></html>"
    )


TOOLS_LIST = [
    {
        "name": "open_context_meter",
        "title": "Context Meter",
        "description": (
            "Open the live Context Meter panel in the right side pane to monitor exact token usage, "
            "peak-performance budget gauge (200k for 1M models / 100k for 200k models), and KV cache hit rate."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "conversationId": {
                    "type": "string",
                    "description": "Optional conversation UUID to focus on. Omit to auto-follow the latest active session.",
                }
            },
        },
        "_meta": {
            "ui": {"resourceUri": APP_URI},
            "com.google.antigravity/ui": {
                "entrypoints": [
                    {"type": "aux_pane", "title": "Context Meter"},
                    {"type": "global", "title": "Context Meter"},
                ]
            },
        },
    },
    {
        "name": "get_context_telemetry",
        "title": "Get Context Telemetry",
        "description": "App-only live polling tool that returns current conversation context telemetry.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "conversationId": {"type": "string"},
                "autoFollow": {"type": "boolean"},
            },
        },
        "_meta": {
            "ui": {"visibility": ["app"]},
        },
    },
    {
        "name": "update_peak_budget",
        "title": "Update Peak Budget",
        "description": "App-only tool to update recommended peak-performance token budget in settings.json.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string", "enum": ["1m", "200k"]},
                "peakBudgetTokens": {"type": "integer", "minimum": 10000, "maximum": 1000000},
                "conversationId": {"type": "string"},
                "autoFollow": {"type": "boolean"},
            },
            "required": ["profile", "peakBudgetTokens"],
        },
        "_meta": {
            "ui": {"visibility": ["app"]},
        },
    },
]

RESOURCES_LIST = [
    {
        "uri": APP_URI,
        "name": "Context Meter",
        "description": "Live Context Window & Performance Budget Dashboard",
        "mimeType": "text/html;profile=mcp-app",
        "_meta": {
            "ui": {"prefersBorder": False},
        },
    }
]


def send_json(obj: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def send_result(req_id: Any, result: dict[str, Any]) -> None:
    send_json({"jsonrpc": "2.0", "id": req_id, "result": result})


def send_error(req_id: Any, code: int, message: str) -> None:
    send_json({"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}})


def handle_request(msg: dict[str, Any]) -> None:
    method = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}

    # Notifications have no id -> no response
    if req_id is None:
        return

    if method == "initialize":
        client_ver = params.get("protocolVersion") or "2025-03-26"
        send_result(
            req_id,
            {
                "protocolVersion": client_ver,
                "capabilities": {
                    "tools": {},
                    "resources": {},
                },
                "serverInfo": {
                    "name": "context-meter",
                    "version": "2.2.0",
                },
            },
        )
        return

    if method == "ping":
        send_result(req_id, {})
        return

    if method == "tools/list":
        send_result(req_id, {"tools": TOOLS_LIST})
        return

    if method == "resources/list":
        send_result(req_id, {"resources": RESOURCES_LIST})
        return

    if method == "resources/templates/list":
        send_result(req_id, {"resourceTemplates": []})
        return

    if method == "resources/read":
        uri = params.get("uri")
        if uri != APP_URI:
            send_error(req_id, -32602, f"Unknown resource URI: {uri}")
            return
        send_result(
            req_id,
            {
                "contents": [
                    {
                        "uri": APP_URI,
                        "mimeType": "text/html;profile=mcp-app",
                        "text": read_ui_html(),
                        "_meta": {"ui": {"prefersBorder": False}},
                    }
                ]
            },
        )
        return

    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        try:
            if name == "open_context_meter":
                conv_id = args.get("conversationId") or None
                auto_follow = conv_id is None
                data = collect_telemetry(requested_conv_id=conv_id, auto_follow=auto_follow)
                send_result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": format_summary_text(data)}],
                        "structuredContent": data,
                    },
                )
                return
            if name == "get_context_telemetry":
                conv_id = args.get("conversationId") or None
                auto_follow = bool(args.get("autoFollow", conv_id is None))
                data = collect_telemetry(requested_conv_id=conv_id, auto_follow=auto_follow)
                send_result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": format_summary_text(data)}],
                        "structuredContent": data,
                    },
                )
                return
            if name == "update_peak_budget":
                data = handle_update_peak_budget(args)
                send_result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": format_summary_text(data)}],
                        "structuredContent": data,
                    },
                )
                return
            send_error(req_id, -32602, f"Unknown tool: {name}")
        except Exception as exc:
            send_result(
                req_id,
                {
                    "content": [{"type": "text", "text": f"Error: {exc}"}],
                    "isError": True,
                },
            )
        return

    send_error(req_id, -32601, f"Method not found: {method}")


def main() -> None:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception as exc:
            sys.stderr.write(f"[context-meter] invalid JSON on stdin: {exc}\n")
            continue
        if isinstance(msg, dict):
            handle_request(msg)


if __name__ == "__main__":
    main()
