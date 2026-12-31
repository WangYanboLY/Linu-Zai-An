#!/usr/bin/env python3
"""Offline Codex usage ledger. Reads only accounting fields; never emits paths or content."""
import argparse
from collections import Counter
import contextlib
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import time

UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)
FIELDS = ("input_tokens", "cached_input_tokens", "output_tokens")
HORIZON = 8 * 86400


def digest(s):
    return hashlib.sha256(s.encode()).hexdigest()


def stamp(s):
    try:
        if isinstance(s, (int, float)):
            return float(s) if 0 < s < 1e11 else None
        d = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
        return d.timestamp() if d.tzinfo else None
    except (ValueError, TypeError, AttributeError, OverflowError):
        return None


def counts(d):
    if not isinstance(d, dict) or any(type(d.get(k)) is not int or d[k] < 0 for k in FIELDS):
        return None
    i, c, o = (d[k] for k in FIELDS)
    return (i, c, o) if c <= i else None


def public_names(home):
    """Only explicit public claim person/receipt pairs; ambiguous IDs remain anonymous."""
    pairs = {}
    allowed = set()
    roster = home / "AISys-Local/协作制度/留言板/数据/名册"
    try:
        allowed = {p.name for p in roster.iterdir() if p.is_file() and
                   re.fullmatch(r"(?:[\u4e00-\u9fff]{2,5}|[A-Za-z0-9_-]{2,24})", p.name)}
    except OSError:
        pass
    def add(name, tid):
        if name in allowed and isinstance(tid, str) and UUID.fullmatch(tid):
            pairs.setdefault(digest(tid.lower()), set()).add(name)
    # Optional local mapping. No bundled identities.
    explicit = {}
    for mapping in (home / ".agent-pet/人员映射.json",
                    home / ".agent-pet/token-tracker-names.json"):
        try:
            doc = json.loads(mapping.read_text(encoding="utf-8"))
            if isinstance(doc, dict):
                for tid,name in doc.items():
                    if (isinstance(name,str) and isinstance(tid,str) and UUID.fullmatch(tid)
                            and re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_· -]{2,24}",name)):
                        explicit[digest(tid.lower())] = name
        except (OSError, ValueError, TypeError):
            pass
    try:
        s = (home / "AISys-Local/调度/数据.js").read_text(encoding="utf-8")
        doc = json.loads(s.split("=", 1)[1].strip().rstrip(";"))
        def visit(x):
            if isinstance(x, dict):
                if "人" in x and "凭号" in x:
                    add(x["人"], x["凭号"])
                for v in x.values():
                    visit(v)
            elif isinstance(x, list):
                for v in x:
                    visit(v)
        visit(doc.get("交办", []))
    except (OSError, ValueError, IndexError, TypeError):
        pass
    # Self-identification in public reports only; never infer identity from mentions.
    reports = home / "AISys-Local/记录/报到"
    for p in reports.glob("*.txt"):
        tid = p.stem
        if not UUID.fullmatch(tid):
            continue
        try:
            with p.open(encoding="utf-8") as f:
                head = f.read(600)
            for n in allowed:
                if re.search(r"(?:我是|我叫|本人姓名[：:]|姓名[：:])\s*" + re.escape(n) + r"(?![\u4e00-\u9fff])", head):
                    add(n, tid)
        except (OSError, UnicodeError):
            continue
    inferred = {k: next(iter(v)) for k, v in pairs.items() if len(v) == 1}
    inferred.update(explicit)
    for sid, name in state_names(home).items():
        inferred.setdefault(sid, name)
    return inferred


def state_names(home):
    """Read only role metadata from the local Codex thread index."""
    path = home / ".codex/state_5.sqlite"
    if not path.is_file():
        return {}
    try:
        with contextlib.closing(sqlite3.connect(path.as_uri()+"?mode=ro", uri=True)) as db:
            rows = db.execute("SELECT id,agent_nickname,agent_path FROM threads").fetchall()
    except (OSError, sqlite3.Error, ValueError):
        return {}
    labels = {}
    for tid, nick, agent_path in rows:
        if not isinstance(tid,str) or not UUID.fullmatch(tid):
            continue
        leaf = agent_path.rsplit("/",1)[-1] if isinstance(agent_path,str) and agent_path.startswith("/root/") else ""
        label = leaf if re.fullmatch(r"[A-Za-z0-9_-]{2,24}",leaf) else nick
        if not isinstance(label,str) or not re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_-]{2,24}",label):
            continue
        labels[digest(tid.lower())] = label
    frequency = Counter(labels.values())
    return {sid: (label if frequency[label] == 1 else label+" · "+sid[:6])
            for sid,label in labels.items()}


def compact_model(value):
    """Only publish familiar model names, never arbitrary strings from a log."""
    if not isinstance(value, str):
        return None
    value = value.strip().lower()
    m = re.fullmatch(r"gpt-(\d+(?:\.\d+)?)(?:-(astra|sol|luna|terra|mini|nano|pro|codex))?(?:-\d{4}-\d\d-\d\d)?", value)
    if m:
        return (m[1] + " " + (m[2] or "").title()).strip()
    m = re.fullmatch(r"claude-(opus|sonnet|haiku)-(\d+)(?:[.-](\d{1,2}))?(?:-\d{8})?(?:\[1m\])?", value)
    if m:
        return m[1].title() + " " + m[2] + ("." + m[3] if m[3] else "")
    m = re.fullmatch(r"claude-(\d+)[.-](\d+)-(opus|sonnet|haiku)(?:-\d{8})?", value)
    if m:
        return m[3].title() + " " + m[1] + "." + m[2]
    return None


def configured_models(home):
    """Snapshot of the contributing seats, not an attribution of past requests."""
    path = home / ".codex/state_5.sqlite"
    try:
        with contextlib.closing(sqlite3.connect(path.resolve().as_uri()+"?mode=ro", uri=True, timeout=1)) as db:
            columns = {r[1] for r in db.execute("PRAGMA table_info(threads)")}
            effort = "reasoning_effort" if "reasoning_effort" in columns else "NULL"
            result = {}
            for tid, raw, level in db.execute("SELECT id,model," + effort + " FROM threads"):
                if not isinstance(tid, str) or not UUID.fullmatch(tid):
                    continue
                label = compact_model(raw)
                if label:
                    level = level if level in ("minimal","low","medium","high","xhigh","max","ultra","persistent") else None
                    result[digest(tid.lower())] = (label, level)
            return result
    except (OSError, sqlite3.Error, ValueError):
        return {}


def model_summary(evidence, current):
    # Never split, relabel or re-total token quantities on the basis of today's model.
    labels = sorted({label for label, _, _ in evidence if label})
    if not labels:
        return {"model_kind": "unknown"}
    levels = {level for _, level, _ in evidence}
    missing = any(not label for label, _, _ in evidence)
    mixed = len(labels) > 1
    result = {"model_kind": "mixed" if mixed else ("current" if current else "recent"),
              "models": labels, "partial": missing}
    if not mixed:
        result["model"] = labels[0]
        if len(levels) == 1 and None not in levels:
            result["effort"] = next(iter(levels))
    if not current:
        latest = max(t for _, _, t in evidence)
        last = {label for label, _, t in evidence if t == latest}
        if len(last) == 1 and None not in last:
            result["last_model"] = next(iter(last))
    return result


def db_open(path):
    db = sqlite3.connect(path, timeout=30)
    db.executescript("""
    CREATE TABLE IF NOT EXISTS files(k TEXT PRIMARY KEY, dev INTEGER, ino INTEGER,
       offset INTEGER, state TEXT);
    CREATE TABLE IF NOT EXISTS usage(k TEXT PRIMARY KEY, file TEXT, sid TEXT,
       t REAL, inp INTEGER, cached INTEGER, out INTEGER);
    CREATE TABLE IF NOT EXISTS records(k TEXT PRIMARY KEY, file TEXT, sid TEXT,
       t REAL, inp INTEGER, cached INTEGER, out INTEGER);
    CREATE INDEX IF NOT EXISTS records_time ON records(t);
    CREATE INDEX IF NOT EXISTS records_sid ON records(sid);
    CREATE INDEX IF NOT EXISTS records_file ON records(file);
    CREATE INDEX IF NOT EXISTS usage_time ON usage(t);
    CREATE INDEX IF NOT EXISTS usage_sid ON usage(sid);
    CREATE INDEX IF NOT EXISTS usage_file ON usage(file);
    CREATE TABLE IF NOT EXISTS limits(t REAL, mins INTEGER, end REAL,
       PRIMARY KEY(t, mins, end));
    CREATE TABLE IF NOT EXISTS observations(t REAL, mins INTEGER, end REAL, used REAL,
       PRIMARY KEY(t, mins, end));
    CREATE TABLE IF NOT EXISTS claude_usage(k TEXT PRIMARY KEY, file TEXT, src TEXT,
       sid TEXT, t REAL, inp INTEGER, cached INTEGER, out INTEGER);
    CREATE TABLE IF NOT EXISTS branches(file TEXT PRIMARY KEY, label TEXT);
    CREATE TABLE IF NOT EXISTS claude_models(k TEXT PRIMARY KEY, label TEXT);
    CREATE INDEX IF NOT EXISTS claude_time ON claude_usage(src,t);
    CREATE INDEX IF NOT EXISTS claude_file ON claude_usage(file);
    CREATE TABLE IF NOT EXISTS nickfiles(k TEXT PRIMARY KEY, sid TEXT, name TEXT);
    """)
    if db.execute("PRAGMA user_version").fetchone()[0] < 3:
        with db:
            db.execute("DELETE FROM usage")
            db.execute("DELETE FROM records")
            db.execute("DELETE FROM limits")
            db.execute("UPDATE files SET offset=0,state=?", (json.dumps([None,None,False]),))
            db.execute("PRAGMA user_version=3")
    if db.execute("PRAGMA user_version").fetchone()[0] < 4:
        with db:
            db.execute("UPDATE files SET offset=0,state=?", (json.dumps([None,None,False]),))
            db.execute("PRAGMA user_version=4")
    if db.execute("PRAGMA user_version").fetchone()[0] < 5:
        with db:
            db.execute("DELETE FROM usage")
            db.execute("DELETE FROM records")
            db.execute("DELETE FROM observations")
            db.execute("DELETE FROM limits")
            db.execute("UPDATE files SET offset=0,state=?", (json.dumps([None,None,False]),))
            db.execute("PRAGMA user_version=5")
    if db.execute("PRAGMA user_version").fetchone()[0] < 6:
        with db:
            # Index only existing Claude files once. The ledger remains readable by older builds.
            db.execute("UPDATE files SET offset=0 WHERE k IN (SELECT file FROM claude_usage)")
            db.execute("PRAGMA user_version=6")
    return db


def ingest(db, path, key, state, offset, now):
    sid, last, fork = state
    with path.open("rb") as f:
        f.seek(offset)
        while True:
            line = f.readline()
            if not line or not line.endswith(b"\n"):
                break
            offset = f.tell()
            if not any(v in line for v in (b'"session_meta"', b'"token_usage_record"', b'"token_count"')):
                continue
            try:
                obj = json.loads(line)
                typ, p = obj.get("type"), obj.get("payload", {})
                t = stamp(obj.get("timestamp"))
                if typ == "session_meta":
                    raw = p.get("id")
                    if isinstance(raw, str) and UUID.fullmatch(raw):
                        sid = digest(raw.lower())
                        fork = bool(p.get("forked_from_id"))
                    continue
                if not sid or t is None or t > now + 300:
                    continue
                if typ == "event_msg" and p.get("type") == "token_count":
                    limits = p.get("rate_limits") or {}
                    if limits.get("limit_id") in (None, "codex"):
                        for side in ("primary", "secondary"):
                            w = limits.get(side) or {}
                            m, end = w.get("window_minutes"), stamp(w.get("resets_at"))
                            if type(m) is int and m in (300, 10080) and end and t >= now-HORIZON:
                                db.execute("INSERT OR IGNORE INTO limits VALUES(?,?,?)", (t,m,end))
                                used = w.get("used_percent")
                                if type(used) in (int,float) and 0 <= used <= 100:
                                    db.execute("INSERT OR IGNORE INTO observations VALUES(?,?,?,?)",
                                               (t,m,end,used))
                    info = p.get("info") or {}
                    cur = counts(info.get("total_token_usage"))
                    if not cur:
                        continue
                    # A token_count is a snapshot. Count its explicitly reported last
                    # call once per distinct cumulative snapshot, never the cumulative
                    # difference (snapshots can skip or arrive out of order).
                    delta = counts(info.get("last_token_usage")) if cur != last else None
                    if delta and delta[1] <= delta[0] and (delta[0] or delta[2]) and t >= now-HORIZON:
                        snap = digest(sid + ":" + repr(cur))
                        db.execute("INSERT OR IGNORE INTO usage VALUES(?,?,?,?,?,?,?)",
                                   ("s:"+snap,key,sid,t,*delta))
                    last = cur
                elif typ == "token_usage_record":
                    rawid = p.get("thread_id")
                    if isinstance(rawid, str) and digest(rawid.lower()) != sid:
                        continue  # inherited/other thread
                    u = counts(p.get("usage"))
                    cur = counts(p.get("thread_token_usage"))
                    rid = p.get("response_id")
                    if not u or not isinstance(rid, str) or not rid:
                        continue
                    # Per-response usage is authoritative. Never add it to
                    # cumulative event snapshots for the same session.
                    snap = "r:" + digest(rid)
                    if t >= now-HORIZON:
                        db.execute("INSERT OR IGNORE INTO records VALUES(?,?,?,?,?,?,?)",
                                   (snap,key,sid,t,*u))
                    # Records are a fallback only when no token_count exists for
                    # this session. Do not advance the snapshot cursor here.
            except (ValueError, TypeError, AttributeError, OverflowError):
                continue
    return [sid, last, fork], offset


def scan(db, home, now):
    paths = []
    for root in (home / ".codex/sessions", home / ".codex/archived_sessions"):
        if root.is_dir():
            paths.extend(root.rglob("*.jsonl"))
    with db:
        for path in paths:
            try:
                st = path.stat()
                if st.st_mtime < now-HORIZON:
                    continue
                key = digest(str(path))
                if not db.execute("SELECT 1 FROM nickfiles WHERE k=?",(key,)).fetchone():
                    # Only a nickname exactly matching a public roster entry is usable.
                    sid = name = None
                    try:
                        with path.open("rb") as f:
                            first = json.loads(f.readline(1024*1024))
                        meta = first.get("payload") or {}
                        tid, nick = meta.get("id"),meta.get("agent_nickname")
                        roster = home/"AISys-Local/协作制度/留言板/数据/名册"
                        if (first.get("type")=="session_meta" and isinstance(tid,str)
                                and UUID.fullmatch(tid) and isinstance(nick,str)
                                and re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_-]{2,24}",nick)
                                and (roster/nick).is_file()):
                            sid, name = digest(tid.lower()), nick
                    except (OSError, ValueError, AttributeError):
                        pass
                    db.execute("INSERT OR REPLACE INTO nickfiles VALUES(?,?,?)",(key,sid,name))
                row = db.execute("SELECT dev,ino,offset,state FROM files WHERE k=?", (key,)).fetchone()
                if row and (row[0], row[1]) == (st.st_dev, st.st_ino) and row[2] <= st.st_size:
                    offset, state = row[2], json.loads(row[3])
                else:
                    if row:
                        db.execute("DELETE FROM usage WHERE file=?", (key,))
                        db.execute("DELETE FROM records WHERE file=?", (key,))
                    offset, state = 0, [None, None, False]
                if offset == st.st_size:
                    continue
                state, offset = ingest(db, path, key, state, offset, now)
                db.execute("INSERT OR REPLACE INTO files VALUES(?,?,?,?,?)",
                           (key,st.st_dev,st.st_ino,offset,json.dumps(state)))
            except OSError:
                continue
        db.execute("DELETE FROM usage WHERE t < ?", (now-HORIZON,))
        db.execute("DELETE FROM records WHERE t < ?", (now-HORIZON,))
        db.execute("DELETE FROM limits WHERE t < ?", (now-HORIZON,))
        db.execute("DELETE FROM observations WHERE t < ?", (now-HORIZON,))


def observed_start(observations, mins, now):
    """Find a confirmed window change; the new end minus duration is an estimate."""
    prev = found = None
    ends = Counter()
    for t,end,used in observations:
        if not (0 <= used <= 100 and t <= now and end > t):
            continue
        if prev:
            pt,pe,pu = prev
            if abs(end-pe) > 120 and used < pu-2:
                estimate = end-mins*60
                if pt-120 <= estimate <= t+120:
                    found = (estimate, "按官方窗口推算")
                    ends.clear()
                elif pt <= pe <= t:
                    found = (pe, "按官方前次重置时刻")
                    ends.clear()
        if found and found[1] == "按官方窗口推算" and abs(end-mins*60-found[0]) <= 120:
            ends[end] += 1
        prev = (t,end,used)
    if found and ends:
        found = (ends.most_common(1)[0][0]-mins*60, found[1])
    return found if found and now-found[0] <= mins*60+120 else None


def reset_start(db, mins, now):
    obs = db.execute("SELECT t,end,used FROM observations WHERE mins=? AND t<=? ORDER BY t,end",
                     (mins,now))
    found = observed_start(obs,mins,now)
    return found[0] if found else None


def official_observations(home):
    result = {}
    try:
        text = (home / "AISys-Local/调度/数据.js").read_text(encoding="utf-8")
        subscriptions = json.loads(text.split("=",1)[1].strip().rstrip(";"))["订阅"]
        for sub in subscriptions:
            name = {"GPT":"codex","Claude I":"claude","Claude II":"claude-second"}.get(sub.get("名称"))
            if not name:
                continue
            for w in sub.get("历史读数", []) + sub.get("窗口", []):
                mins = {"5小时":300,"周":10080}.get(w.get("周期"))
                t,end = stamp(w.get("采样时刻")),stamp(w.get("重置时刻"))
                rem = w.get("余量")
                if (mins and w.get("性质")=="实测" and t and end and
                        type(rem) in (int,float) and 0 <= rem <= 100 and
                        ("官方" in str(w.get("来源")) or "用量" in str(w.get("来源")))):
                    result.setdefault((name,mins),[]).append((t,end,100-rem))
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        pass
    return result


def scan_claude(db, home, now):
    roots = [("claude", home/".claude/projects"),
             ("claude-second", home/"Library/Application Support/Claude-Second-Account/code/projects")]
    with db:
        for src, root in roots:
            if not root.is_dir():
                continue
            for path in root.rglob("*.jsonl"):
                try:
                    st = path.stat()
                    if st.st_mtime < now-HORIZON:
                        continue
                    key = digest(str(path))
                    if "subagents" in path.relative_to(root).parts and path.stem.startswith("agent-"):
                        # A child log is a different producer even when it shares the parent sessionId.
                        # Do not include agent descriptions, log filenames or request IDs in the report.
                        db.execute("INSERT OR IGNORE INTO branches VALUES(?,?)", (key, "分支 " + key[:5].upper()))
                    row = db.execute("SELECT dev,ino,offset FROM files WHERE k=?",(key,)).fetchone()
                    if row and (row[0],row[1]) == (st.st_dev,st.st_ino) and row[2] <= st.st_size:
                        offset = row[2]
                    else:
                        if row:
                            db.execute("DELETE FROM claude_usage WHERE file=?",(key,))
                        offset = 0
                    if offset == st.st_size:
                        continue
                    with path.open("rb") as f:
                        f.seek(offset)
                        while True:
                            line = f.readline()
                            if not line or not line.endswith(b"\n"):
                                break
                            offset = f.tell()
                            if b'"assistant"' not in line or b'"usage"' not in line:
                                continue
                            try:
                                o = json.loads(line)
                                if o.get("type") != "assistant":
                                    continue
                                msg = o.get("message") or {}
                                u = msg.get("usage") or {}
                                t, mid, sid = stamp(o.get("timestamp")),msg.get("id"),o.get("sessionId")
                                fields = [u.get(k,0) for k in ("input_tokens","cache_creation_input_tokens",
                                                               "cache_read_input_tokens","output_tokens")]
                                if (not t or not now-HORIZON <= t <= now+300 or not isinstance(mid,str)
                                        or not isinstance(sid,str) or not UUID.fullmatch(sid)
                                        or any(type(v) is not int or v < 0 for v in fields)):
                                    continue
                                label = compact_model(msg.get("model"))
                                if label:
                                    db.execute("INSERT OR IGNORE INTO claude_models VALUES(?,?)",
                                               ("c:"+digest(mid), label))
                                i,write,c,out = fields
                                db.execute("""INSERT INTO claude_usage VALUES(?,?,?,?,?,?,?,?)
                                    ON CONFLICT(k) DO UPDATE SET
                                    inp=MAX(inp,excluded.inp),cached=MAX(cached,excluded.cached),
                                    out=MAX(out,excluded.out),t=MIN(t,excluded.t),
                                    file=CASE WHEN excluded.file IN (SELECT file FROM branches)
                                              AND src=excluded.src THEN excluded.file ELSE file END""",
                                    ("c:"+digest(mid),key,src,digest(sid.lower()),t,i+write+c,c,out))
                            except (ValueError, TypeError, AttributeError):
                                continue
                    db.execute("INSERT OR REPLACE INTO files VALUES(?,?,?,?,?)",
                               (key,st.st_dev,st.st_ino,offset,json.dumps([None,None,False])))
                except OSError:
                    continue
        db.execute("DELETE FROM claude_usage WHERE t<?",(now-HORIZON,))
        db.execute("DELETE FROM branches WHERE NOT EXISTS (SELECT 1 FROM claude_usage WHERE claude_usage.file=branches.file)")
        db.execute("DELETE FROM claude_models WHERE NOT EXISTS (SELECT 1 FROM claude_usage WHERE k=claude_models.k)")


def seat_captions(path):
    """Optional local display labels. Never export the join key or infer a number from rank."""
    try:
        with path.open("rb") as f:
            data = f.read(262145)
        if len(data) > 262144:
            return {}
        doc = json.loads(data)
    except (OSError, ValueError, RecursionError):
        return {}
    seats = doc.get("席次") if isinstance(doc, dict) else None
    if not isinstance(seats, list):
        return {}
    def text(value, limit):
        return isinstance(value, str) and len(value) <= limit and re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_· -]*", value)
    digits = "〇一二三四五六七八九十"
    labels, conflicts = {}, set()
    for seat in seats:
        if not isinstance(seat, dict):
            continue
        sid = seat.get("席")
        if not isinstance(sid, str) or not re.fullmatch("[0-9a-f]{64}", sid):
            continue
        if sid in labels:
            conflicts.add(sid)
            continue
        name, group, number, topic = (seat.get(k) for k in ("原称", "组", "号", "短题"))
        if not (text(name, 32) and name and text(group, 24) and group and text(topic, 16)
                and type(number) is int and 1 <= number <= 99):
            continue
        numeral = digits[number] if number <= 10 else (
            (digits[number // 10] if number >= 20 else "") + "十" + (digits[number % 10] if number % 10 else ""))
        labels[sid] = (name, group + "·" + numeral + "号", topic)
    counts = Counter(label for _, label, _ in labels.values())
    return {sid: info for sid, info in labels.items() if sid not in conflicts and counts[info[1]] == 1}


def window(db, wid, start, names, now, src="codex", note="", models=None, captions=None):
    if start is None:
        return dict(id=wid,start=None,total=0,cached=0,rows=[],note="未记录可验证的上次重置时刻")
    if src == "codex":
        data = db.execute("""SELECT sid,SUM(inp),SUM(cached),SUM(out),NULL,MAX(t),NULL FROM (
                        SELECT sid,inp,cached,out,t FROM records
                        WHERE NOT EXISTS (SELECT 1 FROM usage u WHERE u.sid=records.sid)
                        UNION ALL
                        SELECT sid,inp,cached,out,t FROM usage
                        ) WHERE t>=? AND t<=? GROUP BY sid""", (start,now))
    else:
        data = db.execute("""SELECT sid,SUM(inp),SUM(cached),SUM(out),claude_models.label,MAX(t),branches.rowid
                             FROM claude_usage LEFT JOIN claude_models USING(k) LEFT JOIN branches USING(file)
                             WHERE src=? AND t>=? AND t<=? GROUP BY sid,claude_models.label,branches.rowid""", (src,start,now))
    sums, evidence = {}, {}
    identities = {}
    for sid, inp, cache, out, label, last, branch in data:
        name = ("分支 %02d" % branch) if branch else ({"claude":"Claude", "claude-second":"Claude 2"}.get(src)
                or names.get(sid, "匿名 " + sid[:6]))
        label, level = (models or {}).get(sid, (None, None)) if src == "codex" else (label, None)
        evidence.setdefault(name, []).append((label, level, last))
        if captions and src == "codex":
            identities.setdefault(name, set()).add(sid)
        v = sums.setdefault(name,[0,0,0])
        v[0] += inp-cache
        v[1] += cache
        v[2] += out
    total = sum(i+o for i,c,o in sums.values())
    cached = sum(c for i,c,o in sums.values())
    rows = [dict(name=n,tokens=i+o,share=(i+o)/total if total else 0,
                 cached=c,input=i,output=o, **model_summary(evidence[n],src=="codex")) for n,(i,c,o) in sums.items()]
    # Decorate only after aggregation. Same-name contributors keep the original row.
    if captions and src == "codex":
        for row in rows:
            keys = identities.get(row["name"], ())
            if len(keys) == 1:
                entry = captions.get(next(iter(keys)))
                if entry and entry[0] == row["name"]:
                    row["seat_title"], row["seat_topic"] = entry[1:]
    rows.sort(key=lambda r: (-r["tokens"], r["name"]))
    return dict(id=wid,start=int(start),total=total,cached=cached,rows=rows,note=note)


def collect(home=None, now=None):
    home = Path(home) if home else Path.home()
    now = time.time() if now is None else now
    directory = home / ".agent-pet"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    dbpath = directory / "token-tracker.sqlite3"
    lockpath = directory / "token-tracker.lock"
    fd = os.open(lockpath, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        # The descriptor stays open for the entire scan. Windows can lock
        # the first byte even when the lock file itself is still empty.
        if os.name == "nt":
            import msvcrt
            msvcrt.locking(fd, msvcrt.LK_LOCK, 1)
        else:
            import fcntl
            fcntl.flock(fd, fcntl.LOCK_EX)
        fd2 = os.open(dbpath, os.O_CREAT | os.O_RDWR, 0o600)
        os.close(fd2)
        os.chmod(dbpath, 0o600)
        with contextlib.closing(db_open(dbpath)) as db:
            scan(db, home, now)
            scan_claude(db, home, now)
            names = public_names(home)
            models = configured_models(home)
            for sid, name in db.execute("SELECT sid,name FROM nickfiles WHERE sid IS NOT NULL"):
                names.setdefault(sid,name)
            captions = seat_captions(directory / "账册席号.json")
            official = official_observations(home)
            def boundary(src, mins):
                obs = list(official.get((src,mins),[]))
                if src == "codex":
                    obs.extend(db.execute("SELECT t,end,used FROM observations WHERE mins=? AND t<=?",
                                          (mins,now)))
                return observed_start(sorted(obs),mins,now)
            sources = []
            for src,label in (("codex","Codex"),("claude","Claude"),("claude-second","Claude 2")):
                if src != "codex" and not db.execute("SELECT 1 FROM claude_usage WHERE src=? LIMIT 1",(src,)).fetchone():
                    continue
                short, week = boundary(src,300), boundary(src,10080)
                chosen = short or ((week[0], "主窗为周，" + week[1]) if week else None)
                def bound(wid, value):
                    return window(db,wid,value[0] if value else None,names,now,src,
                                  value[1] if value else "", models, captions)
                windows = [window(db,"24h",now-86400,names,now,src,models=models,captions=captions), bound("reset",chosen),
                           window(db,"1h",now-3600,names,now,src,models=models,captions=captions), bound("weekly",week)]
                # Only compare equal, non-overlapping periods covered by this local ledger.
                for w in windows:
                    if not w["start"]:
                        continue
                    prior = 2*w["start"] - now
                    if prior < now-HORIZON:
                        continue
                    prev = window(db,"previous",prior,names,w["start"]-0.000001,src,models=models)
                    if prev["total"] > 0:
                        w["previous"] = prev["total"]
                sources.append(dict(id=src,name=label,windows=windows,note=""))

    finally:
        os.close(fd)
    return dict(generated_at=int(now),sources=sources,note="")


def main():
    parser = argparse.ArgumentParser(description="离线统计本机 Codex token 账目")
    parser.parse_args()
    try:
        result = collect()
    except (OSError, sqlite3.Error, ValueError):
        result = dict(generated_at=int(time.time()),sources=[],note="本机用量索引暂不可用")
    print(json.dumps(result,ensure_ascii=False,separators=(",",":")))


if __name__ == "__main__":
    main()
