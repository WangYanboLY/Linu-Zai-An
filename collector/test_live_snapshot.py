"""Integration checks using temporary, synthetic stores only."""
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

import collector

NOW = 1_800_000_000_000
DAY = 86_400_000
ID = "00000000-1111-2222-3333-444444444444"


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.state = sqlite3.connect(self.home / "state_5.sqlite")
        self.history = sqlite3.connect(self.home / "thread_history_1.sqlite")
        self.addCleanup(self.state.close)
        self.addCleanup(self.history.close)
        self.state.executescript("""
            CREATE TABLE threads(id TEXT, thread_source TEXT, attached_thread_parent_id TEXT,
                                 archived INTEGER, updated_at INTEGER, updated_at_ms INTEGER);
            CREATE TABLE thread_read_receipts(thread_id TEXT, first_unread_turn TEXT, last_published_turn TEXT);
            CREATE TABLE thread_spawn_edges(child_thread_id TEXT);
        """)
        self.history.executescript("""
            CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,
                   root_turn_id TEXT,status TEXT,started_at INTEGER,completed_at INTEGER,
                   first_user_item_id TEXT,final_agent_item_id TEXT);
            CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,item_type TEXT,
                   created_at_ms INTEGER,started_at_ms INTEGER,completed_at_ms INTEGER);
            INSERT INTO thread_turns VALUES ('parent','origin',1,'origin','completed',1,2,NULL,NULL);
        """)
        self.state.execute("INSERT INTO threads VALUES (?, 'agent_created_thread','parent',0,?,?)",
                           (ID, NOW // 1000, NOW))
        self.state.execute("INSERT INTO thread_read_receipts VALUES (?, 'a', 'a')", (ID,))

    def turn(self, key, seq, start, end=None, personal=True, event=None):
        self.history.execute("INSERT INTO thread_turns VALUES (?,?,?,?,?,?,?,?,?)",
                             (ID, key, seq, key if personal else "origin", "completed" if end else "inProgress",
                              start // 1000 if start else None, end // 1000 if end else None,
                              "u" if personal else None, "f" if end else None))
        for kind, name, when in [("userMessage", "u", start if personal else None),
                                 ("agentMessage", "f", end), ("reasoning", "e", event)]:
            if when:
                self.history.execute("INSERT INTO thread_items VALUES (?,?,?,?,?,NULL,NULL)",
                                     (ID, key, name, kind, when))

    def snapshot(self):
        self.state.commit()
        self.history.commit()
        rows = collector.collect_codex(self.home, NOW)
        self.assertLessEqual(len(rows), 1)
        return rows[0] if rows else {}

    def test_running_clock_uses_turn_start_not_activity(self):
        self.turn("a", 1, NOW - 111000)
        self.assertEqual(self.snapshot()["started_at"], collector.iso_from_ms(NOW - 111000))

    def test_clock_does_not_follow_newer_turn(self):
        self.turn("a", 1, NOW - 50000, NOW - 30000)
        self.assertEqual(self.snapshot()["duration_ms"], 20000)
        self.turn("b", 2, NOW - 10000, NOW - 2000, False)
        self.state.execute("UPDATE thread_read_receipts SET last_published_turn='b'")
        self.assertNotIn("duration_ms", self.snapshot())

    def test_long_turn_activity_is_scoped_and_needs_known_start(self):
        self.turn("a", 1, NOW - DAY * 2, NOW - DAY, False, NOW - 200)
        self.turn("b", 2, NOW - DAY, personal=False)
        self.assertNotIn("lane", self.snapshot())
        self.history.execute("INSERT INTO thread_items VALUES (?, 'b','r','reasoning',NULL,NULL,?)", (ID, NOW - 10))
        self.assertEqual(self.snapshot()["lane"], "running")
        for value in (None, NOW // 1000 + 5):
            self.history.execute("UPDATE thread_turns SET started_at=? WHERE turn_id='b'", (value,))
            self.assertNotIn("lane", self.snapshot())

    def test_personal_then_attached_internal_completion(self):
        self.turn("a", 1, NOW - 50000, NOW - 30000)
        self.turn("b", 2, NOW - 10000, NOW - 2000, False)
        self.state.execute("UPDATE thread_read_receipts SET last_published_turn='b'")
        task = self.snapshot()
        self.assertEqual((task["lane"], task["answer_revision"]), ("answers", "1:1799999970"))
        self.history.execute("DELETE FROM thread_items WHERE item_type='userMessage'")
        self.assertNotIn("lane", self.snapshot())

    def test_unconfirmed_question_pointer_is_not_a_receipt(self):
        self.turn("a", 1, NOW - 50000, NOW - 30000)
        self.history.execute("UPDATE thread_turns SET first_user_item_id='other'")
        self.assertNotIn("lane", self.snapshot())

    def test_personal_then_background_then_direct(self):
        self.turn("a", 1, NOW - DAY, NOW - 50000)
        self.turn("b", 2, NOW - 20000, personal=False)
        row = self.snapshot()
        self.assertEqual(row["lane"], "running")
        self.assertEqual(row["pending_answer"]["revision"], "1:1799999950")
        self.turn("c", 3, NOW - 5000)
        self.assertNotIn("pending_answer", self.snapshot())

    def test_scheduled_conversation_old_direct_receipt_until_read_or_archived(self):
        at = NOW - 72 * DAY
        self.state.execute("UPDATE threads SET updated_at=?, updated_at_ms=?", (at // 1000, at))
        cfg = self.home / "automations" / "synthetic"
        cfg.mkdir(parents=True)
        (cfg / "automation.toml").write_text('target_thread_id = "' + ID + '"\n')
        self.turn("a", 1, at - 50000, at)
        with patch.object(collector, "codex_request", side_effect=AssertionError("unexpected content query")):
            self.assertEqual(self.snapshot()["answer_revision"], "1:" + str(at // 1000))
            self.assertEqual(self.snapshot()["lane"], "answers")
            for change in ("first_unread_turn='lost'", "last_published_turn=NULL", "first_unread_turn=NULL"):
                self.state.execute("UPDATE thread_read_receipts SET first_unread_turn='a', last_published_turn='a'")
                self.state.execute("UPDATE thread_read_receipts SET " + change)
                self.assertNotIn("lane", self.snapshot())
            self.state.execute("UPDATE thread_read_receipts SET first_unread_turn='a'")
            self.state.execute("UPDATE threads SET archived=1")
            self.assertFalse(self.snapshot())


class ProfileTests(unittest.TestCase):
    def test_terminal_completion_has_revision_but_no_inbox_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "sessions").mkdir()
            (root / "sessions" / "shell.json").write_text(json.dumps(dict(
                pid=os.getpid(), sessionId=ID, entrypoint="cli", status="busy", statusUpdatedAt=NOW - 60000)))
            folder = root / "projects" / "synthetic"
            folder.mkdir(parents=True)
            (folder / (ID + ".jsonl")).write_text(json.dumps(dict(
                timestamp=collector.iso_from_ms(NOW - 5000), type="assistant",
                message=dict(role="assistant", stop_reason="end_turn", content=[dict(type="text")]))) + "\n")
            row, = collector.collect_claude(root, root / "desk", NOW)
            self.assertEqual(row["status"], "idle")
            self.assertEqual(row["answer_revision"], "transcript:" + str(NOW - 5000))
            self.assertNotIn("lane", row)

    def test_dual_desktop_metadata_only(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            feed = collector.Collector(home=root / "out", codex_home=root / "codex",
                                       claude_home=root / "cli", desktop_home=root / "one")
            feed.extra_profile = root / "two"
            for index, folder in enumerate([feed.desktop_home, feed.extra_profile / "desktop"]):
                meta = folder / "claude-code-sessions" / "a" / "b"
                meta.mkdir(parents=True)
                data = dict(cliSessionId=ID, sessionId="local_" + str(index) + ID[1:], title="same",
                            lastActivityAt=NOW - 10000, lastTurnEdgeAt=NOW - 10000,
                            lastFocusedAt=NOW - 20000, lastAssistantUuid="r" + str(index))
                record = meta / "local_test.json"
                record.write_text(json.dumps(data))
            sessions = feed.extra_profile / "code" / "sessions"
            sessions.mkdir(parents=True)
            (sessions / "s.json").write_text(json.dumps(dict(sessionId=ID, pid=os.getpid(), status="busy",
                statusUpdatedAt=NOW - 500, entrypoint="claude-desktop", hostSessionId=data["sessionId"])))
            with patch.object(collector, "now_ms", return_value=NOW), \
                    patch.object(collector, "claude_terminal_answer", side_effect=AssertionError("history")), \
                    patch.object(feed, "write_work") as work, patch.object(feed.topic_labels, "attach") as label:
                frame = feed.snapshot()["tasks"]
                self.assertEqual(frame, feed.snapshot()["tasks"])
                self.assertEqual(len(frame), 2)
                b, a = frame
                self.assertEqual(b["pending_answer"]["revision"], "r1:")
                self.assertNotIn("url", b)
                self.assertNotEqual(a["id"], b["id"])
                self.assertEqual(a["answer_revision"], "r0:")
                self.assertEqual(work.call_args.args[1], [a])
                self.assertEqual(label.call_args.args[0], [a])
                record.write_text(json.dumps(dict(data, lastFocusedAt=NOW)))
                os.utime(record, ns=(4, 4))
                updated = feed.snapshot()["tasks"]
                self.assertEqual(updated[1], a)
                self.assertNotIn("pending_answer", updated[0])
                self.assertEqual(updated[0]["lane"], "running")
