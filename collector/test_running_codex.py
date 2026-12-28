"""running_codex 的合成测试。输入全部在这里现造，不接真实文件，不联网。

    python3 -B test_running_codex.py
"""

import ast
import datetime
import inspect
import io
import json
import random
import tracemalloc
import unittest
from unittest import mock

import running_codex
from running_codex import (CHUNK, DEFAULT_LIMIT, LONE_MS, MAX_TURNS, MIN_LIMIT, SKEW_MS, STALE_MS, WINDOW,
                           IndexTurn, resolve)

T0 = 1_767_323_045_000                     # 2026-01-02T03:04:05Z
SEC, MIN = 1_000, 60_000
KEY = 'source-1'
MIB = 1 << 20


class Watched(io.BytesIO):
    """记下每次读了哪一段。只许 read / seek / tell，别的读写一律报错。"""

    def __init__(self, data=b''):
        super().__init__(data)
        self.spans = []

    @property
    def total(self):
        return sum(b - a for a, b in self.spans)

    def read(self, size=-1):
        at = self.tell()
        data = super().read(size)
        self.spans.append((at, at + len(data)))
        return data

    def _no(self, *_args, **_more):
        raise AssertionError('不该用这个方法')

    readline = readlines = readinto = read1 = readinto1 = write = writelines = truncate = close = _no
    __iter__ = __next__ = _no


def stamp(ms):
    moment = datetime.datetime(1970, 1, 1) + datetime.timedelta(milliseconds=ms)
    return moment.strftime('%Y-%m-%dT%H:%M:%S.') + '%03dZ' % (ms % 1000)


def line(record):
    return json.dumps(record, ensure_ascii=False, separators=(',', ':')).encode('utf-8') + b'\n'


def event(kind, turn=None, at=0, **more):
    """一条 event_msg，at 是距 T0 的毫秒。"""
    payload = {'type': kind}
    if turn is not None:
        payload['turn_id'] = turn
    payload.update(more)
    return line({'timestamp': stamp(T0 + at), 'type': 'event_msg', 'payload': payload})


def begin(turn, at=0):
    return event('task_started', turn, at, model_context_window=1000)


def finish(turn, at=0):
    return event('task_complete', turn, at, last_agent_message='写完了')


def chat(size=40, at=0):
    return line({'timestamp': stamp(T0 + at), 'type': 'response_item',
                 'payload': {'type': 'message', 'role': 'user', 'content': [{'type': 'text', 'text': '字' * size}]}})


def meta(source='vscode', **more):
    return line({'timestamp': stamp(T0), 'type': 'session_meta',
                 'payload': dict({'id': 'self', 'source': source, 'base_instructions': '说明' * 60}, **more)})


HEAD = meta()


def settle(data, index=None, cursor=None, now=MIN, limit=None, binding=KEY):
    """一直读到有结论。顺带核对：每次读量如实、不超上限、没读完只报未知、游标存成 JSON 再取回也能续。"""
    stream = data if isinstance(data, Watched) else Watched(data)
    for _ in range(100_000):
        before = stream.total
        reading = resolve(stream, binding, index, cursor, now_ms=T0 + now, limit=limit)
        if reading.read_bytes != stream.total - before or reading.read_bytes > (limit or DEFAULT_LIMIT):
            raise AssertionError('读量不对：%r' % reading.read_bytes)
        if reading.reason not in ('scanning', 'new_tail'):
            return reading
        if reading.state != 'unknown' or reading.turn_id is not None:
            raise AssertionError('没读完就下了结论')
        cursor = json.loads(json.dumps(reading.cursor))
    raise AssertionError('一直没有结论')


class Case(unittest.TestCase):
    maxDiff = None

    def enterPatch(self, owner, name, value):
        patch = mock.patch.object(owner, name, value)
        patch.start()
        self.addCleanup(patch.stop)

    def check(self, reading, state, reason, turn=None, **facts):
        self.assertEqual((reading.state, reading.held, reading.reason, reading.turn_id),
                         (state, state, reason, turn))
        for name, value in facts.items():
            self.assertEqual(getattr(reading, name), value, name)


class States(Case):
    """一轮自己的开始、结束、等待、恢复。"""

    def test_started(self):
        self.check(settle(HEAD + begin('a', SEC)), 'working', 'running', 'a',
                   started_ms=T0 + SEC, ended_ms=None, last_active_ms=T0 + SEC, binding=KEY, restarted=False)

    def test_activity(self):
        data = HEAD + begin('a', SEC) + event('item_completed', 'a', 9 * SEC) + event('token_count', None, 20 * SEC)
        self.check(settle(data), 'working', 'running', 'a', started_ms=T0 + SEC, last_active_ms=T0 + 9 * SEC)

    def test_ends(self):
        for kind, reason in (('task_complete', 'complete'), ('turn_aborted', 'aborted')):
            data = HEAD + begin('a', SEC) + chat() + event(kind, 'a', 5 * SEC)
            self.check(settle(data), 'terminal', reason, 'a',
                       started_ms=T0 + SEC, ended_ms=T0 + 5 * SEC, last_active_ms=T0 + 5 * SEC)

    def test_end_without_time(self):
        data = HEAD + begin('a', SEC) + line({'type': 'event_msg', 'payload': {'type': 'task_complete', 'turn_id': 'a'}})
        self.check(settle(data), 'terminal', 'complete', 'a', ended_ms=None, last_active_ms=T0 + SEC)

    def test_first_end_counts(self):
        data = HEAD + begin('a') + finish('a', 5 * SEC) + event('turn_aborted', 'a', 7 * SEC)
        self.check(settle(data), 'terminal', 'complete', 'a', ended_ms=T0 + 5 * SEC)

    def test_waiting(self):
        self.check(settle(HEAD + begin('a') + event('task_waiting', 'a', SEC) + event('task_resumed', 'a', 2 * SEC)),
                   'working', 'running', 'a')
        for kind in ('task_waiting', 'turn_waiting', 'exec_approval_request', 'apply_patch_approval_request',
                     'request_user_input', 'request_permissions', 'elicitation_request'):
            data = HEAD + begin('a') + event(kind, 'a', 5 * SEC)
            self.check(settle(data + chat(at=6 * SEC)), 'waiting', 'waiting', 'a', last_active_ms=T0 + 5 * SEC)
            self.check(settle(data + event('turn_resumed', 'a', 9 * SEC)), 'working', 'running', 'a')
            self.check(settle(data + event('item_completed', 'a', 9 * SEC)), 'unknown', 'after_wait', 'a')
            self.check(settle(data + finish('a', 9 * SEC)), 'terminal', 'complete', 'a')

    def test_waiting_again(self):
        data = (HEAD + begin('a') + event('turn_waiting', 'a', SEC) + event('turn_resumed', 'a', 2 * SEC)
                + event('item_completed', 'a', 3 * SEC))
        self.check(settle(data), 'working', 'running', 'a')
        self.check(settle(data + event('turn_waiting', 'a', 4 * SEC)), 'waiting', 'waiting', 'a')

    def test_started_again(self):
        """同一轮又写了一次开始：以最后一次为准，之前的等待和活动不再算。"""
        data = HEAD + begin('a') + event('item_completed', 'a', 9 * SEC) + event('turn_waiting', 'a', 9 * SEC) + begin('a', 5 * SEC)
        self.check(settle(data), 'working', 'running', 'a', started_ms=T0 + 5 * SEC, last_active_ms=T0 + 5 * SEC)

    def test_time_formats(self):
        """UTC 的各种合法写法都认，毫秒以下舍去；别的写法不认。"""
        for text, ms in (('2026-01-02T03:04:05Z', T0), ('2026-01-02T03:04:05.5Z', T0 + 500), ('2026-01-02T03:04:05.07Z', T0 + 70),
                         ('2026-01-02T03:04:05.123999Z', T0 + 123), ('2026-01-02T03:04:05.123456789+00:00', T0 + 123),
                         ('2024-02-29T23:59:59.999Z', 1_709_251_199_999), ('1970-01-01T00:00:00.001Z', 1)):
            data = HEAD + line({'timestamp': text, 'type': 'event_msg', 'payload': {'type': 'task_complete', 'turn_id': 'a'}})
            self.check(settle(data), 'terminal', 'complete', 'a', ended_ms=ms)
        for text in ('2026-01-02T03:04:05', '2026-01-02T03:04:05+0000', '2026-01-02T03:04:05-00:00', '2026-01-02T03:04:05,5Z', '2026-1-2T03:04:05Z',
                     '2025-02-29T03:04:05Z', '2026-01-02T24:00:00Z', '2026-01-02T03:04:60Z', ' 2026-01-02T03:04:05Z', '1767323045000', T0, None):
            data = HEAD + line({'timestamp': text, 'type': 'event_msg', 'payload': {'type': 'task_complete', 'turn_id': 'a'}})
            self.check(settle(data), 'terminal', 'complete', 'a', ended_ms=None)
            self.check(settle(data.replace(b'complete', b'started')), 'unknown', 'gap')

    def test_nothing(self):
        self.check(settle(b''), 'unknown', 'no_evidence')
        self.check(settle(HEAD), 'unknown', 'no_evidence')
        self.check(settle(HEAD + chat() * 30 + event('token_count', None, SEC)), 'unknown', 'no_evidence')

    def test_start_missing(self):
        self.check(settle(HEAD + event('item_completed', 'a', SEC)), 'unknown', 'start_missing', 'a', started_ms=None)
        self.check(settle(HEAD + finish('a', SEC)), 'terminal', 'complete', 'a', started_ms=None)

    def test_unchanged(self):
        data = HEAD + begin('a')
        first = settle(data)
        again = settle(data, cursor=first.cursor)
        self.assertEqual((again.state, again.held, again.reason, again.turn_id), ('unchanged', 'working', 'running', 'a'))
        self.assertEqual(again.started_ms, T0)
        more = settle(data + chat(), cursor=again.cursor)
        self.assertEqual((more.state, more.held), ('unchanged', 'working'))
        moved = settle(data + chat() + event('item_completed', 'a', 3 * SEC), cursor=more.cursor)
        self.check(moved, 'working', 'running', 'a', last_active_ms=T0 + 3 * SEC)
        late = settle(data, cursor=first.cursor, now=LONE_MS + 1)
        self.check(late, 'unknown', 'stale', 'a')
        still = settle(data, cursor=late.cursor, now=LONE_MS + 9)
        self.assertEqual((still.state, still.held, still.reason), ('unchanged', 'unknown', 'stale'))


class Rounds(Case):
    """新旧两轮、过旧的索引，不跨轮借证。"""

    OLD = begin('a', 0) + event('item_completed', 'a', SEC)

    def test_new_round_wins(self):
        data = HEAD + self.OLD + chat() + begin('b', 10 * SEC)
        for index in (None,
                      IndexTurn('a', 'interrupted', T0, T0 + 4 * SEC, 3),
                      IndexTurn('a', 'interrupted', T0, None),
                      IndexTurn('a', 'inProgress', T0, None),
                      IndexTurn('gone', 'interrupted', T0 - MIN, T0 - SEC),
                      {'turn_id': 'a', 'status': 'completed', 'started_ms': T0, 'completed_ms': T0 + 20 * SEC},
                      {'turn_id': None}):
            self.check(settle(data, index), 'working', 'running', 'b', started_ms=T0 + 10 * SEC)

    def test_late_old_end(self):
        data = HEAD + self.OLD + begin('b', 10 * SEC)
        for kind in ('task_complete', 'turn_aborted'):
            old = event(kind, 'a', 20 * SEC)
            self.check(settle(data + old), 'working', 'running', 'b', ended_ms=None, last_active_ms=T0 + 10 * SEC)
            self.check(settle(data + old + event('turn_aborted', 'b', 30 * SEC)), 'terminal', 'aborted', 'b')
            self.check(settle(data + finish('b', 30 * SEC) + old), 'terminal', 'complete', 'b', ended_ms=T0 + 30 * SEC)
            self.check(settle(data + event('turn_waiting', 'b', 12 * SEC) + old), 'waiting', 'waiting', 'b')

    def test_old_waiting_is_not_ours(self):
        data = HEAD + self.OLD + begin('b', 10 * SEC)
        self.check(settle(data + event('turn_waiting', 'a', 20 * SEC)), 'working', 'running', 'b')
        waiting = data + event('turn_waiting', 'b', 20 * SEC)
        self.check(settle(waiting + event('turn_resumed', 'a', 21 * SEC)), 'waiting', 'waiting', 'b')

    def test_old_activity_does_not_keep_new_alive(self):
        data = HEAD + self.OLD + begin('b', 10 * SEC) + event('item_completed', 'a', LONE_MS)
        self.check(settle(data, now=LONE_MS + 11 * SEC), 'unknown', 'stale', 'b', last_active_ms=T0 + 10 * SEC)

    def test_index_alone_lights_nothing(self):
        busy = IndexTurn('z', 'inProgress', T0, None, 7)
        for data in (b'', HEAD, HEAD + chat() * 50, HEAD + event('token_count', None, SEC)):
            first = settle(data, busy)
            self.check(first, 'unknown', 'no_evidence')
            self.check(settle(data + chat() + chat(at=9 * SEC) * 40, busy, None), 'unknown', 'no_evidence')

    def test_index_says_ended(self):
        data = HEAD + begin('a', SEC) + event('item_completed', 'a', 5 * SEC)
        self.check(settle(data, IndexTurn('a', 'inProgress', T0 + SEC)), 'working', 'running', 'a')
        for status in ('completed', 'interrupted', 'Failed', None):
            self.check(settle(data, IndexTurn('a', status, T0 + SEC, T0 + 6 * SEC)), 'terminal', 'index_ended', 'a',
                       ended_ms=T0 + 6 * SEC, last_active_ms=T0 + 5 * SEC)
            self.check(settle(data, IndexTurn('a', status, T0 + SEC, T0 + 4 * SEC)), 'unknown', 'conflict', 'a')
        self.check(settle(data, IndexTurn('a', 'interrupted', T0 + SEC)), 'unknown', 'conflict', 'a')
        self.check(settle(data, IndexTurn('a', 'completed', T0 + SEC, T0 + 9 * MIN)), 'unknown', 'future_time', 'a')

    def test_index_is_newer(self):
        ahead = IndexTurn('b', 'inProgress', T0 + 30 * SEC)
        self.check(settle(HEAD + begin('a', SEC), ahead), 'unknown', 'index_newer', 'a')
        self.check(settle(HEAD + begin('a', SEC) + finish('a', 9 * SEC), ahead), 'unknown', 'index_newer', 'a')
        self.check(settle(HEAD + finish('a', 9 * SEC), ahead), 'unknown', 'index_newer', 'a')

    def test_index_order_unclear(self):
        for index in (IndexTurn('b', 'inProgress'), IndexTurn('b', 'interrupted', T0 + SEC),
                      IndexTurn('b', 'completed', None, T0 + 2 * SEC)):
            self.check(settle(HEAD + begin('a', SEC), index), 'unknown', 'conflict', 'a')
        self.check(settle(HEAD + finish('a', 9 * SEC), IndexTurn('b', 'x', T0)), 'unknown', 'conflict', 'a')
        self.check(settle(HEAD + finish('a', 9 * SEC), IndexTurn('b', 'x', T0, T0 + SEC)), 'terminal', 'complete', 'a')
        self.check(settle(HEAD + begin('a', SEC), IndexTurn('b', 'x', None, T0)), 'working', 'running', 'a')

    def test_index_known_by_place(self):
        data = HEAD + begin('b', SEC) + begin('a', 2 * SEC)
        self.check(settle(data, IndexTurn('b', 'interrupted')), 'working', 'running', 'a')

    def test_ordinal_is_only_a_hint(self):
        """首个 ordinal 不为零、偏移错入行中、指向不存在的行，结果都一样。"""
        rows, number = [], 4182
        for item in (HEAD, self.OLD, chat(), begin('b', 10 * SEC), chat(900), event('item_completed', 'b', 15 * SEC)):
            for piece in item.splitlines():
                rows.append(line(dict({'ordinal': number}, **json.loads(piece))))
                number += 1
        data = b''.join(rows)
        want = settle(data)
        self.check(want, 'working', 'running', 'b', last_active_ms=T0 + 15 * SEC)
        for ordinal in (None, 0, 1, 7, len(HEAD), len(HEAD) + 13, len(data) - 1, len(data), 10 ** 12, -5, 4182, 4190):
            got = settle(data, IndexTurn('a', 'interrupted', T0, T0 + 2 * SEC, ordinal))
            self.assertEqual(got[:13], want[:13], ordinal)


class Doubt(Case):
    """说不准的只给未知。"""

    def test_stale(self):
        lone = HEAD + begin('a')
        self.check(settle(lone, now=LONE_MS), 'working', 'running', 'a')
        self.check(settle(lone, now=LONE_MS + 1), 'unknown', 'stale', 'a', started_ms=T0, last_active_ms=T0)
        alive = lone + event('item_completed', 'a', 5 * SEC)
        self.check(settle(alive, now=LONE_MS + 1), 'working', 'running', 'a')
        self.check(settle(alive, now=STALE_MS + 5 * SEC), 'working', 'running', 'a')
        self.check(settle(alive, now=STALE_MS + 5 * SEC + 1), 'unknown', 'stale', 'a')

    def test_growth_alone_is_no_evidence(self):
        """没有同轮键的行再多、再新，也不算这一轮的活动。"""
        data = HEAD + begin('a')
        reading = settle(data)
        for now in range(LONE_MS // 3, LONE_MS * 2, LONE_MS // 3):
            data += chat(300, now) + event('token_count', None, now)
            reading = settle(data, cursor=reading.cursor, now=now)
            self.assertEqual((reading.held, reading.last_active_ms), ('working' if now <= LONE_MS else 'unknown', T0))

    def test_future(self):
        data = HEAD + begin('a', SEC)
        self.check(settle(data, now=SEC - SKEW_MS), 'working', 'running', 'a')
        self.check(settle(data, now=SEC - SKEW_MS - 1), 'unknown', 'future_time', 'a')
        ahead = data + event('item_completed', 'a', 30 * MIN) + event('item_completed', 'a', 2 * SEC)
        early = settle(ahead)                  # 中间夹一条未来时间也不放过
        self.check(early, 'unknown', 'future_time', 'a')
        self.check(settle(ahead, cursor=early.cursor, now=30 * MIN), 'working', 'running', 'a', last_active_ms=T0 + 2 * SEC)
        self.check(settle(data + finish('a', 30 * MIN)), 'unknown', 'future_time', 'a')

    def test_conflict(self):
        for data in (begin('a') + finish('a', 2 * SEC) + begin('a', 3 * SEC),        # 结束之后又开始
                     begin('a', 30 * SEC) + begin('b', 10 * SEC),                    # 先后与时间相反
                     begin('b', 10 * SEC) + event('item_completed', 'c', 11 * SEC),  # 另有一轮在动
                     event('item_completed', 'a', SEC) + finish('b', 2 * SEC),
                     begin('a', 30 * SEC) + finish('a', 10 * SEC)):                  # 结束早于开始
            reading = settle(HEAD + data)
            self.assertEqual((reading.state, reading.reason), ('unknown', 'conflict'), data)

    def test_no_conflict(self):
        old = IndexTurn('c', 'interrupted', T0, T0 + SEC)
        for data, index in ((begin('a', 14 * SEC) + begin('b', 10 * SEC), None),     # 容差之内
                            (event('item_completed', 'c') + begin('b', SEC), None),
                            (begin('b', 10 * SEC) + event('item_completed', 'c', 11 * SEC), old),
                            (begin('b', 10 * SEC) + event('item_completed', 'c', SEC) + finish('c', 9 * SEC), None)):
            self.check(settle(HEAD + data, index), 'working', 'running', 'b')

    BROKEN = (b'{"timestamp":"2026-01-02T03:05:00.000Z","type":"event_msg","payload":{"type":"task_comp\n',
              b'{"type":"event_msg","payload":{"type":"task_started","turn_id":"n"}}\n',                 # 没有时间
              b'{"timestamp":"2026-02-30T03:05:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"n"}}\n',
              b'{"timestamp":"2026-01-02 03:05:00","type":"event_msg","payload":{"type":"task_started","turn_id":"n"}}\n',
              b'{"timestamp":"2026-01-02T03:05:00+08:00","type":"event_msg","payload":{"type":"turn_waiting","turn_id":"n"}}\n',
              event('task_started', None, SEC), event('task_complete', None, SEC), event('turn_aborted', '', SEC),
              event('task_complete', 'has space', SEC), event('task_complete', 7, SEC), event('turn_aborted', 'x' * 129, SEC),
              line({'timestamp': stamp(T0), 'type': 'event_msg'}), line({'timestamp': stamp(T0), 'type': 'event_msg', 'payload': []}),
              line({'timestamp': stamp(T0), 'type': 'event_msg', 'payload': {'turn_id': 'a'}}),
              line({'timestamp': stamp(T0), 'type': 'event_msg', 'payload': {'type': None, 'turn_id': 'a'}}),
              b'[]\n', b'7\n', b'"x"\n', b'{"a":1}}\n', b'{"a":1}{"b":2}\n', b'\x00\x00\x00\n', b'\xff\xfe{}\n', b'{"a":"\x01"}\n',
              b'{"a":' * 300 + b'1' + b'}' * 300 + b'\n')

    def test_broken_line_after_evidence(self):
        for bad in self.BROKEN:
            data = HEAD + begin('a', SEC)
            self.check(settle(data + bad), 'unknown', 'gap', 'a')
            self.check(settle(data + bad + event('item_completed', 'a', 9 * SEC)), 'working', 'running', 'a')
            self.check(settle(data + finish('a', 2 * SEC) + bad), 'unknown', 'gap', 'a')
            self.check(settle(data + bad + finish('a', 2 * SEC)), 'terminal', 'complete', 'a')
            self.check(settle(HEAD + bad + begin('a', SEC)), 'working', 'running', 'a')
            self.check(settle(HEAD + bad), 'unknown', 'gap')

    def test_harmless_lines(self):
        for good in (b'\n', b' \t\r\n', b'{}\n', chat(), line({'type': 'compacted'}), line({'type': 5, 'payload': {'type': 'task_complete'}}),
                     event('token_count', None, SEC), event('agent_message', 7, SEC), event('agent_message', 'has space', SEC),
                     b'{"type":"turn_context","payload":{"turn_id":"n","type":"task_started"}}\n', meta('exec'),
                     b'{"a":' * 200 + b'1' + b'}' * 200 + b'\n'):
            self.check(settle(HEAD + begin('a', SEC) + good), 'working', 'running', 'a')
            self.check(settle(HEAD + begin('a', SEC) + finish('a', 2 * SEC) + good), 'terminal', 'complete', 'a')


class Disguise(Case):
    """看着像事件、其实不是的，不得命中。"""

    BASE = HEAD + begin('a', SEC)

    def test_inside_text(self):
        fake = finish('a', 2 * SEC).decode().strip()
        for text in (fake, '\n' + fake + '\n', '"}}\n' + fake, '\\' + fake, '\\"' + fake, fake * 40, '\u2028' + fake):
            for data in (event('agent_message', None, SEC, message=text), event('agent_message', 'a', SEC, message=text),
                         line({'timestamp': stamp(T0), 'type': 'response_item', 'payload': {'type': 'message', 'content': text}}),
                         line({'timestamp': stamp(T0), 'type': 'event_msg', 'payload': {text: 1, 'type': 'note'}}),
                         line({text: text, 'type': 'other'})):
                for ascii_only in (False, True):
                    row = line(json.loads(data)) if not ascii_only else json.dumps(json.loads(data)).encode() + b'\n'
                    reading = settle(self.BASE + row)
                    self.assertNotEqual(reading.state, 'terminal')
                    self.assertIn(reading.reason, ('running', 'gap'))

    def test_nested(self):
        inner = {'type': 'task_complete', 'turn_id': 'a'}
        whole = {'timestamp': stamp(T0 + SEC), 'type': 'event_msg', 'payload': inner}
        for record in ({'type': 'event_msg', 'payload': {'type': 'note', 'item': inner, 'items': [inner, whole]}},
                       {'type': 'event_msg', 'payload': {'item': inner, 'type': 'note', 'payload': inner}},
                       {'type': 'event_msg', 'payload': {'source': inner, 'type': 'note'}},
                       {'type': 'response_item', 'payload': inner}, {'type': 'response_item', 'payload': whole},
                       {'type': 'other', 'items': [whole], 'item': whole, 'msg': inner},
                       {'payload': inner}, {'type': None, 'payload': inner}, {'type': ['event_msg'], 'payload': inner},
                       {'item': {'type': 'event_msg'}, 'payload': inner}):
            record = dict({'timestamp': stamp(T0 + SEC)}, **record)
            self.check(settle(self.BASE + line(record)), 'working', 'running', 'a')
        for record in ({'type': 'event_msg', 'payload': [inner]}, {'type': 'event_msg', 'msg': inner},
                       {'type': 'event_msg', 'payload': {'payload': inner}}, dict(inner, type='event_msg')):
            self.check(settle(self.BASE + line(record)), 'unknown', 'gap', 'a')

    def test_any_field_order(self):
        """次序打乱照样认得出真的，也不会把别的认成真的。"""
        when, kind, key = '"timestamp":"%s"' % stamp(T0 + 5 * SEC), '"type":"task_complete"', '"turn_id":"a"'
        for payload in ((kind, '"x":{"type":"n","turn_id":"n"}', key), (key, '"x":[{"type":"n"}]', kind), ('"z":"q"', key, kind)):
            body = '"payload":{%s}' % ','.join(payload)
            for top, hit in (('"type":"event_msg"', True), ('"type":"response_item"', False)):
                for order in ((when, top, body), (body, when, top), (top, body, when), (body, top, when)):
                    reading = settle(self.BASE + ('{%s}\n' % ' , '.join(order)).encode())
                    self.assertEqual(reading.state, 'terminal' if hit else 'working')

    def test_escaped(self):
        """换了写法的字段不当真，也不当没看见。"""
        real = finish('a', 5 * SEC).decode()
        for old, new in (('"task_complete"', '"task\\u005fcomplete"'), ('"payload"', '"payl\\u006fad"'), ('"type":"task', '"t\\u0079pe":"task'),
                         ('"turn_id":"a"', '"turn_id":"\\u0061"'), ('"turn_id"', '"turn\\u005Fid"'), ('"event_msg"', '"event\\u005fmsg"'),
                         ('"type":"event', '"typ\\u0065":"event')):
            self.assertEqual(real.count(old), 1)
            self.check(settle(self.BASE + real.replace(old, new).encode()), 'unknown', 'gap', 'a')

    def test_repeated(self):
        when = '"timestamp":"%s"' % stamp(T0 + 5 * SEC)
        done, note = '{"type":"task_complete","turn_id":"a"}', '{"type":"note","turn_id":"a"}'
        for body in ('"type":"event_msg","type":"other","payload":' + done, '"type":"other","type":"event_msg","payload":' + done,
                     '"type":"event_msg","payload":%s,"payload":%s' % (done, note), '"type":"event_msg","payload":%s,"payload":%s' % (note, done),
                     '"type":"event_msg","payload":%s,"payload":{}' % done, '"type":"event_msg","payload":{},"payload":%s' % done,
                     '"type":"event_msg","payload":null,"payload":%s' % done, '"type":"event_msg","payload":%s,"payload":[]' % done,
                     '"type":"event_msg","payload":{"type":"task_complete","turn_id":"a","t\\u0079pe":"note"}',
                     '"type":"event_msg","payload":{"type":"note","type":"task_complete","turn_id":"a"}',
                     '"type":"event_msg","payload":{"type":"task_complete","turn_id":"b","turn_id":"a"}',
                     '"type":"event_msg","payload":{"type":"task_complete","turn_id":null,"turn_id":"a"}'):
            self.check(settle(self.BASE + ('{%s,%s}\n' % (when, body)).encode()), 'unknown', 'gap', 'a')

    def test_plain_library_only(self):
        """只用标准库里的纯计算模块，不碰文件、网络、进程，也不动态执行。"""
        tree = ast.parse(inspect.getsource(running_codex))
        used = {name.name for node in ast.walk(tree) if isinstance(node, ast.Import) for name in node.names}
        used |= {node.module for node in ast.walk(tree) if isinstance(node, ast.ImportFrom)}
        self.assertEqual(used, {'copy', 'datetime', 'hashlib', 'json', 're', 'typing'})
        called = {node.func.id for node in ast.walk(tree) if isinstance(node, ast.Call) and isinstance(node.func, ast.Name)}
        self.assertFalse(called & {'open', 'eval', 'exec', 'compile', '__import__', 'input', 'print'})

    def test_near_names(self):
        for kind in ('Task_Complete', 'task_complete ', 'task_completed', 'turn_aborted_x', 'task complete'):
            self.check(settle(self.BASE + event(kind, 'a', 2 * SEC)), 'working', 'running', 'a')

    def test_nothing_is_decoded(self):
        """json 的反序列化一律不用。"""
        data = self.BASE + chat(5000) + event('item_completed', 'a', 2 * SEC)
        refuse = mock.Mock(side_effect=AssertionError('不该反序列化'))
        with mock.patch.object(json, 'loads', refuse), mock.patch.object(json, 'load', refuse), \
                mock.patch.object(json.JSONDecoder, 'decode', refuse), mock.patch.object(json.JSONDecoder, 'raw_decode', refuse):
            reading = resolve(Watched(data), KEY, now_ms=T0 + MIN)
            again = resolve(Watched(data), KEY, None, reading.cursor, now_ms=T0 + MIN)
        self.check(reading, 'working', 'running', 'a')
        self.assertEqual(again.state, 'unchanged')


class Relations(Case):
    """来源、分支和上级键只认首行写明的；被委派的执行窗有标记。"""

    def facts(self, head, **more):
        reading = settle(head + begin('a', SEC), **more)
        self.check(reading, 'working', 'running', 'a')
        return reading.source, reading.delegated, reading.branch_of, reading.parent

    def test_sources(self):
        spawn = {'subagent': {'thread_spawn': {'parent_thread_id': 'up-1', 'depth': 1, 'agent_nickname': '小林'}}}
        for source, want in (('cli', ('cli', False, None, None)), ('vscode', ('vscode', False, None, None)),
                             ('exec', ('exec', None, None, None)), ('mcp', ('mcp', None, None, None)),
                             (spawn, ('subagent', True, None, 'up-1')), ({'subagent': 'review'}, ('subagent', True, None, None)),
                             ({'subagent': {'other': 'x'}}, ('subagent', True, None, None)),
                             ('小林的窗口', (None, None, None, None)), ('else', (None, None, None, None)), (None, (None, None, None, None)),
                             ({'custom': 'x'}, (None, None, None, None)), (['cli'], (None, None, None, None))):
            self.assertEqual(self.facts(meta(source)), want, source)

    def test_branch(self):
        self.assertEqual(self.facts(meta('cli', forked_from_id='old-7')), ('cli', False, 'old-7', None))
        self.assertEqual(self.facts(meta('cli', forked_from_id=None)), ('cli', False, None, None))
        self.assertEqual(self.facts(meta('cli', forked_from_id='/some/path x')), ('cli', False, None, None))
        self.assertEqual(self.facts(meta('cli', item={'forked_from_id': 'no'}, parent_thread_id='no')), ('cli', False, None, None))

    def test_only_first_line(self):
        nothing = (None, None, None, None)
        self.assertEqual(self.facts(chat() + meta('cli', forked_from_id='no')), nothing)
        self.assertEqual(self.facts(HEAD + meta({'subagent': 'review'}, forked_from_id='no')), ('vscode', False, None, None))
        self.assertEqual(self.facts(b'{"type":"session_meta","payload":{"source":"cli","source":"vscode"}}\n'), nothing)
        self.assertEqual(self.facts(b'{"type":"session_meta","payload":{"source":"cli"},"payload":{}}\n'), nothing)
        self.assertEqual(self.facts(b'{"type":"session_meta","payload":{"source":"cli"\n'), nothing)
        self.assertEqual(self.facts(event('note', None, 0, source='cli')), nothing)

    def test_first_line_may_be_an_event(self):
        self.check(settle(begin('a')), 'working', 'running', 'a', source=None, delegated=None)
        far = begin('a') + chat(30_000) * 9
        self.check(settle(far + finish('b', SEC), limit=MIN_LIMIT), 'working', 'running', 'a')
        self.check(settle(far + event('item_completed', 'b', SEC), limit=MIN_LIMIT), 'unknown', 'conflict', 'a')
        self.check(settle(finish('a') + chat(30_000) * 9, limit=MIN_LIMIT), 'terminal', 'complete', 'a')
        self.check(settle(begin('a') + chat(9_000) + finish('a', SEC) + chat(30_000) * 9, limit=MIN_LIMIT), 'terminal', 'complete', 'a')

    def test_kept_when_far(self):
        """首行很长、离结论很远，关系照样先认出来再下结论。"""
        head = meta({'subagent': {'thread_spawn': {'parent_thread_id': 'up-1'}}}, forked_from_id='old-7', instructions='长' * 90_000)
        self.assertEqual(self.facts(head + chat(9_000) * 40, limit=MIN_LIMIT), ('subagent', True, 'old-7', 'up-1'))


class Broken(OSError):
    """测试用的读错误。"""


class Stream(Case):
    """半行、坏行、切源、截短、轮转，以及游标的安全。"""

    DATA = HEAD + begin('a', SEC) + chat() + event('item_completed', 'a', 3 * SEC)

    def test_half_line(self):
        """最后一行停在任何一个字节上都只给未知；写完就从原处续上，不重读整行。"""
        base, last = settle(self.DATA), finish('a', 5 * SEC)
        for cut in range(1, len(last)):
            half = settle(self.DATA + last[:cut], cursor=base.cursor)
            self.check(half, 'unknown', 'partial_tail', 'a', restarted=False)
            whole = settle(self.DATA + last, cursor=half.cursor)
            self.check(whole, 'terminal', 'complete', 'a', restarted=False)
            self.assertLessEqual(whole.read_bytes, 3 * WINDOW + len(last) - cut + 130)

    def test_byte_by_byte(self):
        """一个字节一个字节地长，每一步都与从头读的结果相同。"""
        data, cursor = self.DATA + finish('a', 5 * SEC) + begin('b', 6 * SEC) + b'{"x":"\\u00', None
        for size in range(len(data) + 1):
            step, cold = settle(data[:size], cursor=cursor), settle(data[:size])
            self.assertEqual((step.held,) + step[2:12], (cold.state,) + cold[2:12], size)
            self.assertFalse(step.restarted)
            cursor = json.loads(json.dumps(step.cursor))

    def test_torn_lines(self):
        """前一条只写了一半，下一条接在同一行里：两条都不当真。"""
        torn = finish('a', 5 * SEC)[:-30]
        self.check(settle(self.DATA + torn + begin('b', 6 * SEC)), 'unknown', 'gap', 'a')
        self.check(settle(self.DATA + torn + begin('b', 6 * SEC) + begin('c', 7 * SEC)), 'working', 'running', 'c')

    def test_shortened(self):
        long = settle(self.DATA + chat(400) * 3 + finish('a', 5 * SEC))
        self.check(long, 'terminal', 'complete', 'a')
        for size in (len(self.DATA), len(self.DATA) - 9, len(HEAD), 40, 0):
            got, want = settle(self.DATA[:size], cursor=long.cursor), settle(self.DATA[:size])
            self.assertTrue(got.restarted)
            self.assertEqual(got[:12], want[:12])

    def test_replaced(self):
        """换成另一份：开头不同或已读处不同，长度相同或更长，都从头来。"""
        seen = settle(self.DATA)
        for other in (self.DATA.replace(b'"vscode"', b'"mcpmcp"'), self.DATA.replace(b'item_completed', b'task_completes'),
                      meta('cli') + begin('z', SEC) + chat(500) * 9, HEAD + finish('a', 2 * SEC) + chat(700)):
            got, want = settle(other, cursor=seen.cursor), settle(other)
            self.assertGreaterEqual(len(other), len(self.DATA))
            self.assertTrue(got.restarted)
            self.assertEqual(got[:12], want[:12])

    def test_other_binding(self):
        seen = settle(self.DATA)
        for binding in ('source-2', b'source-1', 1, None, ('source-1',)):
            got = settle(self.DATA, cursor=seen.cursor, binding=binding)
            self.check(got, 'working', 'running', 'a', restarted=True, binding=binding)
            kept = settle(self.DATA, cursor=got.cursor, binding=binding)
            self.assertEqual((kept.state, kept.restarted), ('unchanged', False))

    def test_damaged_cursor(self):
        good = json.dumps(settle(self.DATA).cursor)
        damaged = [{}, [], 'x', 7, {'v': 1}, {'v': 1, 'book': None, 'seal': ''}, {'v': 1, 'book': {1: 2, 'a': 3}, 'seal': ''},
                   {'v': 1, 'book': {'a': object()}, 'seal': ''}, dict(json.loads(good), v=2)]
        for path in (('size',), ('low',), ('tail', 0), ('gap',), ('turns', 'a', 'seen'), ('turns', 'a', 'start', 1)):
            cursor = json.loads(good)
            spot = cursor['book']
            for name in path[:-1]:
                spot = spot[name]
            spot[path[-1]] += 1
            damaged.append(cursor)
        for cursor in damaged:
            self.check(settle(self.DATA, cursor=cursor), 'working', 'running', 'a', restarted=True)

    def test_inputs_untouched(self):
        cursor = settle(self.DATA).cursor
        before = json.dumps(cursor)
        stream = Watched(self.DATA + finish('a', 5 * SEC))
        stream.seek(17)
        for _ in range(2):
            self.check(resolve(stream, KEY, None, cursor, now_ms=T0 + MIN), 'terminal', 'complete', 'a')
            self.assertEqual((stream.tell(), json.dumps(cursor)), (17, before))
        self.assertEqual(stream.getvalue(), self.DATA + finish('a', 5 * SEC))

    def test_shrinks_while_reading(self):
        class Shrinking(Watched):
            def read(self, size=-1):
                return super().read(size) if self.total < 300 else b''

        seen = settle(self.DATA)
        for cursor in (None, seen.cursor):
            stream = Shrinking(self.DATA + chat(9000))
            stream.seek(5)
            got = resolve(stream, KEY, None, cursor, now_ms=T0 + MIN)
            self.check(got, 'unknown', 'source_changed', None, cursor=None, read_bytes=stream.total, restarted=cursor is not None)
            self.assertEqual(stream.tell(), 5)

    def test_read_errors_are_not_hidden(self):
        class Failing(Watched):
            def read(self, size=-1):
                raise Broken('读不了')

        stream = Failing(self.DATA)
        stream.seek(5)
        with self.assertRaises(Broken):
            resolve(stream, KEY, now_ms=T0 + MIN)
        self.assertEqual(stream.tell(), 5)

    def test_short_reads(self):
        class Slow(Watched):
            def read(self, size=-1):
                return super().read(min(size, 7))

        self.check(settle(Slow(self.DATA)), 'working', 'running', 'a')

    def test_no_samples_kept(self):
        """正文、未知字段、坏行、事件名里的字，停在哪里都不进结果和游标。"""
        mark = 'QZXV'
        rows = (event('agent_message', 'a', 2 * SEC, message=mark * 3, note={mark: mark}) + event(mark, 'a', 2 * SEC)
                + line({'type': mark, 'timestamp': mark, mark: [mark], 'payload': {'type': mark, 'turn_id': mark + ' ' + mark, 'source': mark}})
                + line({'type': 'event_msg', 'timestamp': mark, 'payload': {'type': 'task_started', 'turn_id': mark + '/' + mark}})
                + ('{"type":"event_msg","payload":%s"%s\n' % (mark, mark)).encode())
        data = meta(mark, cwd='/' + mark, forked_from_id=mark + ' /', subagent=mark) + begin('a', SEC) + rows
        for size in range(len(HEAD), len(data) + 1):
            reading = settle(data[:size], limit=MIN_LIMIT)
            self.assertNotIn(mark, repr(reading) + json.dumps(reading.cursor))


class Cost(Case):
    """读量：每次不过上限，远处分批找得到，平时只读新增的部分。"""

    def walk(self, data, limit=None, cursor=None, now=MIN):
        """一次次调用直到有结论，返回最后结果和每次的读量。"""
        stream, spent = Watched(data), []
        while True:
            reading = resolve(stream, KEY, None, cursor, now_ms=T0 + now, limit=limit)
            spent.append(reading.read_bytes)
            self.assertLessEqual(reading.read_bytes, limit or DEFAULT_LIMIT)
            if reading.reason not in ('scanning', 'new_tail'):
                self.assertEqual(sum(spent), stream.total)
                self.assertLessEqual(max(b - a for a, b in stream.spans), CHUNK)
                return reading, spent
            self.check(reading, 'unknown', reading.reason)
            cursor = json.loads(json.dumps(reading.cursor))
            self.assertLess(len(json.dumps(cursor)), 8_000)

    def test_far_start(self):
        """开始距尾 12 MiB 以上：分批找到，总读量只比这段距离多一点，此后每次只读几百字节。"""
        far = chat(1000) * 4200
        self.assertGreater(len(far), 12 * MIB)
        data = HEAD + begin('old') + chat(1000) * 3000 + begin('a', SEC) + far
        for limit in (None, 256 * 1024):
            reading, spent = self.walk(data, limit)
            self.check(reading, 'working', 'running', 'a', started_ms=T0 + SEC)
            self.assertLessEqual(len(spent), len(far) // ((limit or DEFAULT_LIMIT) - 2 * CHUNK) + 2)
            self.assertLess(sum(spent), len(far) * 1.01 + 2 * CHUNK)
            again, idle = self.walk(data, limit, reading.cursor)
            self.assertEqual((again.state, again.held), ('unchanged', 'working'))
            self.assertEqual(idle, [2 * WINDOW])
            done, step = self.walk(data + finish('a', 9 * SEC), limit, again.cursor)
            self.check(done, 'terminal', 'complete', 'a')
            self.assertLessEqual(sum(step), 3 * WINDOW + len(finish('a', 9 * SEC)))

    def test_smallest_limit(self):
        data = HEAD + begin('a', SEC) + chat(1000) * 200
        reading, spent = self.walk(data, MIN_LIMIT)
        self.check(reading, 'working', 'running', 'a')
        self.assertLess(sum(spent), len(data) * 4)
        for limit in (0, -1, MIN_LIMIT - 1):
            with self.assertRaises(ValueError):
                resolve(Watched(data), KEY, now_ms=T0, limit=limit)

    def test_huge_lines(self):
        """一行就有 12 MiB：不整行载入，可以停在行中间下次再续，每个字节至多读两遍。"""
        huge = chat(4 * MIB)
        self.assertGreater(len(huge), 12 * MIB - 1)
        reading, spent = self.walk(HEAD + begin('a', SEC) + huge)
        self.check(reading, 'working', 'running', 'a')
        self.assertLess(sum(spent), len(huge) * 2.05)
        big = event('task_complete', 'a', 5 * SEC, last_agent_message='\\"}\n' * MIB)
        self.assertGreater(len(big), 6 * MIB)
        done, spent = self.walk(HEAD + begin('a', SEC) + big + chat() * 3)
        self.check(done, 'terminal', 'complete', 'a')
        self.assertLess(sum(spent), len(big) * 2.05)

    def test_memory(self):
        """上限放得再大，内存里也只留一两块。"""
        for data in (HEAD + begin('a', SEC) + chat(2 * MIB), HEAD + begin('a', SEC) + chat(1000) * 2000):
            stream, seen = Watched(data), settle(HEAD + begin('a', SEC)).cursor
            for cursor in (None, seen):
                tracemalloc.start()
                reading = resolve(stream, KEY, None, cursor, now_ms=T0 + MIN, limit=64 * MIB)
                peak = tracemalloc.get_traced_memory()[1]
                tracemalloc.stop()
                self.check(reading, 'working', 'running', 'a') if cursor is None else self.assertEqual(reading.held, 'working')
                self.assertLess(peak, 12 * CHUNK)

    def test_huge_line_grows(self):
        """超大的行一段段写进来，每次只读新写的部分。"""
        data, big, cursor, total = HEAD + begin('a', SEC), finish('a', 5 * SEC)[:-2] + b',"x":"' + b'y' * (2 * MIB) + b'"}\n', None, 0
        big = big.replace(b'},"x"', b',"x"').replace(b'"}\n', b'"}}\n')
        for size in list(range(0, len(big), 200_001)) + [len(big)]:
            reading, spent = self.walk(data + big[:size], cursor=cursor)
            total, cursor = total + sum(spent), reading.cursor
            self.assertLess(sum(spent), 200_001 + 4 * WINDOW)
        self.check(reading, 'terminal', 'complete', 'a')
        self.assertLess(total, len(big) * 1.02 + 20 * WINDOW)

    def test_steady_growth(self):
        """已有 6 MiB 时逐条追加：每次的读量只跟新增有关，不重扫。"""
        data = HEAD + begin('a', SEC) + chat(1000) * 2100
        reading, _ = self.walk(data)
        for step in range(60):
            more = chat(20, step) + event('item_completed', 'a', 2 * SEC + step)
            data += more
            reading, spent = self.walk(data, cursor=reading.cursor)
            self.check(reading, 'working', 'running', 'a', last_active_ms=T0 + 2 * SEC + step)
            self.assertLessEqual(spent, [3 * WINDOW + len(more)])

    def test_new_tail_not_read_yet(self):
        """上次还在运行，新长出来的一大段没读完之前，不拿旧结论充数。"""
        data = HEAD + begin('a', SEC)
        before = settle(data)
        self.check(before, 'working', 'running', 'a')
        stream, cursor, reasons = Watched(data + chat(1000) * 1000 + finish('a', 9 * SEC)), before.cursor, []
        for _ in range(4):
            reading = resolve(stream, KEY, None, cursor, now_ms=T0 + MIN)
            reasons.append((reading.state, reading.reason, reading.turn_id))
            cursor = reading.cursor
        self.assertEqual(reasons, [('unknown', 'new_tail', None)] * 2 + [('unknown', 'new_tail', None), ('terminal', 'complete', 'a')])

    def test_late_activity_of_far_round(self):
        """旧轮在新轮开始之后还有活动：往回找到旧轮的开始才下结论。"""
        data = HEAD + begin('old') + chat(1000) * 1500 + begin('a', SEC) + event('item_completed', 'old', 2 * SEC)
        self.check(self.walk(data, 256 * 1024)[0], 'working', 'running', 'a', last_active_ms=T0 + SEC)
        self.check(self.walk(data.replace(b'task_started', b'task_starter', 1), 256 * 1024)[0], 'unknown', 'conflict', 'a')

    def test_many_rounds(self):
        """几百轮下来游标不变大，结论仍对。"""
        data, cursor = HEAD, None
        for number in range(400):
            name, at = 'turn-%d' % number, number * 100
            data += begin(name, at) + chat(5) + (finish(name, at + 50) if number % 7 else b'')
            if number % 13 == 0 or number > 390:
                reading, _ = self.walk(data, cursor=cursor)
                self.check(reading, *(('terminal', 'complete') if number % 7 else ('working', 'running')), name)
                cursor = reading.cursor
                self.assertLessEqual(len(cursor['book']['turns']), MAX_TURNS)
                self.assertLess(len(json.dumps(cursor)), 8_000)
        self.check(self.walk(data)[0], reading.held, reading.reason, reading.turn_id)
        more = begin('new', number * 100 + 90) + event('item_completed', name, number * 100 + 95)
        reading, spent = self.walk(data + more, cursor=cursor)   # 上一轮的话迟到，不必重扫
        self.check(reading, 'working', 'running', 'new')
        self.assertLessEqual(spent, [3 * WINDOW + len(more)])

    def test_too_many_rounds_at_once(self):
        """新轮开始之后冒出太多不知来历的轮，丢掉的也不当没有。"""
        data = HEAD + begin('a', SEC) + b''.join(event('item_completed', 'x%d' % n, SEC) for n in range(MAX_TURNS + 5))
        reading, _ = self.walk(data)
        self.assertEqual((reading.state, reading.turn_id), ('unknown', 'a'))
        self.assertIn(reading.reason, ('gap', 'conflict'))
        data = HEAD + begin('a', SEC) + event('item_completed', 'x', SEC) + b''.join(finish('y%d' % n, SEC) for n in range(MAX_TURNS + 5))
        self.check(self.walk(data)[0], 'unknown', 'gap', 'a')


FLAWS = '\\"{}[]:,x0 \t-.eu1\x01'


def naive(data, index, now, known=None):
    """按规格另写一遍：整份用 json.loads 解开再定结论，只作对照。known 给出时只看这些行。"""
    words = {'task_started': 'start', 'task_complete': 'complete', 'turn_aborted': 'aborted',
             'turn_waiting': 'wait', 'turn_resumed': 'resume'}
    events, gap, at = [], -1, 0
    for raw in data.split(b'\n')[:-1]:
        here, at = at, at + len(raw) + 1
        if not raw.strip() or known is not None and here not in known:
            continue
        try:
            record = json.loads(raw)
        except ValueError:
            record = None
        if not isinstance(record, dict):
            gap = here
            continue
        if record.get('type') != 'event_msg':
            continue
        payload = record.get('payload')
        payload = payload if isinstance(payload, dict) else {}
        word, turn = words.get(payload.get('type'), 'other'), payload.get('turn_id')
        try:
            ms = round(datetime.datetime.strptime(record.get('timestamp', ''), '%Y-%m-%dT%H:%M:%S.%fZ')
                       .replace(tzinfo=datetime.timezone.utc).timestamp() * 1000)
        except ValueError:
            ms = None
        if 'type' not in payload or (word != 'other' and turn is None) or (word in ('start', 'wait', 'resume') and ms is None):
            gap = here
        elif word in ('complete', 'aborted'):
            if (turn, 'over') not in {(item[2], item[4]) for item in events}:       # 重复的结束只认第一次
                events.append((here, word, turn, ms, 'over'))
        elif turn is not None and ms is not None:
            events.append((here, word, turn, ms, ''))
    partial = not data.endswith(b'\n') and bool(data)
    if not events:
        return ('unknown', 'partial_tail' if partial else 'gap' if gap >= 0 else 'no_evidence') + (None,) * 4
    starts = [item for item in events if item[1] == 'start']
    turn = (starts or events)[-1][2]
    begun = starts[-1] if starts else None
    since = begun[0] if begun else -1
    mine = [item for item in events if item[2] == turn]
    ended = next((item for item in mine if item[4]), None)
    seen = [item[3] for item in mine if item[3] is not None]
    acts = [item for item in mine if not item[4] and item[0] >= since]
    recent = [item[3] for item in acts[-1:] + [ended] if item and item[3] is not None]
    facts = (turn, begun[3] if begun else None, ended[3] if ended else None, max(recent, default=None))
    mark = begun[3] if begun else ended[3] if ended and ended[3] is not None else acts[-1][3] if acts else None
    older = bool(index) and index.turn_id != turn and (
        (begun is not None and any(item[2] == index.turn_id for item in starts))
        or (begun is not None and index.started_ms < mark)
        or (index.started_ms <= mark and index.completed_ms is not None and index.completed_ms <= mark))

    def verdict():
        if partial:
            return 'unknown', 'partial_tail'
        if begun and ended and ended[0] < begun[0]:
            return 'unknown', 'conflict'
        if gap > (ended[0] if ended else acts[-1][0]):
            return 'unknown', 'gap'
        for other in {item[2] for item in events} - {turn}:
            theirs = [item for item in events if item[2] == other]
            first = [item for item in theirs if item[1] == 'start']
            if first:
                if begun and first[-1][3] > begun[3] + 5000:
                    return 'unknown', 'conflict'
            elif not any(item[4] for item in theirs) and theirs[-1][0] > since and not (older and index.turn_id == other):
                return 'unknown', 'conflict'
        if any(ms > now + 5000 for ms in seen):
            return 'unknown', 'future_time'
        if index and index.turn_id != turn and not older:
            return 'unknown', 'index_newer' if index.started_ms > mark else 'conflict'
        if ended:
            return ('unknown', 'conflict') if begun and ended[3] is not None and ended[3] + 5000 < begun[3] else ('terminal', ended[1])
        if not begun:
            return 'unknown', 'start_missing'
        if index and index.turn_id == turn and index.completed_ms:
            return ('unknown', 'conflict') if index.completed_ms < facts[3] else ('terminal', 'index_ended')
        holds = [item[0] for item in acts if item[1] == 'wait']
        goes = [item[0] for item in acts if item[1] == 'resume']
        if holds and holds[-1] > max(goes, default=-1):
            return ('waiting', 'waiting') if acts[-1][0] == holds[-1] else ('unknown', 'after_wait')
        alone = acts[-1][0] == begun[0]
        return ('unknown', 'stale') if now - facts[3] > (30 if alone else 60) * MIN else ('working', 'running')

    state, reason = verdict()
    if reason == 'index_ended':
        facts = facts[:2] + (index.completed_ms,) + facts[3:]
    return (state, reason) + facts


class AtRandom(Case):
    """随机对照。种子固定，结果可复现。"""

    def test_syntax(self):
        """随手改坏的行，认不认得出与 json 的结论一致；分成几块喂都一样。"""
        dice = random.Random(20261227)
        seeds = [HEAD, begin('a'), chat(6), event('note', 'a', 0, x=[1, -2.5e3, None, True, {'y': []}, ['\\"', {}]]), b'{"a":[[],{}],"b":{"c":"\\u12aF"}}\n']
        good = bad = 0
        for _ in range(8_000):
            text = json.dumps(json.loads(dice.choice(seeds)))
            for _ in range(dice.choice((0, 1, 1, 2, 3))):
                spot = dice.randrange(len(text) + 1)
                text = text[:spot] + dice.choice(('', dice.choice(FLAWS), dice.choice(FLAWS) + text[spot:spot + 1])) + text[spot + 1:]
            raw = text.encode()
            try:
                record = json.loads(text, parse_constant=lambda _: 1 / 0)
            except (ValueError, ZeroDivisionError):
                record = None
            row, pos, ended, held = running_codex._Line(0), 0, False, raw + b'\n'
            step = dice.choice((9, 40, 170, 400)) if len(held) > 99 else dice.choice((1, 2, 5, 40))
            for size in range(step, len(held) + step, step):
                pos, ended = row.feed(held[:size], pos)
                row = running_codex._Line(*json.loads(json.dumps(row.save())))
            self.assertTrue(ended and pos == len(held))
            clean = row.blank or not row.bad and row.want == 'E'
            self.assertEqual(clean, isinstance(record, dict) or not text.strip(' \t\r'), text)
            good, bad = good + clean, bad + (not clean)
        self.assertGreater(min(good, bad), 1_500)

    def build(self, dice, clock):
        """随手造一行。多数时候像真会话：一轮接一轮，偶尔有旧轮的话迟到。clock 是 [毫秒, 第几轮, 乱不乱]。"""
        kind = dice.random()
        clock[0] += dice.choice((0, 5, 400, 3_000, 40_000))
        at = clock[0] + dice.choice((0,) * 12 + (-9_000, 9_000_000 if dice.random() < .2 else 0))
        turn = dice.choice('abcd')
        if not clock[2]:
            if kind < .22:
                clock[1] += 1
            turn = 'abcdefghijkl'[max(0, clock[1] - (dice.random() < .1)) % 12]
        if kind < .22:
            return begin(turn, at)
        if kind < .36:
            return event(dice.choice(('task_complete', 'turn_aborted')), turn, at)
        if kind < .50:
            return event(dice.choice(('turn_waiting', 'turn_resumed')), turn, at)
        if kind < .66:
            return event('item_completed', turn, at, item={'type': 'task_complete', 'turn_id': turn})
        if kind < .72:
            return dice.choice((finish(turn, at)[:-dice.randrange(2, 60)] + b'\n', event('task_started', None, at), b'nope\n', b'{"type":"event_msg"}\n'))
        if kind < .76:
            return dice.choice((b'\n', b' \r\n', event('token_count', None, at)))
        text = finish(turn, at).decode() * dice.choice((1, 3))
        return line({'payload': {'text': text, 'type': 'task_complete', 'turn_id': turn}, 'type': 'response_item', 'x': '字' * dice.choice((0, 9, 900))})

    def test_against_naive(self):
        """随机流、随机长到半截、随机读量：增量读的结论与解开同样那些行再算的一致，该认的行一行不漏。"""
        dice, tally, partly, known, enter = random.Random(818), {}, 0, set(), running_codex._Scan._enter

        def noted(scan, row):
            known.add(row.at)
            enter(scan, row)

        self.enterPatch(running_codex._Scan, '_enter', noted)
        for _ in range(1_200):
            clock, rows = [0, 0, dice.random() < .4], [HEAD] if dice.random() < .8 else []
            rows += [self.build(dice, clock) for _ in range(dice.randrange(1, 30))]
            data = b''.join(rows)
            sizes = sorted(dice.randrange(len(data) + 1) if dice.random() < .3 else len(b''.join(rows[:dice.randrange(len(rows))]))
                           for _ in range(dice.randrange(4))) + [len(data)]
            name = dice.choice(('abcdefghijkl'[clock[1] % 12], 'abcdefghijkl'[clock[1] % 12 - 1], 'z', 'a'))
            index = dice.choice((None, None, IndexTurn(name, 'x', T0 + dice.randrange(clock[0] + 9),
                                                       dice.choice((None, T0 + clock[0], T0 + dice.randrange(clock[0] + 9))))))
            cursor, cut_short = None, False
            known.clear()
            for size in sizes:
                now, limit = clock[0] + dice.choice((0, MIN, 31 * MIN, 70 * MIN)), dice.choice((MIN_LIMIT, 5_000, 9_000, None))
                if dice.random() < .3:             # 有时没读完就又长了
                    early = resolve(Watched(data[:size]), KEY, index, cursor, now_ms=T0 + now, limit=limit)
                    cursor, cut_short = early.cursor, cut_short or early.reason in ('scanning', 'new_tail')
                    continue
                reading = settle(data[:size], index, cursor, now, limit)
                cursor = json.loads(json.dumps(reading.cursor))
                got = (reading.held, reading.reason) + reading[3:7]
                self.assertFalse(reading.restarted)
                tally[reading.reason] = tally.get(reading.reason, 0) + 1
                self.assertEqual(got, naive(data[:size], index, T0 + now, known), (data[:size], index, now))
                low = cursor['book']['low']
                if low is not None:                # 末尾没写完的那行不算
                    whole = {spot + 1 for spot in range(low - 1, size) if data[spot] == 10} - {data.rfind(b'\n', 0, size) + 1}
                    self.assertLessEqual(whole, known)
                    if not cut_short:              # 没被打断过，就正好是首行加上 low 之后的行，中间不留空档
                        self.assertEqual(whole, known - {0} if low else known)
                partly += got != naive(data[:size], index, T0 + now)
        self.assertLess(partly, sum(tally.values()) // 20)     # 够下结论就不再往回看，只在极少数怪流里有差别
        self.assertEqual({name for name, count in tally.items() if count >= 3},
                         {'running', 'complete', 'aborted', 'waiting', 'after_wait', 'gap', 'conflict', 'stale', 'future_time',
                          'partial_tail', 'no_evidence', 'start_missing', 'index_newer', 'index_ended'}, tally)


if __name__ == '__main__':
    unittest.main()
