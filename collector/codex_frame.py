"""Join verified Codex turn readings to a display snapshot without adding any transcript consumers."""
from collections import deque
from time import monotonic
from typing import NamedTuple

import live_evidence
import running_codex


class Bound(NamedTuple):
    generation: object  # fresh opaque key when the verified thread, file or process changes
    open_stream: object  # context manager factory supplied by the caller
    direct: bool = False
    executor: bool = False
    alive: bool = False


def millis(seconds):
    return seconds * 1000 if type(seconds) is int and seconds > 0 else None


def index(row):
    if not row or not row.get('turn_id'):
        return None
    return running_codex.IndexTurn(row['turn_id'], row['status'], millis(row['started_at']),
                                   millis(row['completed_at']), row['rollout_ordinal'])


class Frame:
    """No file discovery. The caller owns scope, file identity, liveness and direct-origin evidence."""
    def __init__(self, verified, per_source=1 << 20, per_frame=8 << 20, slice_seconds=0.125):
        self.verified = verified
        self.per_source, self.per_frame = per_source, per_frame
        self.cursors = {}
        self.offset = 0
        self.guards = {}  # negative evidence only, never infer a new running task
        self.slice_seconds = slice_seconds
        self.readings = {}

    def read(self, threads, latest, now):
        self.readings = {}
        self.executors = set()
        self.bindings = {}
        self.bytes_read = self.passes = 0
        candidates = []
        for thread in threads:
            binding = self.verified(thread)
            if binding is not None:
                if binding.executor:
                    self.executors.add(thread['id'])
                else:
                    self.bindings[thread['id']] = binding
                    candidates.append((thread['id'], binding))
        active = {k for k, _ in candidates}
        self.cursors = {k: value for k, value in self.cursors.items() if k in active}
        self.guards = {k: v for k,v in self.guards.items()
                       if k in active and v[0] == self.bindings[k].generation}
        count = len(candidates)
        if not count:
            return
        left = self.per_frame
        first = self.offset % count
        deadline = monotonic() + self.slice_seconds
        queue = deque((first+n) % count for n in range(count))
        while queue:
            limit = min(left, self.per_source)
            if limit < running_codex.MIN_LIMIT:
                break
            if self.passes and monotonic() >= deadline:
                break
            slot = queue.popleft()
            self.offset = (slot+1) % count
            key,b = candidates[slot]
            self.passes += 1
            try:
                with b.open_stream() as stream:
                    r = running_codex.resolve(stream, (key,b.generation), index(latest.get(key)),
                                             self.cursors.get(key), now_ms=now, limit=limit)
            except (OSError, ValueError, OverflowError):
                self.cursors.pop(key, None)
                left -= limit
                continue
            left -= r.read_bytes
            self.bytes_read += r.read_bytes
            if r.read_bytes and r.reason in ("scanning", "new_tail"):
                queue.append(slot)
            if r.restarted or r.reason == "source_changed":
                self.guards.pop(key, None)
                self.readings.pop(key, None)
            self.cursors[key] = r.cursor
            self.readings[key] = (b,r)

    def effect(self, thread, previous, now, automatic):
        if thread['id'] in self.executors:
            return 'internal'
        key = thread['id']
        pair = self.readings.get(key)
        binding = self.bindings.get(key)
        if binding is None:
            return None
        guard = self.guards.get(key)
        # A confirmed session header is independent of how far the turn scan has advanced.
        if pair and pair[1].delegated is True:
            self.guards[key] = (binding.generation, 'internal', None, None)
            return 'internal'
        if guard and guard[1] == 'internal':
            return 'internal'
        old = index(previous)
        previous_turn = (old.turn_id, old.started_ms) if old else None
        if guard and guard[2] != previous_turn:
            self.guards.pop(key, None)
            guard = None
        if not pair or pair[1].reason in ('scanning','new_tail','partial_tail'):
            if not guard:
                return None
            if guard[1] == 'waiting':
                # Don't relight an unresolved wait via stale inProgress. Use the original timestamp.
                if binding.alive and binding.direct and not automatic and 0 <= now-guard[3] <= 7*86400000:
                    return 'waiting'
                return 'paused'
            return guard[1]
        result = self._current(pair, thread, old, now, automatic)
        if result in ('internal','ended','paused','waiting'):
            self.guards[key] = (binding.generation,result,previous_turn,pair[1].last_active_ms)
        elif result == 'running':
            self.guards.pop(key,None)
        elif guard:
            return 'paused'
        return result

    def evidence_time(self, key):
        if key in self.guards:
            return self.guards[key][3]
        return self.readings[key][1].last_active_ms

    @staticmethod
    def _current(pair, thread, old, now, automatic):
        b,r = pair
        if not b.direct or automatic or r.delegated is not False:
            return None
        if not r.turn_id or r.last_active_ms is None or not 0 < r.last_active_ms <= now:
            return None
        if r.started_ms is not None and not 0 < r.started_ms <= now:
            return None
        if old and old.turn_id != r.turn_id:
            # The history table only resolves seconds. A new open turn must be demonstrably later.
            last = old.completed_ms or old.started_ms
            if not last or not r.started_ms or r.started_ms // 1000 <= last // 1000:
                return None
        if r.held == 'terminal':
            return 'ended'
        if r.held == 'waiting':
            return 'waiting' if b.alive and now-r.last_active_ms <= 7*86400000 else 'paused'
        if r.reason == 'after_wait':
            return 'paused'
        if r.held == 'working' and b.alive and live_evidence.codex_running(
                now, r.started_ms, thread['updated_ms'], r.last_active_ms):
            return 'running'
        # A capped scan, an old unconfirmed start and keyless activity do not disprove a live index.
        return None
