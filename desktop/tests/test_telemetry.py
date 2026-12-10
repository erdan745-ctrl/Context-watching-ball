import json
import os
from pathlib import Path
import tempfile
import unittest

import zstandard

from codex_logs import CodexLogs
from telemetry import Telemetry, waterline

FIRST = "11111111-2222-3333-4444-555555555555"
SECOND = "22222222-2222-3333-4444-555555555555"


def line(row):
    return (json.dumps(row, ensure_ascii=False) + "\n").encode("utf-8")


def sample(used, cumulative=900_000, window=200_000, cached=12_000):
    return {
        "type": "event_msg",
        "payload": {
            "type": "token_count",
            "info": {
                "last_token_usage": {
                    "input_tokens": used - 100,
                    "cached_input_tokens": cached,
                    "total_tokens": used,
                },
                "total_token_usage": {"total_tokens": cumulative},
                "model_context_window": window,
            },
        },
    }


class TelemetryTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "测试 logs"
        self.day = self.root / "sessions" / "2026" / "12" / "10"
        self.day.mkdir(parents=True)
        self.reader = Telemetry()

    def rollout(self, thread_id=FIRST, compressed=False):
        suffix = ".jsonl.zst" if compressed else ".jsonl"
        return self.day / f"rollout-2026-12-10T10-00-00-{thread_id}{suffix}"

    def test_codex_context_uses_latest_sample_and_reported_window(self):
        self.rollout().write_bytes(line(sample(40_100)) + line(sample(60_100)))
        (self.root / "session_index.jsonl").write_bytes(line({"id": FIRST, "thread_name": "测试会话"}))
        snapshot = self.reader.read("codex", self.root, None)
        active = snapshot.active
        self.assertEqual((active.title, active.used, active.cumulative), ("测试会话", 60_100, 900_000))
        self.assertEqual(active.window, 200_000)
        self.assertEqual(active.cache, 20)
        self.assertEqual(active.series, (40_100, 60_100))
        self.assertEqual(waterline(active, 160_000, snapshot.thresholds), "warm")

    def test_codex_resumes_partial_writes_and_compaction(self):
        path = self.rollout()
        path.write_bytes(line(sample(150_100)))
        self.assertEqual(self.reader.read("codex", self.root, None).active.used, 150_100)
        new_sample = line(sample(20_100, 920_000))
        with path.open("ab") as stream:
            stream.write(line({"type": "compacted", "payload": {}}))
            stream.write(new_sample[:60])
        pending = self.reader.read("codex", self.root, None).active
        self.assertEqual((pending.used, pending.compaction, pending.compaction_count), (150_100, "pending", 1))
        with path.open("ab") as stream:
            stream.write(new_sample[60:])
        updated = self.reader.read("codex", self.root, None).active
        self.assertEqual((updated.used, updated.series, updated.compaction), (20_100, (150_100, 20_100), ""))
        self.assertEqual(updated.compaction_count, 1)

    def test_codex_reads_multiple_zstd_frames_and_can_lock_older_session(self):
        compressor = zstandard.ZstdCompressor()
        older = self.rollout(compressed=True)
        older.write_bytes(compressor.compress(line(sample(30_100))) + compressor.compress(line(sample(42_000))))
        newer = self.rollout(SECOND)
        newer.write_bytes(line(sample(91_000, window=None)))
        os.utime(older, (1, 1))

        recent = CodexLogs().recent(self.root, limit=1, locked_id=FIRST)
        self.assertEqual([row.thread_id for _, row in recent], [SECOND, FIRST])
        self.assertEqual(self.reader.read("codex", self.root, None).active.thread_id, SECOND)
        self.assertIsNone(self.reader.read("codex", self.root, None).active.window)
        locked = self.reader.read("codex", self.root, FIRST).active
        self.assertEqual((locked.thread_id, locked.used, locked.series), (FIRST, 42_000, (30_100, 42_000)))

    def test_codex_skips_subagents_and_replaced_log_resets_samples(self):
        path = self.rollout()
        path.write_bytes(line(sample(12_100)))
        subagent = self.rollout(SECOND)
        subagent.write_bytes(line({"type": "session_meta", "payload": {"source": {"subagent": {}}}})
                             + line(sample(92_100)))
        snapshot = self.reader.read("codex", self.root, None)
        self.assertEqual([row.thread_id for row in snapshot.sessions], [FIRST])
        replacement = path.with_suffix(".tmp")
        replacement.write_bytes(line(sample(31_100)))
        replacement.replace(path)
        self.assertEqual(self.reader.read("codex", self.root, None).active.series, (31_100,))

    def test_antigravity_preserves_transcript_totals_and_checkpoint_estimate(self):
        brain = self.root / "brain"
        log = brain / FIRST / ".system_generated" / "logs" / "transcript.jsonl"
        log.parent.mkdir(parents=True)
        log.write_bytes(line({"type": "USER_INPUT", "step_index": 1, "content": "测试会话"})
                        + line({"type": "PLANNER_RESPONSE", "step_index": 2, "model": "gemini",
                                "input_tokens": 15_000, "cache_read_tokens": 5_000, "output_tokens": 1_000}))
        active = self.reader.read("antigravity", brain, FIRST).active
        self.assertEqual((active.title, active.used, active.cache), ("测试会话", 21_000, 25.0))
        with log.open("ab") as stream:
            stream.write(line({"type": "CHECKPOINT", "step_index": 3, "content": "压缩摘要"}))
        self.assertEqual(self.reader.read("antigravity", brain, FIRST).active.compaction, "estimated")

    def test_empty_roots_have_actionable_status(self):
        self.assertIn("找不到日志目录", self.reader.read("codex", self.root / "missing", None).status)
        self.assertIn("等待会话", self.reader.read("codex", self.root, None).status)


if __name__ == "__main__":
    unittest.main()
