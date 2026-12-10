"""Read local Codex rollouts without connecting to the running app-server."""

from collections import deque
from dataclasses import dataclass, field
from io import BufferedReader
from pathlib import Path
import json
import re

import zstandard

THREAD_ID = re.compile(r"(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|thr_[0-9a-z]+)", re.I)
ROLLOUT_NAME = re.compile(r"rollout-.*-(?P<thread_id>" + THREAD_ID.pattern + r")\.jsonl(?:\.zst)?$", re.I)


def count(value):
    return value if type(value) is int and value >= 0 else None


def text(value):
    return " ".join(value.split())[:120] if isinstance(value, str) else ""


def rows(stream, *, complete_only=False):
    while line := stream.readline():
        if complete_only and not line.endswith(b"\n"):
            stream.seek(-len(line), 1)
            break
        try:
            row = json.loads(line)
        except (ValueError, UnicodeError):
            continue
        if isinstance(row, dict):
            yield row


@dataclass(frozen=True)
class Usage:
    used: int
    input: int | None
    cached: int | None
    total: int | None


@dataclass
class Session:
    thread_id: str
    title: str = ""
    model: str = ""
    window: int | None = None
    subagent: bool = False
    compact_pending: bool = False
    compaction_count: int = 0
    usage: Usage | None = None
    samples: deque[int] = field(default_factory=lambda: deque(maxlen=28))

    def apply(self, row):
        kind = row.get("type")
        payload = row.get("payload")
        if not isinstance(payload, dict):
            return
        event = payload.get("type")
        if kind == "session_meta":
            source = payload.get("source")
            self.subagent = isinstance(source, dict) and "subagent" in source
            self.window = count(payload.get("context_window")) or self.window
        elif kind == "turn_context":
            self.model = text(payload.get("model")) or self.model
        elif kind == "compacted" or (kind == "event_msg" and event == "context_compacted"):
            if not self.compact_pending:
                self.compaction_count += 1
            self.compact_pending = True
        elif kind == "event_msg" and event == "task_started":
            self.window = count(payload.get("model_context_window")) or self.window
        elif kind == "event_msg" and event == "user_message" and not self.title:
            self.title = text(payload.get("message"))
        elif kind == "event_msg" and event == "token_count":
            self.apply_usage(payload.get("info"))

    def apply_usage(self, info):
        if not isinstance(info, dict):
            return
        self.window = count(info.get("model_context_window")) or self.window
        last = info.get("last_token_usage")
        if not isinstance(last, dict):
            return
        used = count(last.get("total_tokens"))
        if used is None:
            return
        total = info.get("total_token_usage")
        usage = Usage(used, count(last.get("input_tokens")), count(last.get("cached_input_tokens")),
                      count(total.get("total_tokens")) if isinstance(total, dict) else None)
        if self.usage != usage:
            self.samples.append(used)
        self.usage = usage
        self.compact_pending = False


@dataclass
class CachedRollout:
    session: Session
    identity: tuple[int, int]
    mtime: int = 0
    size: int = 0
    offset: int = 0


class CodexLogs:
    def __init__(self):
        self.rollouts: dict[Path, CachedRollout] = {}
        self.index_path: Path | None = None
        self.index_stat = None
        self.names: dict[str, str] = {}

    def read_rollout(self, path, thread_id, stat):
        cached = self.rollouts.get(path)
        identity = (stat.st_dev, stat.st_ino)
        size, mtime = stat.st_size, stat.st_mtime_ns
        if cached and (cached.identity, cached.size, cached.mtime) == (identity, size, mtime):
            return cached.session
        compressed = path.suffix == ".zst"
        if not cached or cached.identity != identity or size <= cached.size or compressed:
            cached = CachedRollout(Session(thread_id), identity)
        with path.open("rb") as stream:
            if compressed:
                # The decompression reader supports concatenated frames used by appendable rollouts.
                decoder = zstandard.ZstdDecompressor().stream_reader(stream, read_across_frames=True)
                with BufferedReader(decoder) as decoded:
                    for row in rows(decoded):
                        cached.session.apply(row)
            else:
                stream.seek(cached.offset)
                for row in rows(stream, complete_only=True):
                    cached.session.apply(row)
                cached.offset = stream.tell()
        cached.mtime, cached.size = mtime, size
        self.rollouts[path] = cached
        return cached.session

    def titles(self, home):
        path = home / "session_index.jsonl"
        try:
            stat = path.stat()
            signature = (stat.st_size, stat.st_mtime_ns)
            if path != self.index_path or signature != self.index_stat:
                names = {}
                with path.open("rb") as stream:
                    for row in rows(stream, complete_only=True):
                        key = row.get("id")
                        if isinstance(key, str) and THREAD_ID.fullmatch(key):
                            names[key.lower()] = text(row.get("thread_name"))
                self.index_path, self.index_stat, self.names = path, signature, names
        except OSError:
            return {}
        return self.names

    def recent(self, home: Path, limit=18, locked_id=None):
        candidates = []
        sessions = home / "sessions"
        for path in sessions.rglob("rollout-*.jsonl*"):
            match = ROLLOUT_NAME.fullmatch(path.name)
            if not match:
                continue
            try:
                stat = path.stat()
            except OSError:
                continue
            if stat.st_size:
                candidates.append((stat.st_mtime_ns, path, match["thread_id"].lower(), stat))
        candidates.sort(key=lambda candidate: candidate[0], reverse=True)

        recent, seen, visited = [], set(), set()
        for mtime, path, thread_id, stat in candidates:
            if thread_id in seen or (len(recent) >= limit and thread_id != locked_id):
                continue
            try:
                session = self.read_rollout(path, thread_id, stat)
            except (OSError, zstandard.ZstdError):
                continue
            visited.add(path)
            seen.add(thread_id)
            if not session.subagent:
                recent.append((mtime, session))
            if len(recent) >= limit and (not locked_id or locked_id in seen):
                break
        self.rollouts = {path: self.rollouts[path] for path in visited}
        return recent
