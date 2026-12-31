#!/usr/bin/env python3
"""Read local agent activity and serve a small loopback feed for browser tabs.

Apart from short inputs for the local topic labels, it reads metadata and the
question a finished Codex answer ends on. A completed assistant turn is reported
as idle; it is not treated as completion of the user's whole task. Each task that
is running or needs the user carries a lane, and triage.py gives the reason.
"""

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

import live_evidence
import triage
from topic_context import topic_contexts
from topic_labels import TopicLabels
from work_items import WorkItems

if os.name == "nt":
    import windows


PORT = 56987
POLL_SECONDS = 3
LIBRARY_POLLS = 10
WEB_LIVE_SECONDS = 35
WEB_DROP_SECONDS = 180
CODEX_RECENT_SECONDS = 24 * 60 * 60
STATUSES = {"working", "waiting", "done", "failed", "idle", "unknown"}
WEB_HOSTS = {"chatgpt.com": "ChatGPT", "chat.openai.com": "ChatGPT", "claude.ai": "Claude"}
TASK_PROGRESS_CACHE = {}
CLAUDE_TERMINAL_CACHE = {}
TRANSCRIPT_TITLES = {}
DESKTOP_SESSIONS = {}
CODEX_REQUESTS = {}
CODEX_STATUSES = {
    "inProgress": ("working", "正在执行这一轮"),
    "completed": ("idle", "这一轮已结束"),
    "failed": ("failed", "这一轮失败"),
    "interrupted": ("idle", "这一轮已中断"),
}
CLAUDE_TERMINAL_SETTLE_MS = 1500


def now_ms():
    return int(time.time() * 1000)


def iso_from_ms(value):
    return dt.datetime.fromtimestamp(value / 1000, dt.timezone.utc).isoformat().replace("+00:00", "Z")


def safe_json(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError, UnicodeError):
        return None


def pid_alive(pid):
    try:
        pid = int(pid)
        if pid <= 1:
            return False
        if os.name == "nt":
            return windows.pid_alive(pid)
        os.kill(pid, 0)
        return True
    except (OSError, TypeError, ValueError, OverflowError):
        return False


def project_family(cwd, fallback):
    if isinstance(cwd, str) and cwd.strip():
        path = os.path.abspath(os.path.expanduser(cwd))
        name = os.path.basename(path.rstrip(os.sep)) or path
        return "project:" + path, name
    return "source:" + fallback.lower().replace(" ", "-"), fallback


def is_scratch(cwd):
    """Claude gives chats started without a folder a throwaway directory."""
    return isinstance(cwd, str) and "scratch-workspaces" in Path(cwd).parts


def clean_title(value, fallback):
    if not isinstance(value, str):
        return fallback
    title = " ".join(value.split()).strip()
    return title[:160] or fallback


def read_sqlite(path, query, params=()):
    if not path.is_file():
        return []
    uri = path.absolute().as_uri() + "?mode=ro"
    connection = None
    try:
        connection = sqlite3.connect(uri, uri=True, timeout=1)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA query_only=ON")
        return [dict(row) for row in connection.execute(query, params)]
    except sqlite3.Error:
        return []
    finally:
        if connection:
            connection.close()


def read_columns(path, table, columns, rest="", params=()):
    """Select the columns this version of the app has; the others come back as None."""
    known = {row["name"] for row in read_sqlite(path, "PRAGMA table_info({})".format(table))}
    if not known:
        return []
    fields = ", ".join(name if name in known else "NULL AS " + name for name in columns)
    return read_sqlite(path, "SELECT {} FROM {} {}".format(fields, table, rest), params)


def place(task, judged, answered_at=None, signals=None):
    """Put a task in one of the pet's lanes, with the reason and the time it earned it."""
    if judged:
        task["lane"], task["reason"] = judged
        if judged[0] == "attention" and triage.certain(signals or {}):
            task["needs_you"] = True
        if answered_at:
            task["updated_at"] = iso_from_ms(answered_at)


def scheduled_codex_task_ids(codex_home):
    """Return local automation targets without guessing from conversation titles."""
    result = set()
    for path in (codex_home / "automations").glob("*/automation.toml"):
        try:
            if path.stat().st_size > 128 * 1024:
                continue
            content = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        match = re.search(r'^[ \t]*target_thread_id[ \t]*=[ \t]*"([^"]+)"[ \t]*(?:#.*)?$', content, re.MULTILINE)
        if not match:
            continue
        identifier = match.group(1)
        try:
            if str(uuid.UUID(identifier)) == identifier.lower():
                result.add("codex:" + identifier)
        except ValueError:
            continue
    return result


def codex_threads(codex_home, since=0, *, include_unread=False):
    """Unarchived threads that no other agent runs, most recently touched first."""
    state = codex_home / "state_5.sqlite"
    children = {edge["child_thread_id"]
                for edge in read_sqlite(state, "SELECT child_thread_id FROM thread_spawn_edges")}
    extra = ""
    if include_unread:
        fields = {c["name"] for c in read_sqlite(state, "PRAGMA table_info(thread_read_receipts)")}
        if {"thread_id", "first_unread_turn", "last_published_turn"} <= fields:
            extra = """ OR id IN (SELECT thread_id FROM thread_read_receipts
                        WHERE first_unread_turn IS NOT NULL AND last_published_turn IS NOT NULL)"""
    rows = read_columns(
        state, "threads",
        ("id", "cwd", "title", "name", "agent_path", "source", "thread_source", "updated_at", "updated_at_ms",
         "attached_thread_parent_id",
         "rollout_path"),
        """WHERE archived = 0 AND (COALESCE(updated_at_ms, updated_at * 1000) >= ? {})
           ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC""".format(extra),
        (since,),
    )
    # Automatic reviews are subagents without a recorded parent.
    return [{**row, "updated_ms": int(row["updated_at_ms"] or (row["updated_at"] or 0) * 1000)}
            for row in rows
            if not row["agent_path"] and row["id"] not in children
            and not (row["source"] or "").startswith('{"subagent"')]


def codex_request(history, turn):
    """What the turn's last answer asks the user; nothing else of the answer is kept."""
    key = (turn["thread_id"], turn["turn_id"], turn["final_agent_item_id"])
    if key not in CODEX_REQUESTS:
        rows = read_columns(history, "thread_items", ("item_json",),
                            "WHERE thread_id = ? AND turn_id = ? AND item_id = ?", key)
        if not rows:
            return {}
        CODEX_REQUESTS[key] = triage.codex_request(rows[0]["item_json"])
    return CODEX_REQUESTS[key]




def drop_subagent_reply_lane(history, thread, turn, task):
    """Keep a proven subagent reply out of recent answers.

    Being attached to a parent proves nothing. The turn's root must exist in the
    declared parent thread, and the user must not have typed in this turn.
    Anything unproven leaves the task untouched; only lane and reason ever go.
    """
    if turn.get("status") != "completed":
        return
    if task.get("lane") not in ("answers", "attention"):
        return
    if task.get("needs_you") or task.get("status") in ("waiting", "failed", "working"):
        return
    child = thread.get("id")
    parent = thread.get("attached_thread_parent_id")
    turn_id = turn.get("turn_id")
    root = turn.get("root_turn_id")
    if not all((child, parent, turn_id, root)):
        return
    if parent == child or root == turn_id or turn.get("thread_id") != child:
        return
    # Keep the columns qualified: a bare name missing from thread_items would
    # resolve to thread_turns instead of raising.
    proof = read_sqlite(
        history,
        "SELECT 1 AS confirmed FROM thread_turns AS origin"
        " WHERE origin.thread_id = ? AND origin.turn_id = ?"
        " AND NOT EXISTS (SELECT 1 FROM thread_items AS item"
        " WHERE item.thread_id = ? AND item.turn_id = ?"
        " AND item.item_type = 'userMessage')"
        " LIMIT 1",
        (parent, root, child, turn_id),
    )
    if proof:
        task.pop("lane", None)
        task.pop("reason", None)


def current_activity(history, turn, now):
    """Only this turn's item timestamps count. Do not read the item payload."""
    rows = read_sqlite(history, """
        SELECT max(CASE WHEN created_at_ms <= ? THEN created_at_ms END) AS created,
               max(CASE WHEN started_at_ms <= ? THEN started_at_ms END) AS started,
               max(CASE WHEN completed_at_ms <= ? THEN completed_at_ms END) AS ended
          FROM thread_items WHERE thread_id = ? AND turn_id = ?""",
        (now, now, now, turn["thread_id"], turn["turn_id"]))
    return max((v for row in rows for v in row.values() if type(v) is int), default=None)


def unread_turn(history, thread, receipt, now):
    """Resolve both native bounds in this conversation, including unpublished follow-ups."""
    first, last = receipt.get("first_unread_turn"), receipt.get("last_published_turn")
    if not first or not last:
        return None
    # Look up the two item pointers within the same turn. A missing pointer or
    # item is not a confirmed answer, but a newer question still supersedes it.
    rows = read_sqlite(history, """
        SELECT t.turn_id, t.rollout_ordinal, t.status, t.completed_at, t.root_turn_id,
               EXISTS (SELECT 1 FROM thread_items i WHERE i.thread_id=t.thread_id
                       AND i.turn_id=t.turn_id AND i.item_type='userMessage') AS personal,
               EXISTS (SELECT 1 FROM thread_items i WHERE i.thread_id=t.thread_id
                       AND i.turn_id=t.turn_id AND i.item_id=t.first_user_item_id
                       AND i.item_type='userMessage') AS owner,
               EXISTS (SELECT 1 FROM thread_items i WHERE i.thread_id=t.thread_id
                       AND i.turn_id=t.turn_id AND i.item_id=t.final_agent_item_id
                       AND i.item_type='agentMessage') AS final
        FROM thread_turns t WHERE t.thread_id=? AND t.rollout_ordinal >=
          (SELECT min(rollout_ordinal) FROM thread_turns WHERE thread_id=? AND turn_id=?)""",
        (thread["id"], thread["id"], first))
    turns = [dict(key=r["turn_id"], seq=r["rollout_ordinal"],
                  done=1000 * r["completed_at"] if r["status"] == "completed"
                  and type(r["completed_at"]) is int else None,
                  final=bool(r["final"] and r["owner"]), user=bool(r["personal"]),
                  root=bool(r["turn_id"] and r["turn_id"] == r["root_turn_id"])) for r in rows]
    return live_evidence.codex_unread(now, thread.get("thread_source") or "user", turns, first, last,
                                     confirmed=True)


def attach_answer(task, revision, at, evidence, reason):
    """Keep one observation per conversation. A simultaneous answer is an inbox projection."""
    if task.get("lane") == "running" or task.get("needs_you"):
        task["pending_answer"] = {"revision": revision, "at": iso_from_ms(at), "evidence": evidence}
    else:
        task.update(lane="answers", reason=reason, answer_revision=revision,
                    updated_at=iso_from_ms(at), answer_evidence=evidence)


def frame_start(frame, thread_id, now):
    row = getattr(frame, "readings", {}).get(thread_id)
    at = getattr(row[1], "started_ms", None) if row else None
    return iso_from_ms(at) if type(at) is int and 0 < at <= now else None


def frame_task(thread, at, effect, reply, started=None):
    if effect in ("ended", "paused") and not reply:
        return None
    family_id, family = project_family(thread["cwd"], "Codex")
    task = dict(id="codex:" + thread["id"], source="Codex", family_id=family_id, family=family,
                title=clean_title(thread["name"] or thread["title"], "Codex 任务"),
                updated_at=iso_from_ms(at), status="idle", detail=None)
    if effect == "running":
        task.update(status="working", lane="running")
        if started:
            task["started_at"] = started
    elif effect == "waiting":
        task.update(status="waiting", lane="attention", needs_you=True, reason="正在等待处理")
    if reply:
        revision = "{}:{}".format(reply["seq"], reply["done"] // 1000)
        attach_answer(task, revision, reply["done"], "unread", "未读回答")
    return task


def collect_codex(codex_home, timestamp, *, frame=None, separate=None):
    """Threads that are running or need the user, then a few recent others."""
    threads = codex_threads(codex_home, timestamp - triage.REQUEST_LIFETIME, include_unread=True)
    if not threads:
        if frame is not None:
            frame.read((), {}, timestamp)
        return []
    history = codex_home / "thread_history_1.sqlite"
    identifiers = tuple(thread["id"] for thread in threads)
    chosen = "WHERE thread_id IN ({})".format(",".join("?" * len(identifiers)))
    # Later turns replace earlier ones.
    latest_turn = {turn["thread_id"]: turn for turn in read_columns(
        history, "thread_turns",
        ("thread_id", "turn_id", "status", "started_at", "completed_at", "duration_ms", "error_json",
         "root_turn_id",
         "final_agent_item_id", "rollout_ordinal"),
        chosen + " ORDER BY rollout_ordinal", identifiers)}
    receipts = {receipt["thread_id"]: receipt for receipt in read_columns(
        codex_home / "state_5.sqlite", "thread_read_receipts",
        ("thread_id", "first_unread_turn", "last_published_turn"), chosen, identifiers)}
    scheduled = scheduled_codex_task_ids(codex_home)
    # Only the legacy schema predating turn lineage gets the legacy heuristic.
    # An absent receipt in a current database is not a reason to guess.
    columns = {row["name"] for row in read_sqlite(history, "PRAGMA table_info(thread_turns)")}
    modern = "root_turn_id" in columns or not columns
    placed, recent = [], []
    if frame is not None:
        if hasattr(frame, "bind"):
            frame.bind(codex_home / "state_5.sqlite", history, read_sqlite)
        frame.read(threads, latest_turn, timestamp)
    for thread in threads:
        turn = latest_turn.get(thread["id"])
        effect = frame.effect(thread, turn, timestamp, "codex:" + thread["id"] in scheduled) if frame is not None else None
        if (effect == "running" and turn and turn["status"] == "inProgress"
                and turn["turn_id"] == frame.readings[thread["id"]][1].turn_id):
            start_ms = turn["started_at"] * 1000 if type(turn["started_at"]) is int else None
            if (live_evidence.codex_running(timestamp, start_ms, thread["updated_ms"], None)
                    or live_evidence.codex_running(timestamp, start_ms, thread["updated_ms"],
                                                   current_activity(history, turn, timestamp))):
                effect = None  # Preserve the existing, independently visible indexed task.
        # Keep a terminal question on the regular path. Its answer receipt and any
        # real pending request take precedence over replacing it with a running row.
        preserve = (effect in ("running", "waiting") and turn and turn["status"] in ("completed", "failed")
                    and timestamp - thread["updated_ms"] <= triage.REQUEST_LIFETIME)
        if not preserve and effect in ("running", "waiting", "ended", "paused", "internal"):
            if effect == "internal" and (not turn or turn["status"] not in ("failed", "completed")):
                continue
            if effect != "internal" and (effect in ("running","waiting") or (turn and turn["status"]=="inProgress")):
                reply = unread_turn(history, thread, receipts.get(thread["id"], {}), timestamp) if modern else None
                display = frame_task(thread, frame.evidence_time(thread["id"]), effect, reply, frame_start(frame, thread["id"], timestamp))
                if display is not None:
                    if separate is not None:
                        separate.add(id(display))
                    placed.append(display)
                continue
        if not turn:
            continue
        updated_ms = thread["updated_ms"]
        status, detail = CODEX_STATUSES.get(turn["status"], ("unknown", "这一轮状态未识别"))
        automatic = "codex:" + thread["id"] in scheduled
        # Scheduled targets can also receive personal questions. Only an actual
        # user item in a root turn inside a native receipt can qualify here.
        answer = unread_turn(history, thread, receipts.get(thread["id"], {}), timestamp) if modern else None
        if timestamp - updated_ms > triage.REQUEST_LIFETIME and not answer:
            continue
        if status == "working":
            start = turn["started_at"] * 1000 if type(turn["started_at"]) is int else None
            if not live_evidence.codex_running(timestamp, start, updated_ms, None):
                event = current_activity(history, turn, timestamp)
                if not live_evidence.codex_running(timestamp, start, updated_ms, event):
                    if not answer:
                        continue
                    status, detail = "unknown", "本轮活动未确认"
        family_id, family = project_family(thread["cwd"], "Codex")
        task = {
            "id": "codex:" + thread["id"],
            "source": "Codex",
            "family_id": family_id,
            "family": family,
            "title": clean_title(thread["name"] or thread["title"], "Codex 任务"),
            "status": status,
            "updated_at": iso_from_ms(updated_ms),
            "detail": detail,
        }
        # The thread's updated_at can change for metadata edits; only a
        # terminal completed turn is evidence of a new assistant answer.
        if turn["status"] == "completed" and turn["completed_at"] and turn["rollout_ordinal"] is not None:
            task["answer_revision"] = "{}:{}".format(turn["rollout_ordinal"], turn["completed_at"])
        if status == "working":
            task["lane"] = "running"
            if start and 0 < start <= timestamp:
                task["started_at"] = iso_from_ms(start)
        elif turn["status"] in ("completed", "failed"):
            signals = triage.codex_signals(thread, turn, receipts.get(thread["id"]))
            signals["automatic"] |= automatic
            if not signals["automatic"] and timestamp - updated_ms <= triage.REQUEST_LIFETIME:
                signals.update(codex_request(history, turn))
            place(task, triage.judge(signals, timestamp), signals["answered_at"], signals)
        drop_subagent_reply_lane(history, thread, turn, task)
        if modern:
            if task.get("lane") in ("answers", "attention") and not task.get("needs_you"):
                task.pop("lane")
                task.pop("reason", None)
            if answer:
                revision = "{}:{}".format(answer["seq"], answer["done"] // 1000)
                attach_answer(task, revision, answer["done"], "unread", "未读回答")
        if preserve and not task.get("needs_you") and (modern or not task.get("lane")):
            display = frame_task(thread, frame.evidence_time(thread["id"]), effect, answer, frame_start(frame, thread["id"], timestamp))
            if separate is not None:
                separate.add(id(display))
            placed.append(display)
            continue
        # Bind finished time only to the displayed turn. An older unread answer
        # must never inherit the duration of a newer or attached internal turn.
        if (turn["status"] == "completed" and turn["completed_at"]
                and task.get("answer_revision") == "{}:{}".format(turn["rollout_ordinal"], turn["completed_at"])):
            duration = turn["duration_ms"]
            if type(duration) is int and 0 < duration <= timestamp:
                task["duration_ms"] = duration
            elif (type(turn["started_at"]) is int and type(turn["completed_at"]) is int
                  and 0 < turn["started_at"] < turn["completed_at"] <= timestamp // 1000):
                task["duration_ms"] = 1000 * (turn["completed_at"] - turn["started_at"])
        if "lane" in task:
            placed.append(task)
        elif timestamp - updated_ms <= CODEX_RECENT_SECONDS * 1000:
            recent.append(task)
    return placed + recent[:8]


def codex_work_threads(codex_home, timestamp):
    """The threads whose plans, questions and results can belong to a work item."""
    scheduled = scheduled_codex_task_ids(codex_home)
    threads = codex_threads(codex_home, timestamp - triage.REQUEST_LIFETIME)
    if not threads:
        return []
    identifiers = tuple(thread["id"] for thread in threads)
    ended = {turn["thread_id"]: int(turn["completed_at"] or 0) * 1000 for turn in read_columns(
        codex_home / "thread_history_1.sqlite", "thread_turns", ("thread_id", "completed_at", "rollout_ordinal"),
        "WHERE thread_id IN ({}) ORDER BY rollout_ordinal".format(",".join("?" * len(identifiers))), identifiers)}
    return [{
        "id": thread["id"], "cwd": thread["cwd"], "updated_ms": thread["updated_ms"],
        "title": clean_title(thread["name"] or thread["title"], "Codex 任务"),
        "automatic": (thread["thread_source"] or "user") != "user" or "codex:" + thread["id"] in scheduled,
        "rollout_path": thread["rollout_path"], "ended_ms": ended.get(thread["id"], 0),
    } for thread in threads]


def desktop_sessions(desktop_home, *, secondary=False):
    """What the Claude desktop app notes about its Code sessions, by session ID.

    The records are large and mostly idle, so each is read again only after it changes.
    """
    result, current = {}, {}
    cache = DESKTOP_SESSIONS.get((desktop_home, secondary), {})
    root = desktop_home.resolve()
    for path in (desktop_home / "claude-code-sessions").glob("*/*/local_*.json"):
        try:
            if path.is_symlink() or not path.resolve().is_relative_to(root):
                continue
            stamp = path.stat().st_mtime_ns
        except (OSError, RuntimeError):
            continue
        cached = cache.get(path)
        if cached is None or cached[0] != stamp:
            record = safe_json(path)
            cached = (stamp, desktop_session(record, secondary=secondary) if isinstance(record, dict) else None)
        current[path] = cached
        session = cached[1]
        if session and session["updated_ms"] >= result.get(session["id"], session)["updated_ms"]:
            result[session["id"]] = session
    DESKTOP_SESSIONS[desktop_home, secondary] = current
    return result


def desktop_session(record, *, secondary=False):
    session_id, local_id, updated = (record.get(key) for key in ("cliSessionId", "sessionId", "lastActivityAt"))
    if not isinstance(session_id, str) or not session_id:
        return None
    linked = isinstance(local_id, str) and re.fullmatch(
        r"local_[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", local_id)
    # The extra profile supplies metadata only. Never import summaries, history or prompts.
    if secondary:
        record = {k: record[k] for k in (
            "title", "isArchived", "lastTurnEdgeAt", "lastAssistantUuid", "latestUserFrameAt",
            "lastFocusedAt", "remoteControlSpawn", "cronMade", "spawnedFrom", "scheduledTaskId",
            "scheduledRunContinued", "lastTurnCutShort", "errorAt") if k in record}
    record = dict(record)
    for field in ("lastTurnEdgeAt", "latestUserFrameAt", "lastFocusedAt", "lastActivityAt"):
        if type(record.get(field)) is not int:
            record[field] = None
    if not isinstance(record.get("spawnedFrom"), dict):
        record.pop("spawnedFrom", None)
    signals = triage.claude_signals(record)
    final = record.get("lastAssistantUuid")
    evidence = dict(end=record.get("lastTurnEdgeAt"), focused=record.get("lastFocusedAt"),
                    asked=record.get("latestUserFrameAt"), archived=bool(record.get("isArchived")),
                    automatic=signals["automatic"], final=bool(isinstance(final, str) and final.strip()
                    and not record.get("lastTurnCutShort") and not record.get("errorAt") and not signals["failed"]))
    return {
        "id": session_id,
        "local_id": local_id if linked else None,
        "title": clean_title(record.get("title"), ""),
        "cwd": record.get("cwd"),
        "archived": bool(record.get("isArchived")),
        "updated_ms": int(updated) if isinstance(updated, (int, float)) else 0,
        "revision": "{}:{}".format(record.get("lastAssistantUuid") or updated, record.get("errorAt") or ""),
        "signals": signals, "evidence": evidence,
    }


def code_link(local_id):
    return "claude://code/continue?session=" + local_id


def claude_task_progress(transcript, timestamp):
    """Count only explicit Claude TaskCreate/TaskUpdate events in a session.

    Transcript reads are incremental while the collector is running. The count
    is omitted once the last task event is too old to describe current work.
    """
    try:
        size = transcript.stat().st_size
    except OSError:
        return None
    previous = TASK_PROGRESS_CACHE.get(transcript)
    if previous is None or size < previous["offset"]:
        previous = {"offset": 0, "tasks": {}, "pending": {}, "latest_ms": 0}
    if size > previous["offset"]:
        try:
            with transcript.open("r", encoding="utf-8", errors="replace") as handle:
                handle.seek(previous["offset"])
                while True:
                    position = handle.tell()
                    line = handle.readline()
                    if not line:
                        break
                    if not line.endswith("\n"):
                        handle.seek(position)
                        break
                    try:
                        event = json.loads(line)
                    except ValueError:
                        continue
                    contents = (event.get("message") or {}).get("content") or []
                    if not isinstance(contents, list):
                        continue
                    for block in contents:
                        if not isinstance(block, dict):
                            continue
                        name = block.get("name")
                        if name == "TaskCreate" and block.get("id"):
                            previous["pending"][block["id"]] = True
                        elif name == "TaskUpdate":
                            inputs = block.get("input") or {}
                            task_id = str(inputs.get("taskId") or "")
                            if task_id in previous["tasks"]:
                                state = inputs.get("status")
                                if state == "deleted":
                                    del previous["tasks"][task_id]
                                elif isinstance(state, str):
                                    previous["tasks"][task_id] = state
                                previous["latest_ms"] = max(previous["latest_ms"], event_timestamp_ms(event))
                        elif block.get("type") == "tool_result":
                            call_id = block.get("tool_use_id")
                            if call_id in previous["pending"]:
                                previous["pending"].pop(call_id, None)
                                if block.get("is_error"):
                                    continue
                                content = block.get("content")
                                if not isinstance(content, str):
                                    continue
                                match = re.search(r"(?i)\btask\s*(?:id|#)?\s*[:#]?\s*(\d+)\b", content)
                                if match:
                                    previous["tasks"][match.group(1)] = "pending"
                                    previous["latest_ms"] = max(previous["latest_ms"], event_timestamp_ms(event))
                previous["offset"] = handle.tell()
        except OSError:
            return None
        TASK_PROGRESS_CACHE[transcript] = previous
    if not previous["tasks"] or timestamp - previous["latest_ms"] > 48 * 60 * 60 * 1000:
        return None
    completed = sum(state == "completed" for state in previous["tasks"].values())
    return completed, len(previous["tasks"])


def event_timestamp_ms(event):
    value = event.get("timestamp")
    if not isinstance(value, str):
        return 0
    try:
        return int(dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp() * 1000)
    except ValueError:
        return 0


def claude_terminal_answer(transcript, timestamp):
    """Return a settled top-level text end_turn after all later turn activity.

    Only event structure and timestamps are inspected. Message text and tool
    payloads are never read into the resulting state.
    """
    try:
        metadata = transcript.stat()
    except OSError:
        return None
    previous = CLAUDE_TERMINAL_CACHE.get(transcript)
    identity = (metadata.st_dev, metadata.st_ino)
    if (previous is None or previous["identity"] != identity or
            metadata.st_size < previous["offset"] or
            (metadata.st_size == previous["offset"] and
             metadata.st_mtime_ns != previous["mtime_ns"])):
        previous = {"identity": identity, "mtime_ns": metadata.st_mtime_ns,
                    "offset": 0, "terminal_ms": 0, "activity_ms": 0}
    if metadata.st_size > previous["offset"]:
        try:
            with transcript.open("r", encoding="utf-8", errors="replace") as handle:
                handle.seek(previous["offset"])
                while True:
                    position = handle.tell()
                    line = handle.readline()
                    if not line:
                        break
                    if not line.endswith("\n"):
                        handle.seek(position)
                        break
                    try:
                        event = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(event, dict):
                        continue
                    event_ms = event_timestamp_ms(event)
                    if not event_ms:
                        continue
                    event_type = event.get("type")
                    if event_type in ("user", "queue-operation"):
                        previous["activity_ms"] = max(previous["activity_ms"], event_ms)
                    elif event_type == "assistant":
                        message = event.get("message") or {}
                        if not isinstance(message, dict):
                            continue
                        blocks = message.get("content") or []
                        is_final_text = (message.get("stop_reason") == "end_turn" and
                                         isinstance(blocks, list) and
                                         any(isinstance(block, dict) and block.get("type") == "text"
                                             for block in blocks))
                        if is_final_text:
                            previous["terminal_ms"] = max(previous["terminal_ms"], event_ms)
                        else:
                            previous["activity_ms"] = max(previous["activity_ms"], event_ms)
                previous["offset"] = handle.tell()
                previous["mtime_ns"] = metadata.st_mtime_ns
        except OSError:
            return None
        CLAUDE_TERMINAL_CACHE[transcript] = previous
    terminal_ms = previous["terminal_ms"]
    if (terminal_ms > previous["activity_ms"] and
            timestamp - terminal_ms >= CLAUDE_TERMINAL_SETTLE_MS):
        return terminal_ms
    return None


def collect_claude(claude_home, desktop_home, timestamp, prior_revisions=None, *, secondary=False):
    records = desktop_sessions(desktop_home, secondary=secondary)
    desktop = {key: session for key, session in records.items() if not session["archived"]}
    tasks = live_claude_sessions(claude_home, desktop, timestamp, prior_revisions or {}, secondary=secondary)
    for session_id, session in desktop.items():
        task = tasks.get("claude-code:" + session_id)
        signals = session["signals"]
        _, evidence = live_evidence.claude_evidence(timestamp, session["evidence"])
        judged = triage.judge(signals, timestamp)
        actionable = judged and (triage.certain(signals) or signals["unfinished"])
        if task and task.get("_mismatch"):
            continue
        # Desktop may explicitly request a decision on a session opened
        # from the CLI. Only that request survives, not an inferred receipt.
        if task and task["source"] == "Claude Code" and not actionable:
            continue
        if not actionable and evidence not in ("unread", "unfocused"):
            continue
        if task and task["status"] in ("working", "waiting"):
            if evidence in ("unread", "unfocused") and not actionable:
                attach_answer(task, session["revision"], session["evidence"]["end"], evidence, None)
            continue
        if not task:
            task = claude_task(session_id, "Claude", session["cwd"], session["title"])
            task.update(status="idle", detail="这一轮已结束 · Claude 桌面 Code")
            if session["local_id"] and not secondary:
                task["url"] = code_link(session["local_id"])
            tasks[task["id"]] = task
        if signals["failed"]:
            task["status"] = "failed"
        task["answer_revision"] = session["revision"]
        if actionable:
            place(task, judged, signals["answered_at"], signals)
            if signals["unfinished"] and not triage.certain(signals):
                task["interrupted"] = True
        else:
            attach_answer(task, session["revision"], session["evidence"]["end"], evidence,
                          judged[1] if judged else "未读回答")
    for task in tasks.values():
        task.pop("_mismatch", None)
        if secondary:
            task["id"] = task["id"].replace("claude-code:", "claude-code-2:", 1)
            task.update(family_id=task["id"], family="Claude Code Ⅱ")
            task.pop("url", None)
    return list(tasks.values())


def claude_task(session_id, source, cwd, title):
    task_id = "claude-code:" + session_id
    title = clean_title(title, "{} · {}".format(source, session_id[:8]))
    family_id, family = (task_id, title) if is_scratch(cwd) else project_family(cwd, source)
    return {"id": task_id, "source": source, "family_id": family_id, "family": family, "title": title}


def live_claude_sessions(claude_home, desktop, timestamp, prior_revisions, *, secondary=False):
    """Sessions whose process is still open, by task ID."""
    tasks = {}
    root = claude_home.resolve()
    for path in (claude_home / "sessions").glob("*.json"):
        try:
            if path.is_symlink() or not path.resolve().is_relative_to(root):
                continue
        except (OSError, RuntimeError):
            continue
        data = safe_json(path)
        if not isinstance(data, dict) or not pid_alive(data.get("pid")):
            continue
        session_id = data.get("sessionId")
        if not isinstance(session_id, str) or not session_id:
            continue
        try:
            status_updated_ms = int(data.get("statusUpdatedAt") or 0)
            updated_ms = int(data.get("statusUpdatedAt") or data.get("updatedAt") or 0)
        except (TypeError, ValueError):
            continue
        if updated_ms <= 0 or updated_ms > timestamp:
            continue
        age = timestamp - updated_ms
        raw_status = data.get("status")
        # A session that asked for something stays blocked until it gets an answer.
        if age > (triage.REQUEST_LIFETIME if raw_status == "waiting" else 24 * 60 * 60 * 1000):
            continue
        entrypoint = data.get("entrypoint")
        source, place_name = (("Claude", "Claude 桌面 Code") if entrypoint == "claude-desktop"
                              else ("Claude Code", "CLI"))
        session = desktop.get(session_id) or {}
        mismatch = bool(session and entrypoint == "claude-desktop" and data.get("hostSessionId")
                        and session.get("local_id") != data["hostSessionId"])
        if mismatch or entrypoint != "claude-desktop":
            session = {}
        state = dict(session.get("evidence", {}), alive=True, status=raw_status, changed=status_updated_ms)
        status, _ = live_evidence.claude_evidence(timestamp, state)
        detail = {"waiting": "在等你", "working": "正在执行", "idle": "这一轮已结束",
                  "unknown": "会话仍打开，状态未确认"}[status]
        task = claude_task(session_id, source, data.get("cwd"), session.get("title") or data.get("name"))
        if mismatch:
            task["_mismatch"] = True
        task.update(status=status, updated_at=iso_from_ms(updated_ms), detail=detail + " · " + place_name)
        tasks[task["id"]] = task
        if (entrypoint == "claude-desktop" and session.get("local_id") and
                session["local_id"] == data.get("hostSessionId")):
            task["url"] = code_link(session["local_id"])
        transcript = None if secondary else next((claude_home / "projects").glob("*/{}.jsonl".format(session_id)), None)
        terminal_ms = claude_terminal_answer(transcript, timestamp) if transcript else None
        # A desktop Code session can leave its JSON status at busy after its
        # top-level transcript records a finished assistant answer. This
        # terminal event is a second completion signal, never a general file
        # modification time or a subagent's transcript.
        transcript_revision = "transcript:{}".format(terminal_ms) if terminal_ms else None
        if status == "working" and terminal_ms and terminal_ms > status_updated_ms:
            status = "idle"
            task.update(status=status, detail="这一轮已结束 · " + place_name,
                        updated_at=iso_from_ms(terminal_ms), answer_revision=transcript_revision)
        # Preserve the transcript revision when the session JSON eventually
        # catches up; switching to statusUpdatedAt would alert a second time.
        elif status == "idle" and transcript_revision and transcript_revision == prior_revisions.get(task["id"]):
            task["answer_revision"] = transcript_revision
        # updatedAt is not a completion signal. A fresh explicit idle status
        # otherwise keeps the existing stable revision behavior.
        if status == "idle" and status_updated_ms > 0:
            task.setdefault("answer_revision", str(status_updated_ms))
        progress = claude_task_progress(transcript, timestamp) if transcript else None
        if progress:
            task["completed"], task["total"] = progress
            task["detail"] += " · Task 清单进度"
        if status == "working":
            task["lane"] = "running"
            if raw_status == "busy" and 0 < status_updated_ms <= timestamp:
                task["started_at"] = iso_from_ms(status_updated_ms)
        elif status == "waiting":
            signals = {"waiting": triage.waiting(data.get("waitingFor"))}
            place(task, triage.judge(signals, timestamp), signals=signals)
        # CLI completion identifies a revision but is not a read receipt.
    return tasks


def conversation_index(codex_home, threads, names):
    """Index role and participation using only metadata, never the actual message."""
    history = codex_home / "thread_history_1.sqlite"
    people = names if isinstance(names, dict) else {}
    relays = people.get("relay_threads", [])
    if not isinstance(relays, list):
        relays = []
    index = {}
    for thread in threads:
        tid = thread["id"]
        name = people.get(tid)
        if not isinstance(name, str) or not re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_· -]{2,24}", name):
            name = None
        kind = thread.get("thread_source")
        audience = "direct"
        if kind in {"guardian_review", "subagent", "agent_created_thread", "automation"}:
            audience = "internal"
        if tid in relays:
            audience = "relay"
        index["codex:" + tid] = dict(audience=audience, seat=name)
    ids = [t["id"] for t in threads]
    # Stop at three personal turns. Background handoffs do not count as exchanges.
    for i in range(0, len(ids), 300):
        chunk = ids[i:i+300]
        rows = read_sqlite(history, """
            WITH selected(id) AS (VALUES """ + ",".join("(?)" for _ in chunk) + """)
            SELECT id, (SELECT count(*) FROM (
                SELECT 1 FROM thread_turns t WHERE t.thread_id=selected.id
                AND t.root_turn_id=t.turn_id AND EXISTS (
                    SELECT 1 FROM thread_items i WHERE i.thread_id=t.thread_id AND
                    i.turn_id=t.turn_id AND i.item_id=t.first_user_item_id AND i.item_type='userMessage')
                LIMIT 3
            )) AS n FROM selected""", tuple(chunk))
        for row in rows:
            entry = index["codex:" + row["id"]]
            entry["familiar"] = row["n"] >= 3
            if entry["audience"] == "internal" and row["n"] >= 2:
                entry["audience"] = "direct"
    return index


def codex_library(codex_home, index=None, names=None):
    """Every top-level Codex conversation that has not been archived."""
    threads = codex_threads(codex_home)
    if index is not None:
        index.update(conversation_index(codex_home, threads, names))
    return [{
        **(index or {}).get("codex:" + thread["id"], {}),
        "id": "codex:" + thread["id"],
        "source": "Codex",
        "title": clean_title(thread["name"] or thread["title"], "Codex 任务"),
        "project": project_family(thread["cwd"], "")[1] or None,
        "updated_at": iso_from_ms(thread["updated_ms"]),
    } for thread in threads]


def transcript_title(path):
    """The name a session was given; no message text is read."""
    title = None
    try:
        with path.open("r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if '-title"' not in line[:200]:
                    continue
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                title = event.get("customTitle") or event.get("aiTitle") or title
    except OSError:
        return None
    return title


def claude_library(claude_home, desktop_home):
    """Claude Code sessions from the desktop app, then command line ones it does not know."""
    result, known = [], desktop_sessions(desktop_home)
    for session in known.values():
        if session["archived"] or not session["updated_ms"]:
            continue
        cwd = session["cwd"]
        item = {
            "id": "claude-code:" + session["id"],
            "source": "Claude",
            "title": session["title"] or "Claude Code 对话",
            "project": None if is_scratch(cwd) else project_family(cwd, "")[1] or None,
            "updated_at": iso_from_ms(session["updated_ms"]),
        }
        if session["local_id"]:
            item["url"] = code_link(session["local_id"])
        result.append(item)
    for path in (claude_home / "projects").glob("*/*.jsonl"):
        if path.stem in known:
            continue
        try:
            stamp = path.stat().st_mtime_ns
        except OSError:
            continue
        cached = TRANSCRIPT_TITLES.get(path)
        if cached is None or cached[0] != stamp:
            cached = TRANSCRIPT_TITLES[path] = (stamp, transcript_title(path))
        result.append({
            "id": "claude-code:" + path.stem,
            "source": "Claude Code",
            "title": clean_title(cached[1], "Claude Code · " + path.stem[:8]),
            "project": None,
            "updated_at": iso_from_ms(stamp // 1_000_000),
        })
    return result


def validate_web_library(value, timestamp):
    """Titles and links from the sidebar of an open ChatGPT or Claude page."""
    if not isinstance(value, dict) or not isinstance(value.get("items"), list):
        return []
    result = []
    for item in value["items"][:500]:
        event = validate_web_event({**item, "source": value.get("source")}, timestamp) if isinstance(item, dict) else None
        if event:
            result.append({key: event[key] for key in ("id", "source", "title", "url")})
    return result


def validate_web_event(value, timestamp):
    if not isinstance(value, dict):
        return None
    url = value.get("url")
    if not isinstance(url, str) or len(url) > 2048:
        return None
    parsed = urlparse(url)
    source = WEB_HOSTS.get((parsed.hostname or "").lower())
    if parsed.scheme != "https" or source is None or value.get("source") != source:
        return None
    status = value.get("status")
    if status not in STATUSES:
        status = "unknown"
    title = clean_title(value.get("title"), source + " 对话")
    identifier = value.get("id")
    if not isinstance(identifier, str) or not identifier or len(identifier) > 512:
        identifier = parsed.path or "/"
    result = {
        "id": "web:{}:{}".format(source.lower(), identifier),
        "source": source,
        "family_id": "web:" + source.lower(),
        "family": source + " 网页",
        "title": title,
        "status": status,
        "updated_at": iso_from_ms(timestamp),
        "detail": "已打开标签页 · 浏览器观察",
        "url": url,
        "seen_ms": timestamp,
    }
    revision = value.get("answer_revision")
    if revision is not None:
        # A content script sends this only after seeing a response end. It is
        # stable across heartbeats, unlike updated_at and observed_at.
        if (not isinstance(revision, str) or
                not re.fullmatch(r"[1-9][0-9]{0,15}", revision) or
                int(revision) > timestamp):
            return None
        result["answer_revision"] = revision
        result["answer_seen"] = value.get("answer_seen") is True
    return result


def atomic_json(path, value):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".agent-pet-", suffix=".json", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle, ensure_ascii=False, separators=(",", ":"))
            handle.write("\n")
        replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def replace(source, target):
    """Windows refuses while another program, such as a virus scanner, has the target open for a moment."""
    for _ in range(20):
        try:
            return os.replace(source, target)
        except PermissionError:
            time.sleep(0.05)
    os.replace(source, target)


class Collector:
    def __init__(self, home=None, codex_home=None, claude_home=None, desktop_home=None, dispatch_file=None):
        user_home = Path.home()
        dispatch_file = dispatch_file or os.environ.get("AGENT_PET_DISPATCH_FILE")
        if not dispatch_file and not home and not os.environ.get("AGENT_PET_HOME"):
            dispatch_file = user_home / "AISys-Local/调度/数据.js"
        self.home = Path(home or os.environ.get("AGENT_PET_HOME") or user_home / ".agent-pet")
        self.codex_home = Path(codex_home or os.environ.get("AGENT_PET_CODEX_HOME") or user_home / ".codex")
        self.claude_home = Path(claude_home or os.environ.get("AGENT_PET_CLAUDE_HOME") or user_home / ".claude")
        self.chosen_desktop_home = desktop_home or os.environ.get("AGENT_PET_CLAUDE_DESKTOP_HOME")
        self.extra_profile = None
        if (sys.platform == "darwin" and not self.chosen_desktop_home and not home and not codex_home
                and not claude_home and not any(os.environ.get("AGENT_PET_" + k)
                                                for k in ("HOME", "CODEX_HOME", "CLAUDE_HOME"))):
            self.extra_profile = user_home / "Library/Application Support/Claude-Second-Account"
        self.codex_frame = None
        if sys.platform == 'darwin':
            from mac_codex import RunningFrame
            self.codex_frame = RunningFrame(self.codex_home)
        self.topic_labels = TopicLabels(self.home)
        # Only the Mac app has a page for work items so far.
        self.work_items = None if os.name == "nt" else WorkItems(self.home, dispatch_file)
        self.work_error = None
        self.browser = {}
        self.lock = threading.Lock()
        saved = safe_json(self.home / "web-conversations.json")
        self.web_library = saved if isinstance(saved, dict) else {}
        self.library_written = None

    @property
    def desktop_home(self):
        if self.chosen_desktop_home:
            return Path(self.chosen_desktop_home)
        return windows.claude_desktop_home() if os.name == "nt" else Path.home() / "Library/Application Support/Claude"

    def receive(self, value):
        event = validate_web_event(value, now_ms())
        if event is None:
            return False
        with self.lock:
            self.browser[event["id"]] = event
        return True

    def receive_library(self, value):
        items = validate_web_library(value, now_ms())
        if not items:
            return False
        with self.lock:
            before = dict(self.web_library)
            self.web_library.update({item["id"]: item for item in items})
            if self.web_library != before:
                atomic_json(self.home / "web-conversations.json", self.web_library)
        return True

    def write_library(self):
        """Every conversation this computer knows about, for the panel's search."""
        with self.lock:
            web = list(self.web_library.values())
        self.directory = {}
        conversations = codex_library(self.codex_home, self.directory, safe_json(self.home / "人员映射.json")) + claude_library(self.claude_home, self.desktop_home)
        conversations.sort(key=lambda item: item["updated_at"], reverse=True)
        conversations += web
        if conversations != self.library_written:
            atomic_json(self.home / "conversations.json", {"conversations": conversations})
            self.library_written = conversations
        return conversations

    def snapshot(self):
        timestamp = now_ms()
        separate = set()
        tasks = collect_codex(self.codex_home, timestamp, frame=getattr(self, "codex_frame", None), separate=separate)
        previous = safe_json(self.home / "tasks.json")
        prior_revisions = {}
        if isinstance(previous, dict) and isinstance(previous.get("tasks"), list):
            prior_revisions = {
                task["id"]: task["answer_revision"]
                for task in previous["tasks"]
                if isinstance(task, dict) and
                isinstance(task.get("id"), str) and task["id"].startswith("claude-code:") and
                isinstance(task.get("answer_revision"), str)
            }
        tasks.extend(collect_claude(self.claude_home, self.desktop_home, timestamp, prior_revisions))
        with self.lock:
            for key, event in list(self.browser.items()):
                age = timestamp - event["seen_ms"]
                if age > WEB_DROP_SECONDS * 1000:
                    del self.browser[key]
                    continue
                task = {k: v for k, v in event.items() if k not in ("seen_ms", "answer_seen")}
                if age > WEB_LIVE_SECONDS * 1000:
                    task["status"] = "unknown"
                    task["detail"] = "标签页最近未回报"
                if task["status"] == "working":
                    task["lane"] = "running"
                else:
                    answered_at = int(event.get("answer_revision") or 0)
                    signals = {
                        "waiting": triage.waiting("permission prompt") if task["status"] == "waiting" else None,
                        "answered_at": answered_at,
                        "opened": event.get("answer_seen"),
                    }
                    place(task, triage.judge(signals, timestamp), answered_at, signals)
                tasks.append(task)
        order = {"working": 0, "waiting": 1, "failed": 2, "unknown": 3, "idle": 4, "done": 5}
        # Restored old receipts are inbox-only. Never fetch a prompt, infer work
        # or issue a checkpoint for them.
        cutoff = iso_from_ms(timestamp - triage.RESULT_LIFETIME)
        primary = [t for t in tasks if id(t) not in separate and not (t.get("answer_evidence") == "unread" and t["updated_at"] < cutoff)]
        contexts = topic_contexts(primary, self.codex_home, self.claude_home) if self.topic_labels.available else {}
        self.topic_labels.attach(primary, contexts)
        # Keep the additional account out of the primary profile's transcript,
        # title, search and checkpoint pipelines, even for equal session IDs.
        if self.extra_profile is not None:
            extra = self.extra_profile
            code, desk = extra / "code", extra / "desktop"
            if extra.is_dir() and not any(p.is_symlink() for p in (extra, code, desk)):
                tasks.extend(collect_claude(code, desk, timestamp, secondary=True))
        tasks.sort(key=lambda task: (order.get(task["status"], 6), task["family"], task["title"]))
        if not hasattr(self, "directory"):
            self.directory = conversation_index(self.codex_home, codex_threads(self.codex_home),
                                                safe_json(self.home / "人员映射.json"))
        # Same two desktop profiles as Analytics; no inference from conversation titles.
        local_profiles = (self.extra_profile is not None and self.extra_profile.is_dir()
                          and not self.extra_profile.is_symlink() and (self.home / "人员映射.json").is_file())
        for task in tasks:
            task.update(self.directory.get(task.get("id"), {}))
            if local_profiles and task.get("source") == "Claude" and not task.get("seat"):
                if task["id"].startswith("claude-code-2:"):
                    task["seat"] = "Claude 2"
                elif task["id"].startswith("claude-code:"):
                    task["seat"] = "Claude"
        result = {"generated_at": iso_from_ms(timestamp), "tasks": tasks}
        atomic_json(self.home / "tasks.json", result)
        self.write_work(timestamp, primary)
        return result

    def write_work(self, timestamp, tasks):
        """Trouble with work items must never cost the user the list of conversations."""
        if self.work_items is None:
            return
        try:
            self.work_items.update(timestamp, tasks, codex_work_threads(self.codex_home, timestamp),
                                   self.codex_home / "thread_history_1.sqlite", self.claude_home,
                                   desktop_sessions(self.desktop_home), atomic_json)
            self.work_error = None
        except Exception as error:  # The transcripts belong to other apps and can change shape.
            kind = "{}:{}".format(type(error).__name__, error.__traceback__.tb_lineno)
            if kind != self.work_error:
                print("Linu work items skipped: " + kind, file=sys.stderr)
            self.work_error = kind


def make_handler(collector):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def permitted_origin(self):
            origin = self.headers.get("Origin")
            return origin is None or origin.startswith(("chrome-extension://", "edge-extension://"))

        def send_headers(self, status):
            self.send_response(status)
            origin = self.headers.get("Origin")
            if origin and self.permitted_origin():
                self.send_header("Access-Control-Allow-Origin", origin)
                self.send_header("Vary", "Origin")
                self.send_header("Access-Control-Allow-Methods", "POST, OPTIONS")
                self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.send_header("Content-Type", "application/json")
            self.end_headers()

        def do_OPTIONS(self):
            self.send_headers(204 if self.permitted_origin() else 403)

        def do_POST(self):
            receivers = {"/event": collector.receive, "/library": collector.receive_library}
            if self.path not in receivers or not self.permitted_origin():
                self.send_headers(403)
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= (65536 if self.path == "/event" else 1_000_000):
                    raise ValueError("length")
                payload = json.loads(self.rfile.read(length))
            except (ValueError, UnicodeError):
                self.send_headers(400)
                return
            self.send_headers(204 if receivers[self.path](payload) else 400)

    return Handler


class LoopbackServer(ThreadingHTTPServer):
    daemon_threads = True
    # Windows would let a second collector share the port and take half of the reports.
    allow_reuse_address = os.name != "nt"


def serve(collector):
    """Listen for the browser companion. None while something else has the port."""
    try:
        server = LoopbackServer(("127.0.0.1", PORT), make_handler(collector))
    except OSError:
        return None
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def is_orphan(parent_pid):
    if not parent_pid:
        return False
    # On Windows a process keeps naming its first parent, even after that has ended.
    return not pid_alive(parent_pid) if os.name == "nt" else os.getppid() != parent_pid


def main():
    parser = argparse.ArgumentParser(description="Local task feed for Linu")
    parser.add_argument("--once", action="store_true", help="write one snapshot and exit")
    parser.add_argument("--parent-pid", type=int, help="exit if the owning app exits")
    args = parser.parse_args()
    collector = Collector()
    if args.once:
        collector.snapshot()
        collector.write_library()
        return
    server = None
    polls = 0
    try:
        while not is_orphan(args.parent_pid):
            # This computer's own conversations do not depend on the port, so carry on without it.
            if server is None and polls % LIBRARY_POLLS == 0:
                server = serve(collector)
            collector.snapshot()
            if polls % LIBRARY_POLLS == 0:
                collector.write_library()
            polls += 1
            time.sleep(POLL_SECONDS)
    except KeyboardInterrupt:
        pass
    finally:
        if server:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    main()
