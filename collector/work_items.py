"""Work items: what is being done, apart from which conversation it is done in.

A conversation can serve several work items and a work item can span several
conversations on either platform. Only explicit evidence joins them: a plan the
agent keeps (Codex update_plan, Claude TodoWrite and TaskCreate/TaskUpdate), the
result a Codex thread reports through update_up_next, a dispatch number the user wrote, a deliverable both sides were told to produce, or
a link recorded with a dispatch. Titles, folders and names never do.

Transcripts are read incrementally and only a few short strings are kept: plan
steps as hashes, the current step, dispatch numbers and one line of a request to
the user. Messages themselves are neither kept nor sent anywhere.
"""

import datetime as dt
import hashlib
import json
import os
import posixpath
from pathlib import Path
import re
import sqlite3
import stat
import unicodedata
from urllib.parse import parse_qs, urlparse

import triage

DAY = 24 * 60 * 60 * 1000
SCAN_WINDOW = 7 * DAY
KEEP_WINDOW = 30 * DAY
# A long transcript is first read from near its end, and never all in one poll.
FIRST_READ = 8 * 1024 * 1024
POLL_BYTES = 12 * 1024 * 1024
LINE_LIMIT = 1024 * 1024
DISPATCH_LIMIT = 4 * 1024 * 1024
MAX_PLANS = 20
MAX_STEPS = 80
MAX_CHECKS = 2000
STATE_VERSION = 1

DISPATCH_PREFIX = re.compile(r"\s*window\.JIAOBAN_DATA\s*=")
UUID = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
_ID = re.compile(r"(?<![A-Za-z0-9_.\-/])[A-Z][A-Za-z0-9]{1,11}(?:-[A-Za-z0-9]{1,12}){1,4}(?![A-Za-z0-9_\-/])")
_ASSIGNED_ID = re.compile(r"(?:交办|任务|工单)\s*[:：#]?\s*([A-Z][A-Za-z0-9]{1,11}(?:-[A-Za-z0-9]{1,12}){1,4})(?![A-Za-z0-9_\-/])")
_LABELLED_ID = re.compile(r"(?:交办|任务|工单)(?:编号|号)\s*[:：#]?\s*([A-Za-z0-9\u4e00-\u9fff][\w\-.]{1,39})")
_DELIVERABLE = re.compile(r"(?m)^[ \t\-*]*(?:交付物|交付文件|共同产物|产物|[Dd]eliverable)[ \t]*[:：][ \t]*[`\"「]?(/[^\n`\"」]{3,300})")
# An agent stops for the user in so many words at the start of a line. A question mark is not enough.
_CHECKPOINT = re.compile(
    r"(?m)^[ \t#>*\-【\[]*("
    r"(?:请|待|等|需|呈)(?:你|您|主上|用户)(?:本人)?(?:来)?(?:作出|做出|进行)?(?:决策|决定|裁决|裁定|定夺|确认|验收|审批|批准|批复|过目|拍板)"
    r"|需要(?:你|您|主上|用户)(?:本人)?(?:来)?(?:作出|做出|进行)?(?:决策|决定|裁决|裁定|定夺|确认|验收|审批|批准|批复|拍板)"
    r"|CHECKPOINT[ \t]*[:：]"
    r")[^\n]{0,160}")
_TO_USER = re.compile(
    r"(?:请|待|等|候|需|需要|呈|报|由)(?:候)?(?:主上|用户)(?:本人)?(?:来)?[^，。；,;\n]{0,6}?"
    r"(?:决策|决定|裁|定夺|确认|验收|审批|批准|批复|过目|拍板|选择|答复|授权)")
_NEGATED = re.compile(r"(?:不必|无需|无须|不用|不需|毋须|已经?|勿)[^，。；,;\n]{0,4}$")
_ACCEPTED = {"已验收", "验收通过", "已完成", "完成", "已结", "已办结", "已结案"}
_STOPPED = {"已停", "停办", "已撤", "撤销", "已取消", "取消", "已并入"}
_USERS = {"主上", "用户"}
# How a request is introduced says nothing about what it asks.
_LEAD = re.compile(r"^(?:[\s#>*\-【\[]|(?:问你|等你|阻点|CHECKPOINT)\s*[:：]|"
                   r"(?:请|待|等|需要|需|呈)(?:你|您|主上|用户)(?:本人)?(?:来)?(?:作出|做出|进行)?)+", re.I)
# Words that announce a request without naming it. Two of these are not the same request.
_UNNAMED = re.compile(r"(?:在等你.*|方案写好了等你确认|(?:决策|决定|裁决|裁定|定夺|确认|验收|审批|批准|批复|过目|拍板)*"
                      r"(?:以下|下面|如下|下列|上述|以上|这个|这些|此|一下|下)*(?:方案|问题|内容|事项|几点|选项|结果|事)*)")
_BLOCKED_ON_ANSWER = triage.waiting("input needed")


def digest(*parts):
    return hashlib.sha256("\x1f".join(str(part) for part in parts).encode("utf-8")).hexdigest()[:20]


def line(value, limit=120):
    return " ".join(value.split())[:limit] if isinstance(value, str) else ""


def check_mark(reason):
    """What a request asks, as a hash: the same words in any form give the same one.

    Only the introduction, spaces and punctuation are ignored. None when it names nothing to compare.
    """
    # Every source cuts a long request a little differently, so only what all of them keep counts.
    text = " ".join(_LEAD.sub("", unicodedata.normalize("NFKC", " ".join(reason.split()))).split())[:140].casefold()
    kept = []
    for index, letter in enumerate(text):
        if letter == "`" or unicodedata.category(letter)[0] in "PZC":
            around = text[index - 1:index] + text[index + 1:index + 2]
            # 1.5 is not 15, and a/b is not ab.
            if not (len(around) == 2 and around.isascii() and
                    (around.isdigit() or (around.isalnum() and letter in "./:-_"))):
                continue
        kept.append(letter)
    text = "".join(kept)
    return None if _UNNAMED.fullmatch(text) else digest("check", text)


def named_numbers(text, known=()):
    """Hashes of the work numbers a request itself mentions."""
    return [digest(ref.split(":", 1)[1]) for ref in explicit_refs(text, known) if not ref.startswith("file:")]


def closing_ms(value):
    """The end of a recorded moment, which may only name a day or a minute."""
    at = when_ms(value)
    if at and isinstance(value, str):
        if ":" not in value:
            return at + DAY - 1
        if re.search(r"[T\s]\d{1,2}:\d{2}$", value.strip()):
            return at + 59_999
    return at


def when_ms(value):
    """A recorded moment. Times without a zone were written on this Mac's clock."""
    if isinstance(value, bool):
        return 0
    if isinstance(value, (int, float)):
        return int(value if value > 10 ** 11 else value * 1000) if value > 0 else 0
    if not isinstance(value, str) or not value.strip():
        return 0
    text = value.strip().replace("Z", "+00:00").replace("/", "-")
    try:
        return int(dt.datetime.fromisoformat(text).timestamp() * 1000)
    except (ValueError, OverflowError, OSError):
        return 0


def iso(value):
    return dt.datetime.fromtimestamp(value / 1000, dt.timezone.utc).isoformat().replace("+00:00", "Z")


# MARK: Dispatch list

def _reject(value):
    raise ValueError("not JSON: " + value)


def parse_dispatch(text, repeated=None):
    """The dispatch rows, or None unless this is real data in strict JSON. Nothing is executed."""
    match = DISPATCH_PREFIX.match(text.lstrip("\ufeff"))
    if not match:
        return None
    body = text.lstrip("\ufeff")[match.end():].strip()
    if body.endswith(";"):
        body = body[:-1]
    try:
        value = json.loads(body, parse_constant=_reject)
    except (ValueError, RecursionError):
        return None
    if not isinstance(value, dict) or value.get("合成数据") is not False or not isinstance(value.get("交办"), list):
        return None
    rows, seen = [], set()
    for row in value["交办"][:2000]:
        number = row.get("编号") if isinstance(row, dict) else None
        number = str(number).strip() if isinstance(number, (str, int)) and not isinstance(number, bool) else ""
        if repeated is not None and number in seen:  # 重号另记，列表仍只留第一条
            repeated.add(number)
        if number and len(number) <= 80 and number not in seen:
            seen.add(number)
            rows.append(row)
    return rows


class Dispatches:
    """Reads the optional list again only when the file changes."""

    def __init__(self, path):
        self.path = Path(path) if path else None
        self.stamp = None
        self.rows = []
        self.repeated = set()

    def read(self):
        if self.path is None:
            return []
        try:
            info = self.path.stat()
        except OSError:
            self.repeated = set()
            self.stamp, self.rows = None, []
            return []
        stamp = (info.st_mtime_ns, info.st_size)
        if stamp != self.stamp:
            self.stamp, self.rows, self.repeated = stamp, [], set()
            if stat.S_ISREG(info.st_mode) and info.st_size <= DISPATCH_LIMIT:
                try:
                    self.rows = parse_dispatch(self.path.read_text(encoding="utf-8"), self.repeated) or []
                except (OSError, UnicodeError):
                    pass
        return self.rows


def linked_conversation(url, desktop=None):
    """The conversation a recorded link opens: (id, source, url), or None.

    A link shows that a conversation belongs to the work, never that it is running.
    """
    if not isinstance(url, str) or len(url) > 2048:
        return None
    url = url.strip()
    match = re.fullmatch(r"codex://threads/(" + UUID + ")", url)
    if match:
        return "codex:" + match.group(1).lower(), "Codex", url
    try:
        parsed = urlparse(url)
        query = parse_qs(parsed.query)
        port = parsed.port
    except ValueError:
        return None
    if parsed.scheme == "claude" and parsed.netloc == "code" and parsed.path == "/continue":
        local = (query.get("session") or [""])[0]
        if not re.fullmatch("local_" + UUID, local):
            return None
        session = next((key for key, value in (desktop or {}).items() if value.get("local_id") == local), None)
        return "claude-code:" + (session or local), "Claude", "claude://code/continue?session=" + local
    if parsed.scheme != "https" or parsed.username or parsed.password or port:
        return None
    path = parsed.path.rstrip("/")
    if parsed.hostname == "claude.ai":
        match = re.fullmatch("/chat/(" + UUID + ")", path)
        if match:
            return "web:claude:" + match.group(1).lower(), "Claude", "https://claude.ai" + path
        match = re.fullmatch(r"/code/(session_[A-Za-z0-9]{6,64})", path)
        if match:
            return "claude-cloud:" + match.group(1), "Claude", "https://claude.ai" + path
        match = re.fullmatch(r"/epitaxy/project/(chan_[A-Za-z0-9]{1,80})", path)
        threads = query.get("thread") or []
        if match and len(threads) == 1 and re.fullmatch(r"cmsg_[A-Za-z0-9]{1,80}", threads[0]):
            return ("claude-project:" + threads[0], "Claude",
                    "https://claude.ai{}?thread={}".format(path, threads[0]))
    if parsed.hostname in ("chatgpt.com", "chat.openai.com"):
        match = re.fullmatch(r"(?:/g/[^/]+)?/c/([A-Za-z0-9\-]{8,80})", path)
        if match:
            return "web:chatgpt:" + match.group(1), "ChatGPT", "https://chatgpt.com" + path
    return None


def asks_user(text):
    """Whether a dispatch note hands the matter to the user, rather than to a colleague."""
    if not isinstance(text, str):
        return False
    return any(not _NEGATED.search(text[:match.start()]) for match in _TO_USER.finditer(text))


def count_of(value):
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def ratio(completed, total):
    completed, total = count_of(completed), count_of(total)
    return (completed, total) if completed is not None and total and completed <= total else (None, None)


def dispatch_work(row, first_seen):
    number = str(row["编号"]).strip()
    identifier = "dispatch:" + number
    status = line(row.get("状态"), 40)
    records = [entry for entry in row.get("记录") or [] if isinstance(entry, dict)] if isinstance(row.get("记录"), list) else []
    submitted, accepted_at = when_ms(row.get("提交时刻")), when_ms(row.get("验收时刻"))
    finished = bool(accepted_at) or status in _ACCEPTED
    stopped = not finished and status in _STOPPED
    moments = [when_ms(entry.get("时刻")) for entry in records] + [submitted, accepted_at]
    completed, total = ratio(row.get("已完成量"), row.get("总量"))
    work = {
        "id": identifier, "number": number, "project": line(row.get("项目"), 80) or "未分项目",
        "title": line(row.get("事项"), 160) or number, "owner": line(row.get("主责"), 40) or None,
        "state": "done" if finished else ("stopped" if stopped else "open"),
        "stage": status or ("已完成" if finished else "已登记"),
        "completed": completed, "total": total, "updated_ms": max(moments) or first_seen,
        "accepted_ms": accepted_at, "links": {}, "for_user": line(row.get("验收"), 40) in _USERS,
    }
    if stopped:
        return work, None
    if finished:
        # Acceptance is what finishes a dispatch; handing it in is still internal.
        return work, {"id": "event:" + digest(identifier, "done", accepted_at or status), "kind": "done",
                      "reason": "已验收，做完了", "at": accepted_at or first_seen,
                      "works": [identifier], "conversation": None}
    last = records[-1] if records else {}
    asked = next((text for text in (row.get("阻点"), last.get("事"), row.get("退补"), status) if asks_user(text)), None)
    if asked is None and submitted and line(row.get("验收"), 40) in _USERS:
        asked = "已交付，等你验收"
    if asked is None:
        return work, None
    reason = line(asked, 160)
    handed_in = asked == "已交付，等你验收"
    at = when_ms(last.get("时刻")) if asked == last.get("事") else (submitted if handed_in else 0)
    return work, {"id": "event:" + digest(identifier, "decision", submitted, reason), "kind": "decision",
                  "reason": reason, "at": at or first_seen, "works": [identifier], "conversation": None,
                  "mark": digest("handed in", submitted) if handed_in else check_mark(reason), "handed_in": handed_in}


# MARK: Transcripts

def explicit_refs(text, known=()):
    """Work the user named in one message. A message listing many is an overview, not an assignment."""
    found = []
    for value in _LABELLED_ID.findall(text):
        found.append("ref:" + value.rstrip(".-_"))
    for value in _ASSIGNED_ID.findall(text):
        if any(letter.isdigit() for letter in value):
            found.append("ref:" + value)
    for value in _ID.findall(text):
        if any(letter.isdigit() for letter in value):
            found.append("id:" + value)
    for value in known:
        if len(value) >= 3 and not value.isdigit() and re.search(
                r"(?<![A-Za-z0-9_\-.]){}(?![A-Za-z0-9_\-])".format(re.escape(value)), text):
            found.append("id:" + value)
    for value in _DELIVERABLE.findall(text):
        path = posixpath.normpath(value.rstrip(" 。，；;,.").rstrip())
        if path.count("/") >= 2 and posixpath.splitext(path)[1]:
            found.append("file:" + path)
    labelled = {value[4:] for value in found if value.startswith("ref:")}
    result = [value for value in dict.fromkeys(found) if not (value.startswith("id:") and value[3:] in labelled)]
    return result if len(result) <= 5 else []


def checkpoint_line(text):
    """The line in which an agent hands something to the user, or None."""
    for match in _CHECKPOINT.finditer(text):
        found = line(match.group(0).lstrip(" \t#>*-【["), 160).rstrip(" *")
        if found and not re.match(r"(?:请|待|等|需|需要|呈)(?:你|您|主上|用户)[^，。；,;：:]{0,12}(?:后|之后)", found):
            return found
    return None


def new_state(path):
    return {"path": str(path), "inode": None, "offset": 0, "cwd": None, "user_ms": 0, "ended_ms": 0, "seen_ms": 0,
            "refs": [], "mentions": {}, "plans": [], "pending": {}, "creates": {}, "marker": None,
            "ready": None, "unit": None, "items": -1, "item_updates": -1, "items_at": 0,
            # Hashes and times only: what was asked here, what the user answered, and the work assigned at each moment.
            "open": {}, "answers": {}, "assigned": []}


def newest(entries, limit):
    """The entries with the latest times."""
    if len(entries) <= limit:
        return entries
    return dict(sorted(entries.items(), key=lambda pair: pair[1]["at"])[-limit:])


def note_ask(state, mark, at, card=False, call=None, named=()):
    """Remember that this conversation asked something. False when the user has already dealt with it."""
    if not mark:
        return at >= state["user_ms"]
    call = digest(call) if call else None
    answered = state["answers"].get(mark)
    if answered and call in answered["calls"]:
        return False  # The same card, read again.
    known = state["open"].get(mark) or {"card": False, "calls": [], "named": []}
    state["open"][mark] = {"at": at, "card": known["card"] or card, "named": list(named) or known["named"],
                           "calls": ([value for value in known["calls"] if value != call] + [call] * bool(call))[-6:]}
    state["open"] = newest(state["open"], 20)
    if at < state["user_ms"]:
        note_answer(state, mark, state["user_ms"])  # Read only after the message that answered it.
        return False
    return True


def note_answer(state, mark, at):
    asked = state["open"].pop(mark, None)
    if not asked:
        return
    before = state["answers"].get(mark) or {"card": False, "calls": [], "at": 0, "asked": 0}
    state["answers"][mark] = {"at": max(at, before["at"]), "asked": max(asked["at"], before["asked"]),
                              "card": asked["card"] or before["card"], "named": asked["named"],
                              "calls": (before["calls"] + asked["calls"])[-6:]}
    state["answers"] = newest(state["answers"], 40)


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(block["text"] for block in content if isinstance(block, dict) and
                         block.get("type") in ("text", "input_text", "output_text") and isinstance(block.get("text"), str))
    return ""


class Transcript:
    """Folds the few relevant events of one conversation into its saved state."""

    CLAUDE_KEYS = (b'"TodoWrite"', b'"TaskCreate"', b'"TaskUpdate"', b'"AskUserQuestion"', b'"ExitPlanMode"',
                   b'"type":"user"', b'"type": "user"', b'"type":"text"', b'"type": "text"', b'"end_turn"')
    CODEX_KEYS = (b'"update_plan"', b'"request_user_input"', b'"user_message"', b'"agent_message"', b'"task_complete"',
                  b'"turn_aborted"', b'"session_meta"')

    def __init__(self, state, kind, known):
        self.state, self.kind, self.known = state, kind, known

    def read(self, path, budget):
        """Read what was added since the last poll. Returns the bytes used."""
        state = self.state
        try:
            info = path.stat()
        except OSError:
            return 0
        if state["inode"] != info.st_ino or info.st_size < state["offset"]:
            # What thread_items already told about a Codex thread does not depend on this file.
            fresh = new_state(path)
            for name in ("path", "offset", "plans", "creates") if self.kind == "codex" else list(fresh):
                state[name] = fresh[name]
            state["inode"] = info.st_ino
            if info.st_size > FIRST_READ:
                state["offset"], state["skip"] = info.st_size - FIRST_READ, True
        if info.st_size == state["offset"] or budget <= 0:
            return 0
        used = 0
        try:
            with path.open("rb") as handle:
                handle.seek(state["offset"])
                while used < budget:
                    raw = handle.readline(LINE_LIMIT)
                    if not raw:
                        break
                    whole = raw.endswith(b"\n")
                    if not whole and len(raw) < LINE_LIMIT:
                        break  # The writer has not finished this line.
                    used += len(raw)
                    state["offset"] = handle.tell()
                    skip = state.pop("skip", False)
                    if not whole:
                        state["skip"] = True  # Too long to be a plan: drop the rest of it as well.
                    elif not skip and self.relevant(raw):
                        try:
                            event = json.loads(raw)
                        except (ValueError, RecursionError):
                            continue
                        if isinstance(event, dict):
                            (self.claude if self.kind == "claude" else self.codex)(event)
        except OSError:
            pass
        return used

    def relevant(self, raw):
        if any(key in raw for key in (self.CLAUDE_KEYS if self.kind == "claude" else self.CODEX_KEYS)):
            return True
        return any(call.encode() in raw for call in self.state["pending"])

    # What both platforms have in common

    def user(self, text, at):
        state = self.state
        # Two sources describe a Codex thread, so an older message can arrive after a newer request.
        state["pending"] = {call: asked for call, asked in state["pending"].items() if asked["at"] > at}
        for name in ("marker", "ready"):
            if state[name] and state[name]["at"] <= at:
                state[name] = None
        refs = explicit_refs(text, self.known)
        # "继续" goes on with the same assignment.
        if at >= state["user_ms"] and (refs or len(text.strip()) > 12):
            state["refs"] = refs
        if refs or len(text.strip()) > 12:
            assigned = [digest(ref) for ref in refs]
            before = [entry for entry in state["assigned"] if entry[0] <= at]
            if not before or before[-1][1] != assigned:
                state["assigned"] = sorted(state["assigned"] + [[at, assigned]], key=lambda entry: entry[0])[-30:]
        if not text.lstrip().startswith("[Request interrupted"):  # Stopping an agent answers nothing.
            for mark in [mark for mark, asked in state["open"].items() if asked["at"] <= at]:
                note_answer(state, mark, at)
        for ref in refs:
            state["mentions"][ref] = max(at, state["mentions"].get(ref, 0))
        while len(state["mentions"]) > 60:
            del state["mentions"][min(state["mentions"], key=state["mentions"].get)]
        if at > state["ended_ms"]:
            state["ended_ms"] = 0
        state["user_ms"] = max(state["user_ms"], at)

    def said(self, text, at):
        found = checkpoint_line(text)
        if not found:
            return
        mark, named = check_mark(found), named_numbers(found, self.known)
        if note_ask(self.state, mark, at, named=named) and at >= self.state["user_ms"]:
            self.state["marker"] = {"key": digest(self.state["user_ms"], found), "reason": found, "at": at,
                                    "mark": mark, "named": named}

    def ended(self, at):
        # A call the agent was blocked on ends with its turn; a question it left behind does not.
        self.state["pending"] = {call: asked for call, asked in self.state["pending"].items()
                                 if asked.get("stays") or asked["at"] > at}
        self.state["ended_ms"] = max(self.state["ended_ms"], at)
        self.settle()

    def settle(self):
        """A plan is done once every step is and the turn that did it has ended."""
        for plan in self.state["plans"]:
            if not plan.get("done_ms") and finished(plan) and self.state["ended_ms"] >= plan["updated"]:
                plan["done_ms"] = self.state["ended_ms"]
                # The user has already been called for this result while it was still running.
                plan["told"] = bool(self.state["ready"])

    def ask(self, call, kind, reason, at, stays=False):
        if not isinstance(call, str) or not call:
            return
        mark, named = check_mark(reason), named_numbers(reason, self.known)
        if note_ask(self.state, mark, at, True, call, named):
            self.state["pending"][call] = {"kind": kind, "reason": line(reason, 160), "at": at, "stays": stays,
                                           "mark": mark, "named": named}

    def returned(self, call, at, answered=True):
        """A call the agent was blocked on came back."""
        asked = self.state["pending"].pop(call, None)
        if asked and answered and asked.get("mark"):
            note_answer(self.state, asked["mark"], max(at, asked["at"]))

    def up_next(self, ready, summary, at):
        """What a Codex thread reports about its own result. Only a hash of the summary is kept."""
        state = self.state
        state["unit"] = {"started": (state["unit"] or {}).get("started") or at, "updated": at}
        if at < state["user_ms"]:
            return
        if ready is True:
            key = digest(state["user_ms"], line(summary, 2000))
            if not state["ready"] or state["ready"]["key"] != key:
                state["ready"] = {"key": key, "at": at}
        elif ready is False:
            state["ready"] = None

    def plan(self, call, steps, title, at):
        """Take a whole plan. steps is [(text, status, active text)]."""
        steps = [(line(text, 200), status, line(active)) for text, status, active in steps
                 if isinstance(text, str) and text.strip()][:MAX_STEPS]
        if not steps:
            return
        hashes = [digest(text) for text, _, _ in steps]
        plans, current = self.state["plans"], None
        if plans and not plans[-1].get("tasks"):
            latest = plans[-1]
            shared = len(set(hashes) & {step[0] for step in latest["steps"]})
            if self.state["user_ms"] > latest["updated"]:
                current = latest if shared * 2 >= len(latest["steps"]) or (shared and not finished(latest)) else None
            else:
                current = latest if shared or not finished(latest) else None
        if current is None:
            current = self.start(call, title or steps[0][0], at)
        current["steps"] = [[key, status] for key, (_, status, _) in zip(hashes, steps)]
        active = next((active or text for text, status, active in steps if status == "in_progress"), None)
        self.touch(current, active, at, "\n".join([title] + [text for text, _, _ in steps]))

    def start(self, call, title, at):
        plan = {"id": "plan:" + digest(call or "{}:{}".format(self.state["path"], at)), "title": line(title), "started": at,
                "updated": at, "steps": [], "stage": None, "refs": list(self.state["refs"]), "done_ms": 0}
        self.state["plans"] = (self.state["plans"] + [plan])[-MAX_PLANS:]
        return plan

    def touch(self, plan, active, at, text=""):
        plan["updated"] = max(plan["updated"], at)
        plan["stage"] = line(active) if active else None
        for ref in explicit_refs(text, self.known):
            if ref not in plan["refs"]:
                plan["refs"].append(ref)
        if not finished(plan):
            plan["done_ms"] = 0

    # Codex thread items

    def items(self, history, thread_id, fallback):
        """Follow a thread's own messages and reports, some of which come before its turn ends."""
        state = self.state
        rows = list(reversed(history.items(thread_id, state["items"], state["item_updates"])))
        for row in rows:
            state["items"] = max(state["items"], row["rollout_ordinal"] or 0)
            state["item_updates"] = max(state["item_updates"], row["updated_at_ordinal"] or 0)
            try:
                item = json.loads(row["item_json"])
            except (TypeError, ValueError, RecursionError):
                continue
            at = int(row["completed_at_ms"] or row["created_at_ms"] or row["started_at_ms"] or 0) or fallback
            if not isinstance(item, dict):
                continue
            state["seen_ms"] = max(state["seen_ms"], at)
            kind = item.get("type") or row["item_type"]
            if kind == "userMessage":
                self.user(text_of(item.get("content")), int(row["created_at_ms"] or 0) or at)
            elif kind == "agentMessage":
                self.said(text_of(item.get("text")), at)
                questions = item.get("questions")
                first = questions[0] if isinstance(questions, list) and questions and isinstance(questions[0], dict) else {}
                asked = triage.request(first.get("title"))
                if asked:
                    self.ask(str(item.get("id") or row["item_id"]), "question", asked, at, stays=True)
            elif kind == "mcpToolCall" and item.get("tool") == "update_up_next" and item.get("status") == "completed":
                inputs = item.get("arguments")
                if isinstance(inputs, str):
                    try:
                        inputs = json.loads(inputs)
                    except ValueError:
                        continue
                if isinstance(inputs, dict):
                    self.up_next(inputs.get("result_ready"), inputs.get("history_summary"), at)

    # Codex rollouts

    def codex(self, event):
        payload, at = event.get("payload"), when_ms(event.get("timestamp"))
        if not isinstance(payload, dict) or not at:
            return
        self.state["seen_ms"] = max(self.state["seen_ms"], at)
        kind, name, call = payload.get("type"), payload.get("name"), payload.get("call_id")
        if event.get("type") == "session_meta":
            self.state["cwd"] = payload.get("cwd") if isinstance(payload.get("cwd"), str) else None
        elif event.get("type") == "event_msg":
            if kind == "user_message":
                self.user(text_of(payload.get("message")), at)
            elif kind == "agent_message":
                self.said(text_of(payload.get("message")), at)
            elif kind in ("task_complete", "turn_aborted"):
                self.ended(at)
        elif event.get("type") == "response_item":
            if kind == "function_call" and name in ("update_plan", "request_user_input"):
                try:
                    inputs = json.loads(payload.get("arguments") or "")
                except (TypeError, ValueError):
                    return
                self.codex_call(name, call, inputs, at)
            elif kind == "custom_tool_call" and isinstance(payload.get("input"), str):
                for inputs in embedded_calls(payload["input"], "update_plan"):
                    self.codex_call("update_plan", call, inputs, at)
            elif kind in ("function_call_output", "custom_tool_call_output"):
                self.returned(call, at)

    def codex_call(self, name, call, inputs, at):
        if not isinstance(inputs, dict):
            return
        if name == "update_plan":
            steps = [step for step in inputs.get("plan") or [] if isinstance(step, dict)] \
                if isinstance(inputs.get("plan"), list) else []
            self.plan(call, [(step.get("step"), step.get("status"), None) for step in steps], "", at)
        else:
            questions = inputs.get("questions")
            first = questions[0] if isinstance(questions, list) and questions and isinstance(questions[0], dict) else {}
            self.ask(call, "question", triage.request(first.get("question") or first.get("header")) or "在等你回答", at)

    # Claude Code transcripts

    def claude(self, event):
        at, message = when_ms(event.get("timestamp")), event.get("message")
        # Subagents write sidechains; what they say or finish is not the user's business.
        if not at or event.get("isSidechain") or not isinstance(message, dict):
            return
        self.state["seen_ms"] = max(self.state["seen_ms"], at)
        if isinstance(event.get("cwd"), str) and not self.state["cwd"]:
            self.state["cwd"] = event["cwd"]
        content = message.get("content")
        blocks = [block for block in content if isinstance(block, dict)] if isinstance(content, list) else []
        if event.get("type") == "user":
            results = [block for block in blocks if block.get("type") == "tool_result"]
            for block in results:
                self.claude_result(block, event, at)
            if not results and not event.get("isMeta") and not event.get("isCompactSummary"):
                text = re.sub(r"(?s)<(system-reminder|local-command-[a-z]+|command-[a-z]+|"
                              r"task-notification|teammate-message)(?:\s[^>]*)?>.*?</\1>", "", text_of(content))
                if text.strip():
                    self.user(text, at)
        elif event.get("type") == "assistant":
            for block in blocks:
                if block.get("type") == "text" and isinstance(block.get("text"), str):
                    self.said(block["text"], at)
                elif block.get("type") == "tool_use" and isinstance(block.get("input"), dict):
                    self.claude_call(block.get("name"), block.get("id"), block["input"], at)
            if message.get("stop_reason") == "end_turn" and any(block.get("type") == "text" for block in blocks):
                self.ended(at)

    def claude_call(self, name, call, inputs, at):
        if name == "TodoWrite" and isinstance(inputs.get("todos"), list):
            self.plan(call, [(todo.get("content"), todo.get("status"), todo.get("activeForm"))
                             for todo in inputs["todos"] if isinstance(todo, dict)], "", at)
        elif name == "TaskCreate" and isinstance(call, str):
            self.state["creates"][call] = [line(inputs.get("subject"), 200), line(inputs.get("activeForm"))]
            while len(self.state["creates"]) > MAX_STEPS:
                self.state["creates"].pop(next(iter(self.state["creates"])))
        elif name == "TaskUpdate":
            self.task_update(str(inputs.get("taskId") or ""), inputs.get("status"), at)
        elif name == "AskUserQuestion":
            questions = inputs.get("questions")
            first = questions[0] if isinstance(questions, list) and questions and isinstance(questions[0], dict) else {}
            self.ask(call, "question", triage.request(first.get("question")) or "在等你回答", at)
        elif name == "ExitPlanMode":
            self.ask(call, "decision", "方案写好了，等你确认", at)

    def claude_result(self, block, event, at):
        call = block.get("tool_use_id")
        self.returned(call, at, not block.get("is_error"))
        created = self.state["creates"].pop(call, None)
        if not created or block.get("is_error"):
            return
        result = event.get("toolUseResult")
        task = result.get("task") if isinstance(result, dict) else None
        number = str(task.get("id") or "") if isinstance(task, dict) else ""
        if not number:
            match = re.search(r"(?i)\btask\s*(?:id|#)?\s*[:#]?\s*(\d+)\b", text_of(block.get("content")))
            number = match.group(1) if match else ""
        if not number:
            return
        subject, active = created
        plans = self.state["plans"]
        plan = plans[-1] if plans and plans[-1].get("tasks") else None
        if plan is None or (finished(plan) and self.state["user_ms"] > plan["updated"]):
            plan = self.start(call, subject, at)
            plan["tasks"] = {}
        if len(plan["steps"]) < MAX_STEPS:
            plan["steps"].append([number, "pending"])
            plan["tasks"][number] = active or subject
            self.touch(plan, plan["stage"], at, subject)

    def task_update(self, number, status, at):
        for plan in reversed(self.state["plans"]):
            step = next((step for step in plan["steps"] if step[0] == number), None) if plan.get("tasks") else None
            if step is None:
                continue
            if status == "deleted":
                plan["steps"].remove(step)
            elif status in ("pending", "in_progress", "completed"):
                step[1] = status
            else:
                return
            active = next((plan["tasks"].get(key) for key, state in plan["steps"] if state == "in_progress"), None)
            self.touch(plan, active, at)
            return


class CodexHistory:
    """Read-only access to thread_items, a bounded number of rows at a time."""

    FIELDS = ("item_id", "item_type", "rollout_ordinal", "updated_at_ordinal", "item_json",
              "created_at_ms", "started_at_ms", "completed_at_ms")
    LIMIT = 300

    def __init__(self, path):
        self.connection, self.fields = None, ""
        if not Path(path).is_file():
            return
        try:
            self.connection = sqlite3.connect(Path(path).absolute().as_uri() + "?mode=ro", uri=True, timeout=1)
            self.connection.row_factory = sqlite3.Row
            self.connection.execute("PRAGMA query_only=ON")
            known = {row["name"] for row in self.connection.execute("PRAGMA table_info(thread_items)")}
        except sqlite3.Error:
            known = set()
        if not {"thread_id", "item_type", "item_json", "rollout_ordinal"} <= known:
            self.close()
            return
        self.fields = ", ".join(name if name in known else "NULL AS " + name for name in self.FIELDS)
        self.newer = "(rollout_ordinal > ? OR updated_at_ordinal > ?)" if "updated_at_ordinal" in known else \
            "(rollout_ordinal > ? OR ? < -1)"

    def items(self, thread_id, after, updated_after):
        """Newest first: what the user wrote, what the agent said, and its result reports."""
        if self.connection is None:
            return []
        try:
            return self.connection.execute(
                "SELECT {} FROM thread_items WHERE thread_id = ? AND {} AND length(item_json) <= {} AND "
                "(item_type IN ('userMessage', 'agentMessage') OR "
                "(item_type = 'mcpToolCall' AND item_json LIKE '%update_up_next%')) "
                "ORDER BY rollout_ordinal DESC LIMIT {}".format(self.fields, self.newer, LINE_LIMIT, self.LIMIT),
                (thread_id, after, updated_after)).fetchall()
        except sqlite3.Error:
            return []

    def close(self):
        if self.connection is not None:
            self.connection.close()
            self.connection = None


def finished(plan):
    return bool(plan["steps"]) and all(status == "completed" for _, status in plan["steps"])


def embedded_calls(source, name):
    """Arguments of a tool called from a script, when they are written as plain JSON or simple object literals."""
    decoder, found = json.JSONDecoder(), []
    for match in re.finditer(re.escape(name) + r"\s*\(\s*(?=\{)", source[:200_000]):
        tail = source[match.end():match.end() + 40_000]
        for text in (tail, re.sub(r'([{,]\s*)([A-Za-z_]\w*)\s*:', r'\1"\2":', tail)):
            try:
                found.append(decoder.raw_decode(text)[0])
                break
            except (ValueError, RecursionError):
                continue
    return found


# MARK: Putting it together

# 通知署名：只认交办里写明的人，或公开人员表能对上的直接对话，证据不足就不署。
_NOTICE_CHECKS = 20  # 每次刷新最多核实几件
_NOTICE_STEPS = 3000  # 每次刷新的查询上限，每步一千条 SQLite 指令
_NOTICE_PAGE_BYTES = 2 * 1024 * 1024
_NOTICE_UUID = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
_NOTICE_LINK = re.compile(r"codex://threads/(" + _NOTICE_UUID + r")")
_NOTICE_TALK = re.compile(r"(?:codex:)?(" + _NOTICE_UUID + r")")
_NOTICE_AREA = re.compile(r'<div class="reps">(.*?)</details>\s*</div>', re.S)
_NOTICE_PERSON = re.compile(
    r'<a\s(?:[^>]*\s)?href="codex://threads/(' + _NOTICE_UUID + r')"[^>]*>([^<]*)</a>'
)
_NOTICE_ORIGINS = {"用户交办对话", "用户直接交办对话", "用户原交办对话", "原交办对话", "原始交办对话"}
_NOTICE_NAME = re.compile(r"[\u4e00-\u9fff]{2,4}")
# 按类别挡掉不是人名的：状态和代词、界面用语和泛称、机构、职务。
_NOTICE_NOT_NAME = re.compile(
    r"^[待未无暂不已需请由另某其本自我你他她它]|[们谁]|分配|指派|认领|安排|确认|处理|完成|进行|取消|离职|休假|值班|尚未|没有|同上|"
    r"对话|会话|项目|任务|工程|计划|方案|系统|平台|软件|程序|返回|查看|打开|用户|客户|大家|全体|全员|全部|[各双多三甲乙]方|"
    r"负责|验收|承办|主办|主责|协调|合并|记录|管理|"
    r"中心|部门|单位|公司|集团|团队|机构|组织|政府|大学|学校|银行|联盟|[党纪]委|委员|[董理监]事|"
    r"主[席任管编]|书记|秘书|顾问|教授|博士|会计|同[学事]|总[裁监编]|[经助协总]理|"
    r"[等会部厂局院署处组队室司社团所阁监寺营台辅督长员师总工人者]$"
)
# 只看事件当时最近的一轮：是转交、后面还有没记时间的轮，或用户发言晚于事件，都不算，也不往前找。
# 发言时间最多比开轮早 5 秒，再早就不可信。
_NOTICE_TURN = """
    SELECT turn.root_turn_id = turn.turn_id AND EXISTS (
        SELECT 1 FROM thread_items AS item
        WHERE item.thread_id = turn.thread_id AND item.turn_id = turn.turn_id
            AND item.item_type = 'userMessage'
            AND item.created_at_ms BETWEEN (turn.started_at - 5) * 1000 AND :at
    ) AND NOT EXISTS (
        SELECT 1 FROM thread_turns AS later
        WHERE later.thread_id = turn.thread_id AND later.started_at IS NULL
            AND (later.rollout_ordinal <= turn.rollout_ordinal) IS NOT 1
    )
    FROM thread_turns AS turn
    WHERE turn.thread_id = :talk AND turn.started_at <= :at / 1000.0
    ORDER BY turn.started_at DESC, turn.rollout_ordinal DESC
    LIMIT 1
"""


def _notice_name(value):
    """单独一个人名才返回；多人、机构、职务和泛称都返回 None。"""
    text = value.strip() if isinstance(value, str) else ""
    return text if _NOTICE_NAME.fullmatch(text) and not _NOTICE_NOT_NAME.search(text) else None


def _notice_talk(value):
    """codex:UUID 或裸 UUID 都取小写 UUID；其他写法和来源返回 None。"""
    match = _NOTICE_TALK.fullmatch(value) if isinstance(value, str) else None
    return match.group(1).lower() if match else None


def _notice_roster(source):
    """公开人员表里的 {对话 id: 姓名}。只读调度目录旁的普通小文件，读不了就当没有。"""
    try:
        if source is None or source.name != "数据.js" or source.parent.name != "调度":
            return {}
        page = source.parent.parent / "案头.html"
        info = page.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size > _NOTICE_PAGE_BYTES:
            return {}
        with page.open("rb") as file:
            text = file.read(_NOTICE_PAGE_BYTES).decode("utf-8")
    except (OSError, ValueError):
        return {}
    text = re.sub(r"(?s)<!--.*?-->|<(script|style)\b.*?</\1>", "", text)
    people = {}
    for area in _NOTICE_AREA.findall(text):
        for talk, label in _NOTICE_PERSON.findall(area):
            name = _notice_name(label)
            if name:
                people.setdefault(talk.lower(), set()).add(name)
    return {talk: names.pop() for talk, names in people.items() if len(names) == 1}


def _notice_origins(entries):
    """原件里写明是用户直接交办的对话 id；其他名称的链接一概不取。"""
    found = set()
    for entry in entries if isinstance(entries, list) else [entries]:
        if isinstance(entry, dict):  # 只认同一项里成对的名称和链接，备注等字段不看
            label, links = str(entry.get("名称") or "").strip(), [str(entry.get("链接") or "").strip()]
        else:
            text = str(entry or "")
            label = _NOTICE_LINK.sub("", text).strip(" \t\r\n[]()（）：:，,|-")
            links = [match.group(0) for match in _NOTICE_LINK.finditer(text)]
        match = _NOTICE_LINK.fullmatch(links[0]) if len(links) == 1 else None
        if match and label in _NOTICE_ORIGINS:
            found.add(match.group(1).lower())
    return found


def _notice_dispatch(row, roster):
    """交办行明示的人，没填才看原件。填了却不是单独一个人，就不署名。"""
    for field in ("交办对象", "主办"):
        value = row.get(field)
        if isinstance(value, str):
            value = value.strip()
        if value:
            return _notice_name(value)
    origins = _notice_origins(row.get("原件"))
    return roster().get(origins.pop()) if len(origins) == 1 else None


def _notice_claim(event, links, by_number, roster):
    """返回（姓名，还要核实的对话 id）。每件关联任务都指向同一个人才有姓名。"""
    talks = {_notice_talk(item) for item in (event.get("conversation"), *(event.get("conversations") or [])) if item}
    talk = talks.pop() if len(talks) == 1 else None
    names, proof = set(), None
    for work in event.get("works") or [None]:
        kind, _, number = (work or "").partition(":")
        if kind == "dispatch":
            same = by_number.get(number.strip(), [])
            names.add(_notice_dispatch(same[0], roster) if len(same) == 1 else None)
        elif talk and (work is None or links.get(work) == {talk}):
            names.add(roster().get(talk.lower()))
            proof = talk
        else:
            names.add(None)
    return (names.pop() if len(names) == 1 else None), proof


def _notice_direct(history, pending):
    """核实事件当时是用户直接交代，返回 {序号: 姓名}。只读元数据，先查最近的事件。"""
    proven, db = {}, None
    if not history or not pending:
        return proven
    try:
        db = sqlite3.connect(Path(history).absolute().as_uri() + "?mode=ro", uri=True, timeout=0.2)
        budget = iter(range(_NOTICE_STEPS))
        db.set_progress_handler(lambda: next(budget, None) is None, 1000)
        for at, index, talk, name in sorted(pending, reverse=True)[:_NOTICE_CHECKS]:
            if db.execute(_NOTICE_TURN, {"talk": talk, "at": at}).fetchone() == (1,):
                proven[index] = name
    except (sqlite3.Error, OSError, ValueError):
        pass  # 库缺失、损坏、被占用或超出上限：已核实的照用，其余不署名
    finally:
        if db is not None:
            db.close()
    return proven


def with_notice_recipients(events, works, rows, source, history, repeated=()):
    """返回事件列表，有确证的多一个 notice_recipient（原交办对象的姓名）；不改传入的数据。"""
    links, by_number, names, pending, loaded = {}, {}, {}, [], []

    def roster():
        if not loaded:
            loaded.append(_notice_roster(source))
        return loaded[0]

    for work in works:
        if isinstance(work, dict):
            talks = (item.get("id") if isinstance(item, dict) else None for item in work.get("conversations") or [])
            links.setdefault(work.get("id"), set()).update(map(_notice_talk, talks))
    for row in rows:
        if isinstance(row, dict) and row.get("编号"):
            by_number.setdefault(str(row["编号"]).strip(), []).append(row)
    for number in repeated:  # 同号不止一条，看不出是哪件
        by_number.pop(number, None)
    for index, event in enumerate(events):
        try:
            name, talk = _notice_claim(event, links, by_number, roster)
            if name and talk:
                at = when_ms(event.get("at"))
                if at:
                    pending.append((at, index, talk, name))
            elif name:
                names[index] = name
        except Exception:  # 一件的数据不对，只是它不署名
            continue
    names.update(_notice_direct(history, pending))
    return [
        {**event, "notice_recipient": names[index]} if index in names else event
        for index, event in enumerate(events)
    ]


class WorkItems:
    """Keeps ~/.agent-pet/work.json, which only the Mac app reads."""

    def __init__(self, home, dispatch_file=None):
        self.home = Path(home)
        self.dispatches = Dispatches(dispatch_file)
        self.scan_path = self.home / "work-scan.json"
        saved = self._load()
        self.conversations = saved.get("conversations") or {}
        self.first_seen = saved.get("first_seen") or {}
        self.dispatch_known = bool(saved.get("dispatch_known"))
        self.checks, self.closures = self._load_checks(saved)
        self.saved = json.dumps(saved, sort_keys=True, ensure_ascii=False)
        self.claude_paths, self.polls = {}, 0

    def _load(self):
        try:
            if self.scan_path.stat().st_size > 64 * 1024 * 1024:
                return {}
            value = json.loads(self.scan_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}
        good = isinstance(value, dict) and value.get("version") == STATE_VERSION and \
            isinstance(value.get("conversations"), dict) and isinstance(value.get("first_seen"), dict)
        return value if good else {}

    def _load_checks(self, saved):
        """Checkpoints and closed dispatches, as hashes and times. A file from before they were kept is brought up to date."""
        checks, closures = saved.get("checks"), saved.get("closures")
        if isinstance(checks, dict) and isinstance(closures, dict):
            return checks, closures
        for key, state in self.conversations.items():
            for name, value in new_state("").items():
                state.setdefault(name, value)
            if state["refs"] and not state["assigned"]:
                state["assigned"] = [[0, [digest(ref) for ref in state["refs"]]]]
            asks = [(call, asked, asked["kind"], call) for call, asked in state["pending"].items()]
            if state["marker"]:
                asks.append((None, state["marker"], "decision", state["marker"]["key"]))
            for call, asked, kind, old in asks:
                asked["mark"], asked["named"] = check_mark(asked["reason"]), named_numbers(asked["reason"])
                asked["id"] = "event:" + digest(key, kind, old)  # The user may know it by this name.
                note_ask(state, asked["mark"], asked["at"], call is not None, call, asked["named"])
        return {}, {}

    def update(self, timestamp, tasks, codex, history, claude_home, desktop, write):
        """codex: top-level threads as dicts with id, cwd, title, automatic, rollout_path and updated_ms."""
        rows = self.dispatches.read()
        numbers = [str(row["编号"]).strip() for row in rows]
        about = self._scan(timestamp, codex, history, claude_home, desktop, numbers)
        result = {"version": 1, "generated_at": iso(timestamp),
                  **self._compose(timestamp, tasks, rows, about, desktop)}
        result["events"] = with_notice_recipients(
            result["events"], result["works"], rows, self.dispatches.path, history, self.dispatches.repeated
        )
        for key, state in list(self.conversations.items()):
            if timestamp - max(state["seen_ms"], state["user_ms"]) > KEEP_WINDOW and key not in about:
                del self.conversations[key]
        self._prune(timestamp)
        state = {"version": STATE_VERSION, "conversations": self.conversations, "first_seen": self.first_seen,
                 "checks": self.checks, "closures": self.closures,
                 "dispatch_known": self.dispatch_known}
        saved = json.dumps(state, sort_keys=True, ensure_ascii=False)
        if saved != self.saved:
            write(self.scan_path, state)
            self.saved = saved
        write(self.home / "work.json", result)
        return result

    def _prune(self, timestamp):
        for entries in (self.checks, self.closures):
            for key in [key for key, entry in entries.items() if timestamp - entry["used"] > KEEP_WINDOW]:
                del entries[key]
            if len(entries) > MAX_CHECKS:
                for key in sorted(entries, key=lambda key: (entries[key]["used"], entries[key]["at"]))[:-MAX_CHECKS]:
                    del entries[key]

    def _scan(self, timestamp, codex, history, claude_home, desktop, numbers):
        """Returns what is known about every conversation in reach."""
        about, budget, items = {}, POLL_BYTES, CodexHistory(history)
        for thread in codex:
            key = "codex:" + thread["id"]
            about[key] = {"source": "Codex", "title": thread["title"], "cwd": thread["cwd"],
                          "automatic": thread["automatic"], "path": thread.get("rollout_path"), "kind": "codex",
                          "ended_ms": thread.get("ended_ms") or 0,
                          "updated_ms": thread["updated_ms"]}
        if self.polls % 5 == 0:
            self.claude_paths = {path.stem: path for path in (claude_home / "projects").glob("*/*.jsonl")}
        self.polls += 1
        for session_id, path in self.claude_paths.items():
            session = desktop.get(session_id) or {}
            try:
                modified = path.stat().st_mtime_ns // 1_000_000
            except OSError:
                continue
            if session.get("archived"):
                continue
            about["claude-code:" + session_id] = {
                "source": "Claude" if session else "Claude Code", "title": session.get("title") or "",
                "cwd": session.get("cwd"), "automatic": bool((session.get("signals") or {}).get("automatic")),
                "path": path, "kind": "claude", "updated_ms": modified,
                "url": "claude://code/continue?session=" + session["local_id"] if session.get("local_id") else None}
        for key, item in sorted(about.items(), key=lambda pair: -pair[1]["updated_ms"]):
            if timestamp - item["updated_ms"] > SCAN_WINDOW:
                continue
            state = self.conversations.get(key)
            if state is None:
                state = self.conversations[key] = new_state(item["path"])
            reader = Transcript(state, item["kind"], numbers)
            if item["path"] and budget > 0:
                budget -= reader.read(Path(item["path"]), budget)
            # A running thread adds items before its own record changes.
            if item["kind"] == "codex" and (item["updated_ms"] != state["items_at"] or
                                            timestamp - item["updated_ms"] < DAY):
                reader.items(items, key.split(":", 1)[1], item["updated_ms"])
                state["items_at"] = item["updated_ms"]
                if item["ended_ms"]:
                    reader.ended(item["ended_ms"])
        items.close()
        return about

    def _first_seen(self, key, timestamp, old):
        """When an undated record first turned up; zero if it was there before this app looked."""
        return self.first_seen.setdefault(key, 0 if old else timestamp)

    def _compose(self, timestamp, tasks, rows, about, desktop):
        live = {task["id"]: task for task in tasks}
        works, events, named, asked = {}, [], {}, []
        for row in rows:
            number = str(row["编号"]).strip()
            work, event = dispatch_work(row, 0)
            if work["state"] == "done":
                self._close(work, event, row, timestamp)
            else:
                self.closures.pop(digest(work["id"]), None)
                if event and not event["at"]:
                    event["at"] = self._first_seen(event["id"], timestamp, not self.dispatch_known)
            works[work["id"]], named[number] = work, work
            if event:
                (events if event["kind"] == "done" else asked).append(event)
            sources = row.get("原件") if isinstance(row.get("原件"), list) else []
            for source in sources:
                link = source.get("链接") if isinstance(source, dict) else source
                found = linked_conversation(link, desktop)
                if found:
                    work["links"][found[0]] = {"evidence": "原件", "source": found[1], "url": found[2]}
        if rows:
            self.dispatch_known = True
        shared = self._shared_refs()

        def resolve(ref, at):
            """The work item a reference names, if it still took work at that moment."""
            kind, value = ref.split(":", 1)
            work = named.get(value) if kind != "file" else None
            if work:
                return None if work["accepted_ms"] and at > work["accepted_ms"] else work
            if kind == "id" or (kind == "file" and ref not in shared):
                return None  # Looks like a number but nobody registered it, or only one side was told.
            identifier = "ref:" + digest(ref)
            return works.setdefault(identifier, {
                "id": identifier, "number": value if kind == "ref" else None, "project": None,
                "title": value if kind == "ref" else os.path.basename(value), "owner": None, "state": "open",
                "stage": "", "completed": None, "total": None, "updated_ms": 0, "accepted_ms": 0, "links": {}})

        current, plans_of = {}, {}
        for key, state in self.conversations.items():
            info = about.get(key) or {"automatic": True}
            running = (live.get(key) or {}).get("lane") == "running"
            for ref, at in state["mentions"].items():
                work = resolve(ref, at)
                if work:
                    work["links"].setdefault(key, {"evidence": "交办"})
                    work["updated_ms"] = max(work["updated_ms"], at) if work["state"] == "open" else work["updated_ms"]
            serving = [work for work in (resolve(ref, state["user_ms"]) for ref in state["refs"]) if work]
            for index, plan in enumerate(state["plans"]):
                if not plan["steps"]:
                    continue
                latest = index == len(state["plans"]) - 1
                targets = {work["id"]: work for work in (resolve(ref, plan["started"]) for ref in plan["refs"]) if work}
                for work in targets.values():
                    work["links"].setdefault(key, {"evidence": "交办"})
                if len(targets) == 1:
                    work = next(iter(targets.values()))
                    plans_of.setdefault(work["id"], {})[plan["id"]] = (plan, latest, running, key)
                else:
                    work = works.get(plan["id"]) or self._plan_work(plan, key, info, live.get(key), len(state["plans"]))
                    works[work["id"]] = work
                    work["links"][key] = {"evidence": "计划"}
                    self._apply(work, [(plan, latest, running, key)])
                    # Work served to an open dispatch is handed in there, not to the user.
                    internal = info["automatic"] or any(item["id"].startswith("dispatch:")
                                                        for item in list(targets.values()) + serving)
                    if plan["done_ms"] and not internal and not plan.get("told"):
                        events.append(self._done(work["id"], plan, key))
                if latest and not finished(plan):
                    serving.append(work)
            if state["unit"] and not serving and not (state["plans"] and state["plans"][-1]["started"] >= state["user_ms"] > 0):
                # The thread keeps a result of its own that nothing else names.
                identifier = "result:" + digest(key)
                work = works[identifier] = self._plan_work(
                    {"id": identifier, "title": info.get("title") or "未命名任务"}, key, info, live.get(key), 1)
                work["links"][key] = {"evidence": "结果"}
                work["updated_ms"] = state["unit"]["updated"]
                serving.append(work)
            ready = state["ready"]
            for work in serving:
                if ready and work["state"] == "open" and not work["id"].startswith("dispatch:"):
                    work["stage"] = "结果已备好"
                    work["ready"] = not running
            seen = {}
            for work in serving:
                seen[work["id"]] = work
                if running and work["state"] == "open":
                    work["running"] = True
            current[key] = list(seen)
        for work in works.values():
            if work["id"].startswith("ref:") and len(work["links"]) and work["number"]:
                owner = min(work["links"], key=lambda key: self.conversations.get(key, {}).get("mentions", {}).get(
                    "ref:" + work["number"], timestamp))
                info, task = about.get(owner) or {}, live.get(owner) or {}
                work["title"] = task.get("topic_label") or task.get("title") or info.get("title") or work["title"]
                work["project"] = self._project(info.get("cwd"))
        for identifier, plans in plans_of.items():
            work = works[identifier]
            self._apply(work, list(plans.values()))
            if identifier.startswith("ref:") and work["state"] == "done":
                plan, _, _, key = max(plans.values(), key=lambda entry: entry[0]["done_ms"])
                if not plan.get("told") and not all((about.get(entry[3]) or {"automatic": True})["automatic"] for entry in plans.values()):
                    events.append(self._done(identifier, plan, key))
        for work in works.values():
            if work["state"] == "open" and work.pop("ready", False) and not work.get("running"):
                work["state"] = "done"
            if work["state"] == "open" and not work["stage"]:
                work["stage"] = "进行中" if work.get("running") else "已开始"
        events += self._requests(timestamp, tasks, about, works, current, resolve, asked)
        return {"works": [self._public(work, live, about) for work in works.values()],
                "events": [{**event, "at": iso(event["at"])} for event in events]}

    def _close(self, work, event, row, timestamp):
        """Settle once when a dispatch was accepted; filling in the time later is not a second acceptance."""
        known = self.closures.get(digest(work["id"]))
        if known is None:
            recorded = closing_ms(row.get("验收时刻"))
            if self.dispatch_known:
                closed = min(recorded or timestamp, timestamp)
                at = closed
            else:  # Accepted before this app looked.
                closed = min(recorded or work["updated_ms"] or timestamp, timestamp)
                at = event["at"]
            known = self.closures[digest(work["id"])] = {"id": event["id"], "closed": closed, "at": at}
        known["used"] = timestamp // DAY * DAY
        work["accepted_ms"], event["id"], event["at"] = known["closed"], known["id"], known["at"]

    def _shared_refs(self):
        """Deliverables that more than one conversation was explicitly told to produce."""
        owners = {}
        for key, state in self.conversations.items():
            for ref in state["mentions"]:
                if ref.startswith("file:"):
                    owners.setdefault(ref, set()).add(key)
        return {ref for ref, keys in owners.items() if len(keys) > 1}

    @staticmethod
    def _project(cwd):
        if not isinstance(cwd, str) or "scratch-workspaces" in cwd:
            return None
        return os.path.basename(cwd.rstrip("/")) or None

    @staticmethod
    def _plan_work(plan, key, info, task, count):
        name = (task or {}).get("topic_label") or (task or {}).get("title") or info.get("title")
        return {"id": plan["id"], "number": None, "project": WorkItems._project(info.get("cwd")),
                "title": name if name and count == 1 else plan["title"], "owner": None, "state": "open",
                "stage": "", "completed": None, "total": None, "updated_ms": 0, "accepted_ms": 0, "links": {}}

    @staticmethod
    def _apply(work, entries):
        """Progress from the plans kept for a work item. A dispatch's own count and state come first."""
        plans = [entry[0] for entry in entries]
        newest = max(plans, key=lambda plan: plan["updated"])
        if work["state"] == "open":
            work["updated_ms"] = max(work["updated_ms"], newest["updated"])
            if len(plans) == 1 and work["total"] is None:
                work["completed"], work["total"] = (sum(status == "completed" for _, status in newest["steps"]),
                                                    len(newest["steps"]))
            if any(running and latest and not finished(plan) for plan, latest, running, _ in entries):
                work["running"] = True
        if work["id"].startswith("dispatch:"):
            if newest["stage"] and work["state"] == "open":
                work["step"] = newest["stage"]
            return
        if all(plan["done_ms"] for plan in plans):
            work["state"], work["stage"] = "done", "已完成"
        elif not any(latest for _, latest, _, _ in entries):
            work["state"], work["stage"] = "stopped", "已换计划"
        else:
            work["stage"] = newest["stage"] or ("收尾中" if finished(newest) else "进行到一半"
                                                if any(status == "completed" for _, status in newest["steps"]) else "未开始")

    @staticmethod
    def _done(identifier, plan, key):
        return {"id": "event:" + digest(plan["id"], "done", *sorted(step[0] for step in plan["steps"])), "kind": "done",
                "reason": "做完了，等你看", "at": plan["done_ms"], "works": [identifier], "conversation": key}

    def _check(self, mark, conversation, tasks, at, timestamp, name=None):
        """The one record of a request, whichever conversation of the same work makes it.

        Sharing a work item joins conversations; the same words alone never do.
        """
        def fits(check):
            if tasks & set(check["tasks"]):
                return True
            if conversation not in check["conversations"]:
                return False
            # The same conversation asking again keeps its record while its work gets a name or a number.
            end = max(check["answered"], check["closed"])
            return not end or at <= end or (not check["closed"] and not (tasks and check["tasks"]))

        found = sorted((check["at"], key) for key, check in self.checks.items() if check["mark"] == mark and fits(check))
        if found:
            mine = [entry for entry in found if conversation in self.checks[entry[1]]["conversations"]]
            key = (mine or found)[0][1]
            check = self.checks[key]
            common = tasks & set(check["tasks"])
            if common or (tasks and not check["closed"]):
                check["tasks"] = sorted(common or tasks)
            for _, other in found:
                twin = self.checks[other]
                if other != key and not (check["answered"] or check["closed"] or twin["answered"] or twin["closed"]) and \
                        set(check["tasks"]) & set(twin["tasks"]):
                    # Asked separately before anything showed that it was the same work.
                    if twin["at"] < check["at"]:
                        key, other, check, twin = other, key, twin, check
                    check["tasks"] = sorted(set(check["tasks"]) & set(twin["tasks"]))
                    check["conversations"] = sorted(set(check["conversations"]) | set(twin["conversations"]))
                    del self.checks[other]
        else:
            owner = min(tasks) if tasks else conversation
            key = digest(mark, owner, 0)
            if key in self.checks:
                key = digest(mark, owner, at or timestamp)
            check = self.checks[key] = {"id": name or "event:" + key, "mark": mark, "tasks": sorted(tasks), "at": at,
                                        "conversations": [], "since": 0, "answered": 0, "closed": 0, "by": {}}
        if conversation not in check["conversations"]:
            check["conversations"] = (check["conversations"] + [conversation])[-40:]
        check["used"] = timestamp // DAY * DAY
        return check

    @staticmethod
    def _again(check, at):
        """The same words, asked anew after an answer: a request of its own."""
        check.update(id="event:" + digest(check["mark"], (check["tasks"] or check["conversations"])[0], "again", at),
                     at=at, since=at, answered=0, closed=0, reopened=0, by={})

    def _requests(self, timestamp, tasks, about, works, current, resolve, dispatched):
        """Real requests to the user, whether or not the conversation is still running."""
        result, handled, silent = [], {}, {}
        by_hash = {digest(identifier): work for identifier, work in works.items()}
        handing_in = {event["works"][0] for event in dispatched if event["handed_in"]}

        def closed(work):
            return work["id"].startswith("dispatch:") and work["state"] == "done"

        def alive(work, at):
            return work["state"] != "stopped" and (not closed(work) or work["accepted_ms"] >= at)

        def only(found, named):
            """The one work item a conversation is linked to, or those the request itself names."""
            chosen = [work for work in found if work["number"] and digest(work["number"]) in named]
            return chosen or found

        def linked(key, at):
            found = [work for work in works.values() if key in work["links"] and alive(work, at) and
                     (work["state"] == "open" or closed(work))]
            return found if len(found) == 1 else []

        def subject(key, at, named=()):
            """The work a request is about, and whether all of it had been accepted before the request."""
            serving = [works[identifier] for identifier in current.get(key, []) if works[identifier]["state"] != "stopped"]
            found = [work for work in serving if alive(work, at)]
            if serving and not found:
                return serving, True
            return only(found or linked(key, at), named), False

        def add(key, kind, reason, at, mark, serving):
            result.append({"id": "event:" + digest(key, kind, mark), "kind": kind, "reason": reason, "at": at,
                           "works": [work["id"] for work in serving if not closed(work)], "conversation": key})

        # Answers first, so that no copy of an answered request is taken for a new one.
        for key, state in self.conversations.items():
            info = about.get(key)
            if info is None or info["automatic"]:
                continue  # What a parent agent or a schedule writes is not the user's answer.
            for mark, answer in state["answers"].items():
                serving = self._assigned_then(key, state, answer["asked"], resolve, works)
                serving = only([work for work in serving if alive(work, answer["asked"])], answer["named"])
                check = self._check(mark, digest(key), {digest(work["id"]) for work in serving}, answer["asked"], timestamp)
                if answer["at"] >= check["since"]:
                    check["answered"] = max(check["answered"], answer["at"])
                    check["by"][digest(key)] = answer["card"]

        asks = []
        for event in dispatched:
            work = works[event["works"][0]]
            if event["mark"] is None:
                result.append({name: value for name, value in event.items() if name not in ("mark", "handed_in")})
                continue
            asks.append({"key": None, "from": digest(work["id"]), "kind": event["kind"], "reason": event["reason"],
                         "at": event["at"], "mark": event["mark"], "works": [work], "over": False, "card": False})

        def ask(key, kind, asked, own, card=False):
            """Queue a request; own tells apart those that name nothing to compare."""
            serving, over = subject(key, asked["at"], asked.get("named") or ())
            handled[key] = max(handled.get(key, 0), asked["at"])
            if asked.get("mark"):
                asks.append({"key": key, "from": digest(key), "kind": kind, "reason": asked["reason"], "at": asked["at"],
                             "mark": asked["mark"], "works": serving, "over": over, "card": card, "name": asked.get("id")})
            elif (over and not card) or (not over and serving and all(closed(work) for work in serving)):
                silent[key] = max(silent.get(key, 0), asked["at"])
            else:
                add(key, kind, asked["reason"], asked["at"], own, [] if over else serving)

        live = {task["id"]: task for task in tasks}
        for key, state in self.conversations.items():
            info = about.get(key)
            if info is None or timestamp - max(state["seen_ms"], state["user_ms"]) > SCAN_WINDOW:
                continue
            for call, asked in state["pending"].items():
                if asked.get("stays") and info["automatic"]:
                    continue
                if asked["kind"] == "decision" and (live.get(key) or {}).get("status") == "waiting":
                    # The agent cannot go on until this is approved, whatever became of the work.
                    serving, over = subject(key, asked["at"])
                    handled[key] = max(handled.get(key, 0), asked["at"])
                    add(key, asked["kind"], asked["reason"], asked["at"], call, [] if over else serving)
                    continue
                ask(key, asked["kind"], asked, call, True)
            marker = state["marker"]
            if marker and not info["automatic"]:
                ask(key, "decision", marker, marker["key"])
        shown = {}

        def settle():
            for asked in sorted(asks, key=lambda asked: (not asked["card"], asked["at"], asked["from"])):
                key, at = asked["key"], asked["at"]
                serving = {digest(work["id"]) for work in asked["works"]}
                if asked["over"]:
                    known = any(check["mark"] == asked["mark"] and serving & set(check["tasks"])
                                for check in self.checks.values())
                    if known or not asked["card"]:
                        silent[key] = max(silent.get(key, 0), at)
                        continue
                    serving = set()  # A new card after acceptance is not about the accepted work.
                check = self._check(asked["mark"], asked["from"], serving, at, timestamp, asked.get("name"))
                about_now = [by_hash[name] for name in check["tasks"] if name in by_hash]
                still = [work for work in about_now if not closed(work)]
                if about_now and not still:
                    check["closed"] = max(work["accepted_ms"] for work in about_now) or timestamp
                elif still:
                    if check["closed"]:
                        check["reopened"], check["closed"] = check["closed"], 0
                    if 0 < check.get("reopened", 0) < at:
                        self._again(check, at)  # Sent back, and asked anew since.
                if check["answered"] and not check["closed"] and at > check["answered"] and asked["from"] in check["by"] and \
                        (asked["card"] or not check["by"][asked["from"]]):
                    self._again(check, at)
                if check["answered"] or check["closed"]:
                    if key:
                        silent[key] = max(silent.get(key, 0), at)
                    continue
                check["at"] = min(check["at"], at)
                shown.setdefault(id(check), (check, []))[1].append(asked)
            asks.clear()

        settle()
        heard = {event["conversation"] for event in result} | {asked["key"] for _, group in shown.values() for asked in group}
        for task in tasks:
            key, state = task["id"], self.conversations.get(task["id"])
            if not task.get("needs_you") or task["status"] in ("failed", "waiting"):
                continue
            mark = task.get("answer_revision") or task["updated_at"]
            at = when_ms(task["updated_at"]) or timestamp
            # The app's own summary of an answer whose request was already read.
            if state and at < state["user_ms"] or key in heard or key in handled and at <= handled[key] + 120_000:
                continue
            reason = task.get("reason") or "在等你处理"
            asked = {"reason": reason, "at": at, "mark": check_mark(reason), "named": named_numbers(reason)}
            if state and not note_ask(state, asked["mark"], at, named=asked["named"]):
                continue
            ask(key, "question", asked, mark)
        settle()
        kept = {id(check) for check in self.checks.values()}
        for check, group in [entry for name, entry in shown.items() if name in kept]:
            told = list(dict.fromkeys(asked["key"] for asked in group if asked["key"]))
            result.append({"id": check["id"], "kind": group[0]["kind"], "reason": group[0]["reason"], "at": check["at"],
                           "works": [by_hash[name]["id"] for name in check["tasks"]
                                     if name in by_hash and not closed(by_hash[name])],
                           "conversation": told[0] if told else None, "conversations": told})
        visible = {name for event in result for name in event.get("conversations") or [event["conversation"]] if name}

        for key, state in self.conversations.items():
            info, ready = about.get(key), state["ready"]
            if not ready or info is None or info["automatic"] or key in visible or \
                    timestamp - max(state["seen_ms"], state["user_ms"]) > SCAN_WINDOW:
                continue
            serving, over = subject(key, ready["at"])
            # A result made for an open dispatch goes to whoever accepts it.
            internal = any(work["id"].startswith("dispatch:") and not work["for_user"] for work in serving)
            if over or internal or (serving and all(closed(work) or work["id"] in handing_in for work in serving)):
                continue
            add(key, "ready", "结果备好了，等你看", ready["at"], ready["key"], serving)
            visible.add(key)
        for task in tasks:
            key = task["id"]
            if not task.get("needs_you") or task["status"] != "waiting":
                continue
            state = self.conversations.get(key) or {}
            blocked = [asked for asked in (state.get("pending") or {}).values() if not asked.get("stays")]
            # Waiting for an answer is the request above. A permission is a wait of its own.
            if task.get("reason") == _BLOCKED_ON_ANSWER and (key in visible or key in silent and blocked) or \
                    blocked and key in visible:
                continue
            mark = task["updated_at"]
            if key.startswith("web:"):
                # A tab reports again and again; it is one wait until the tab says otherwise.
                mark = iso(self.first_seen.setdefault("wait:" + key, timestamp))
            at = when_ms(mark) or timestamp
            serving, over = subject(key, at)
            add(key, "approval", task.get("reason") or "在等你处理", at, mark, [] if over else serving)
        waits = {"wait:" + task["id"] for task in tasks if task["status"] in ("waiting", "unknown")}
        for key in [key for key in self.first_seen if key.startswith("wait:") and key not in waits]:
            del self.first_seen[key]
        return result

    @staticmethod
    def _assigned_then(key, state, at, resolve, works):
        """The work a conversation had been given at an earlier moment."""
        plans = [plan for plan in state["plans"] if plan["started"] <= at and not 0 < plan["done_ms"] < at][-1:]
        planned = [ref for plan in plans for ref in plan["refs"]]
        refs = {digest(ref): ref for ref in list(state["mentions"]) + state["refs"] + planned}
        history = [names for moment, names in state["assigned"] if moment <= at]
        wanted = (history[-1] if history else []) + [digest(ref) for ref in planned]
        found = {work["id"]: work for work in (resolve(refs[name], at) for name in wanted if name in refs) if work}
        if not found:
            # Nothing was named just then: the only work it had been linked to, if there is one.
            earlier = {name for names in history for name in names}
            for work in [resolve(refs[name], at) for name in earlier if name in refs] + \
                    [work for work in works.values() if (work["links"].get(key) or {}).get("evidence") == "原件"]:
                if work and work["state"] != "stopped" and (not work["accepted_ms"] or work["accepted_ms"] >= at):
                    found[work["id"]] = work
            if len(found) != 1:
                return []
        return list(found.values())

    @staticmethod
    def _public(work, live, about):
        links = []
        for key, link in work["links"].items():
            task, info = live.get(key) or {}, about.get(key) or {}
            source = task.get("source") or info.get("source") or link.get("source") or \
                ("Codex" if key.startswith("codex:") else "Claude")
            links.append({"id": key, "source": source, "url": task.get("url") or info.get("url") or link.get("url"),
                          "title": task.get("topic_label") or task.get("title") or info.get("title") or "",
                          "evidence": link["evidence"]})
        state = work["state"]
        stage = work["stage"]
        if state == "open" and work.get("step"):
            stage = "{} · {}".format(stage, work["step"])
        return {"id": work["id"], "number": work["number"], "project": work["project"], "title": work["title"],
                "owner": work["owner"], "state": "running" if state == "open" and work.get("running") else state,
                "stage": stage, "completed": work["completed"], "total": work["total"],
                "updated_at": iso(work["updated_ms"]) if work["updated_ms"] else None, "conversations": links}
