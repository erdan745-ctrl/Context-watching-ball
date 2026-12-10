"""Normalize both local log formats for the desktop orb."""

from dataclasses import dataclass
import json
import os
from pathlib import Path
import sys

from codex_logs import CodexLogs

REPO_ROOT = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parents[1]))
METER = REPO_ROOT / "context-meter"
if not getattr(sys, "frozen", False):
    sys.path.insert(0, str(METER / "bin"))
import context_meter_mcp as antigravity

SOURCES = {"codex": "Codex", "antigravity": "Gemini"}
DEFAULT_CODEX_BUDGET = 160_000


def default_folder(source):
    if source == "codex":
        return Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser()
    return antigravity.BRAIN_DIR.expanduser()


@dataclass(frozen=True)
class Reading:
    thread_id: str
    title: str
    model: str = ""
    used: int | None = None
    window: int | None = None
    budget: int = 160_000
    cache: float | None = None
    cumulative: int | None = None
    series: tuple[int, ...] = ()
    compaction: str = ""
    side_question: bool = False
    updated_at: float = 0
    compaction_count: int = 0


@dataclass(frozen=True)
class Snapshot:
    sessions: tuple[Reading, ...] = ()
    active: Reading | None = None
    status: str = ""
    thresholds: dict | None = None


def waterline(reading, budget, thresholds):
    if not reading or reading.used is None:
        return "idle"
    if reading.compaction == "estimated":
        return "peak"
    budget_ratio = reading.used / budget
    window_ratio = reading.used / reading.window if reading.window else 0
    for level in ("reset", "compact", "warm"):
        if (budget_ratio >= thresholds[f"{level}_budget_ratio"]
                or window_ratio >= thresholds[f"{level}_window_ratio"]):
            return level
    return "peak"


class Telemetry:
    def __init__(self):
        self.codex = CodexLogs()

    def read(self, source, folder, locked_id):
        log_dir = folder / "sessions" if source == "codex" else folder
        try:
            if not log_dir.is_dir():
                return Snapshot(status="找不到日志目录，请在设置中检查路径。")
            if source == "codex":
                readings = self.read_codex(folder, locked_id)
                thresholds = antigravity.DEFAULT_SETTINGS["thresholds"]
            else:
                readings, thresholds = self.read_antigravity(folder, locked_id)
        except (OSError, ValueError, TypeError, KeyError) as error:
            return Snapshot(status=f"暂时无法读取日志或设置（{type(error).__name__}）。")

        if locked_id:
            active = next((reading for reading in readings if reading.thread_id == locked_id), None)
        else:
            active = next((reading for reading in readings if reading.used is not None),
                          readings[0] if readings else None)
        status = ""
        if not readings:
            status = "等待会话写入日志。请在应用中发送一条消息。"
        elif locked_id and not active:
            status = "锁定的会话已不在日志中，可切换回自动跟随。"
        elif active and active.used is None:
            status = "等待这条会话写入首个 Token 样本。"
        return Snapshot(tuple(readings), active, status, thresholds)

    def read_codex(self, folder, locked_id):
        readings = []
        recent = self.codex.recent(folder, locked_id=locked_id)
        titles = self.codex.titles(folder)
        for updated_at, session in recent:
            usage = session.usage
            cache = None
            if usage and usage.input and usage.cached is not None:
                cache = min(100.0, usage.cached / usage.input * 100)
            readings.append(Reading(
                thread_id=session.thread_id,
                title=titles.get(session.thread_id) or session.title or f"会话 {session.thread_id[:8]}",
                model=session.model,
                used=usage.used if usage else None,
                window=session.window,
                budget=DEFAULT_CODEX_BUDGET,
                cache=cache,
                cumulative=usage.total if usage else None,
                series=tuple(session.samples),
                compaction="pending" if session.compact_pending else "",
                updated_at=updated_at / 1_000_000_000,
                compaction_count=session.compaction_count,
            ))
        return readings

    @staticmethod
    def read_antigravity(folder, locked_id):
        installed = Path.home() / ".gemini" / "config" / "plugins" / "context-meter" / "settings.json"
        settings_path = installed if installed.is_file() else METER / "settings.json"
        try:
            settings = json.loads(settings_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            settings = {}
        settings = {**antigravity.DEFAULT_SETTINGS, **settings} if isinstance(settings, dict) else antigravity.DEFAULT_SETTINGS
        thresholds = antigravity.DEFAULT_SETTINGS["thresholds"] | settings["thresholds"]
        settings = {**settings, "thresholds": thresholds}
        logs = []
        for directory in folder.iterdir():
            if not antigravity.UUID_RE.fullmatch(directory.name):
                continue
            path = directory / ".system_generated" / "logs" / "transcript.jsonl"
            try:
                stat = path.stat()
            except OSError:
                continue
            if stat.st_size:
                logs.append((stat.st_mtime_ns, path, stat.st_size, directory.name))
        logs.sort(key=lambda log: log[0], reverse=True)
        chosen = logs[:18]
        if locked_id and not any(conversation_id == locked_id for _, _, _, conversation_id in chosen):
            chosen.extend(log for log in logs[18:] if log[3] == locked_id)

        readings = []
        for mtime, path, size, conversation_id in chosen:
            parsed = antigravity.parse_transcript(conversation_id, path, mtime, size)
            raw = antigravity.enrich_conversation(parsed, settings)
            used = raw["usedTokens"] if raw["level"] != "idle" else None
            estimated = raw.get("isEstimatedPostCompact", False)
            readings.append(Reading(
                thread_id=conversation_id,
                title=raw["title"],
                model=raw["model"] if used is not None else "",
                used=used,
                window=raw["windowTokens"] if used is not None else None,
                budget=raw["peakBudgetTokens"],
                cache=raw.get("cacheHitPct") if used is not None and not estimated else None,
                series=tuple(point["used"] for point in raw["series"]),
                compaction="estimated" if estimated else "",
                side_question=raw["isSideQuestion"],
                updated_at=mtime / 1_000_000_000,
                compaction_count=raw['compactionCount'],
            ))
        return readings, thresholds
