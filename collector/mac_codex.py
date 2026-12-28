"""Bind the running-state reader to local Codex writers. No file content leaves the reader."""
from collections import Counter, defaultdict
from contextlib import contextmanager
import os
from pathlib import Path
import re
import stat
import subprocess

from codex_frame import Bound, Frame
from running_codex import _Line


class _SessionID(_Line):
    """Use the same streaming lexer, with a separate allowlist for the header."""
    def _name(self, data, i):
        end = super()._name(data, i)
        if self.path == ['payload'] and len(self.stack) == 2:
            self.key = 'turn' if data.startswith(b'"id"', i) else ''
        elif self.key not in ('type', 'payload'):
            self.key = ''
        return end


def _header(file, key):
    line = _SessionID(0)
    _, complete = line.feed(file.readline(1 << 20), 0)
    return (complete and not line.bad and line.want == 'E' and line.got.get('type') == 'session_meta'
            and line.got.get('turn') == key and line.got.get('payload') == '' and '' not in line.got)


def _writers(paths):
    """Match by device and inode. Request only process and file metadata, never command arguments."""
    if not paths:
        return {}
    cmd = ['/usr/sbin/lsof', '-nP', '-a', '-c', 'codex', '-FpfaiD', '--']
    try:
        result = subprocess.run(cmd + list(paths), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                timeout=0.7, check=False)
        if result.returncode not in (0, 1):
            return {}
        found = defaultdict(set)
        pid = None
        fields = {}
        for line in result.stdout.splitlines() + [b'f']:
            field, value = line[:1], line[1:]
            if field in (b'p', b'f'):
                if pid and fields.get(b'a') in (b'w', b'u') and b'D' in fields and b'i' in fields:
                    found[int(fields[b'D'], 16), int(fields[b'i'])].add(pid)
                fields = {}
                if field == b'p':
                    pid = int(value)
            else:
                fields[field] = value
        return {key: next(iter(pids)) for key, pids in found.items() if len(pids) == 1}
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {}


def _identity(info):
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        raise ValueError("not a personal rollout")
    return info.st_dev, info.st_ino


@contextmanager
def _stream(path, identity, stamp=None):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb', buffering=0) as stream:
        if _identity(os.fstat(fd)) != identity:
            raise ValueError("changed rollout")
        yield stream
        info = path.lstat()
        if stamp and stamp[2:] != (info.st_size, info.st_mtime_ns, info.st_ctime_ns):
            raise OSError("rollout changed during read")
        if _identity(info) != identity:
            raise ValueError("replaced rollout")


class RunningFrame(Frame):
    def __init__(self, home, writers=_writers):
        self.root = (home / "sessions").absolute()
        self.writers = writers
        self.headers = set()
        self.index = {}
        self.attached = set()
        self.history = self.read_rows = None
        self.sources = {}
        super().__init__(lambda row: self.sources.get(row['id']))

    def bind(self, database, history, read_rows):
        self.read_rows, self.history = read_rows, history
        # Fail closed: an empty result, including database errors, binds no file.
        rows = read_rows(database, """
            SELECT min(id) AS id, rollout_path FROM threads
            WHERE rollout_path IS NOT NULL GROUP BY rollout_path HAVING count(*)=1""")
        self.index = {row['id']: row['rollout_path'] for row in rows}

    def effect(self, thread, previous, now, automatic):
        key = thread["id"]
        if key in self.attached:
            # A linked thread can be a personal conversation, but a parent assignment
            # is not a user turn. Resolve the actual input on this exact round.
            pair = self.readings.get(key)
            if not pair or not pair[1].turn_id or not self.read_rows(self.history, """
                    SELECT 1 FROM thread_items WHERE thread_id=? AND turn_id=?
                    AND item_type='userMessage' LIMIT 1""", (key, pair[1].turn_id)):
                self.guards.pop(key, None)
                return None
        return super().effect(thread, previous, now, automatic)

    def read(self, threads, latest, now):
        self.sources = {}
        # Suppress aliases, links and unbound sources before opening anything.
        self.attached = {t['id'] for t in threads if t.get('attached_thread_parent_id')
                         or t.get('thread_source') == 'agent_created_thread'}
        counts = Counter(t.get('rollout_path') for t in threads)
        allowed = {}
        for t in threads:
            raw, key = t.get('rollout_path'), t['id']
            # A missing index (including a failed lookup) does not establish ordering.
            row = latest.get(key)
            if not row or not row.get('turn_id') or not raw or self.index.get(key) != raw or counts[raw] != 1:
                continue
            if t.get('thread_source') not in ('user', 'agent_created_thread'):
                continue
            path = Path(raw)
            if (not isinstance(key, str) or not re.fullmatch(r'[a-zA-Z0-9_-]{1,128}', key)
                    or '..' in path.parts or not path.is_relative_to(self.root) or not path.name.startswith('rollout-')
                    or not path.name.endswith('.jsonl')
                    or not re.search(r'(?<![a-zA-Z0-9])' + re.escape(key) + r'(?![a-zA-Z0-9])', path.name)):
                continue
            try:
                if path.resolve(strict=True) == path:
                    allowed[path] = key, _identity(path.lstat())
            except (OSError, ValueError, RuntimeError):
                continue
        writers = self.writers(allowed)
        valid = set()
        for path, (key, identity) in allowed.items():
            pid = writers.get(identity)
            if not pid:
                continue
            generation = (*identity, pid)
            try:
                info = path.lstat()
            except OSError:
                continue
            stamp = (key, generation, info.st_size, info.st_mtime_ns, info.st_ctime_ns)
            if stamp not in self.headers:
                try:
                    with _stream(path, identity, stamp) as stream:
                        if not _header(stream, key):
                            continue
                except (OSError, ValueError, OverflowError):
                    continue
            valid.add(stamp)
            self.sources[key] = Bound(generation, lambda p=path, i=identity, s=stamp: _stream(p, i, s), True, False, True)
        self.headers = valid
        super().read(threads, latest, now)
