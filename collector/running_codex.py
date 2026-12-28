"""逐行 JSON 会话流的增量运行状态读取器。只用标准库，支持 Python 3.9。

    reading = resolve(stream, binding, index, cursor, now_ms=..., limit=...)

stream 是调用方已选中的单个来源，二进制、可定位；本件只读，读完把位置放回原处。
cursor 传上次回传的 reading.cursor，首次传 None。每次最多读 limit 个字节，没读完就回
unknown / scanning，带着游标再调即可。

每行一条记录。只认顶层 timestamp、type，以及 type 为 event_msg 时 payload 里直接的
type 和 turn_id；首行 session_meta 另认来源、分支和上级键。其余内容按字节核过语法就
跳过，不反序列化、不解码，也不进结果和游标。

只报数据源自己的状态。delegated 为 True（被委派的执行窗）或 None（来源不能确认）时，
合并端不得把它当作直接对话的运行、完成、答复或未读。

时钟：now_ms 与流内 timestamp 须是同一台机器的 UTC 毫秒，容差 SKEW_MS。working 只说明
流内有这一轮的有效证据，是否够新、进程是否还在，由调用方另核。
"""

import copy
import datetime
import hashlib
import json
import re
from typing import Any, BinaryIO, Dict, List, Mapping, NamedTuple, Optional, Tuple, Union

__all__ = ['IndexTurn', 'Reading', 'resolve']

WORKING, TERMINAL, WAITING = 'working', 'terminal', 'waiting'
UNKNOWN, UNCHANGED = 'unknown', 'unchanged'

DEFAULT_LIMIT = 1 << 20      # 单次读量上限的默认值
MIN_LIMIT = 4096             # 再小就保证不了每次都有进展
CHUNK = 1 << 16              # 每块读多少
HEAD = 4096                  # 找首行时每块读多少
STEP = 256                   # 剩余读量不到这么多就留给下次；须大于任何一个会被截断的记号
WINDOW = 256                 # 核对来源时比对的字节数，开头和已读处各一段

SKEW_MS = 5_000              # 时钟容差
LONE_MS = 30 * 60_000        # 只有开始、再无同轮活动：超过这么久不算在运行
STALE_MS = 60 * 60_000       # 最近一次活动超过这么久，不算在运行

MAX_TURNS = 16               # 游标里最多留几轮
MAX_DEPTH = 256              # 嵌套再深就按坏行处理
VERSION = 1                  # 游标格式的版本，改了格式就加一，旧游标自动作废

START, COMPLETE, ABORTED, WAIT, RESUME, OTHER = 'start', 'complete', 'aborted', 'wait', 'resume', 'other'
KINDS = {
    'task_started': START, 'task_complete': COMPLETE, 'turn_aborted': ABORTED,
    'task_waiting': WAIT, 'turn_waiting': WAIT, 'exec_approval_request': WAIT,
    'apply_patch_approval_request': WAIT, 'request_user_input': WAIT, 'request_permissions': WAIT,
    'elicitation_request': WAIT, 'task_resumed': RESUME, 'turn_resumed': RESUME,
}
EVENT, META = 'event_msg', 'session_meta'
DELEGATED = {'cli': False, 'vscode': False, 'exec': None, 'mcp': None, 'subagent': True}
ENDED = {'completed', 'complete', 'interrupted', 'aborted', 'failed', 'cancelled', 'canceled', 'error'}   # 索引里算结束的状态字

# 白名单：所在对象 → 直接的键 → 字段。字段名又是对象名的，值为对象时往里走。
_FIELDS: Dict[str, Dict[str, str]] = {
    '': {'timestamp': 'ts', 'type': 'type', 'payload': 'payload'},
    'payload': {'type': 'kind', 'turn_id': 'turn', 'forked_from_id': 'fork', 'source': 'source'},
    'source': {'subagent': 'subagent'},
    'subagent': {'thread_spawn': 'spawn'},
    'spawn': {'parent_thread_id': 'parent'},
}

_SPACE = re.compile(rb'[ \t\r]*')
_BODY = re.compile(rb'[^"\\\x00-\x1f]*(?:\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4})[^"\\\x00-\x1f]*)*')
_HALF_ESCAPE = re.compile(rb'\\(?:u[0-9A-Fa-f]{0,3})?\Z')
_PLAIN = re.compile(rb'"([ !#-\[\]-~]{0,128})"')
_HALF_PLAIN = re.compile(rb'"[ !#-\[\]-~]{0,128}\Z')
_ESCAPED = re.compile(rb'"[ !#-\[\]-~]{0,128}\\')
_SCALAR = re.compile(rb'(?:-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?|true|false|null)'
                     rb'(?=[ \t\r\n,\]}])')
_HALF_SCALAR = re.compile(rb'[-+.0-9A-Za-z]{1,200}\Z')

_ID = re.compile(r'[A-Za-z0-9_.:\-]{1,128}')
_STAMP = re.compile(r'(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d{1,9}))?(?:Z|\+00:00)')
_EPOCH = datetime.datetime(1970, 1, 1)


class IndexTurn(NamedTuple):
    """调用方索引里的一轮。rollout_ordinal 只收下，不拿它定位。"""
    turn_id: str
    status: Optional[str] = None
    started_ms: Optional[int] = None
    completed_ms: Optional[int] = None
    rollout_ordinal: Optional[int] = None


class Reading(NamedTuple):
    """一次读取的结果。时间都是 UTC 毫秒，没有证据的一律为 None。"""
    state: str                             # working / terminal / waiting / unknown / unchanged
    held: str                              # state 为 unchanged 时仍成立的状态，其余与 state 相同
    reason: str
    turn_id: Optional[str]
    started_ms: Optional[int]
    ended_ms: Optional[int]
    last_active_ms: Optional[int]
    binding: Any                           # 原样带回的绑定键
    source: Optional[str]                  # 首行写明的来源：cli / vscode / exec / mcp / subagent
    delegated: Optional[bool]              # 是否被委派的执行窗，None 为不能确认
    branch_of: Optional[str]               # 分支自哪个会话
    parent: Optional[str]                  # 由哪个会话派出
    restarted: bool                        # 游标已作废，这次从头定位
    read_bytes: int                        # 这次实际读了多少
    cursor: Optional[Dict[str, Any]]       # 续读游标，可存成 JSON


def _when(text: str) -> Optional[int]:
    """ISO UTC 时间换成毫秒；写法或日期不对返回 None。"""
    parts = _STAMP.fullmatch(text)
    if not parts:
        return None
    try:
        moment = datetime.datetime(*(int(part) for part in parts.groups()[:6]))
    except ValueError:
        return None
    whole = (moment - _EPOCH) // datetime.timedelta(milliseconds=1)
    return whole + int((parts.group(7) or '')[:3].ljust(3, '0'))


def _value(field: str, text: str) -> Union[str, int, None]:
    """白名单字段的值换成可留存的形式：时间、枚举或键。不合格返回 None，不留原文。"""
    if field == 'ts':
        return _when(text)
    if field == 'type':
        return text if text in (EVENT, META) else ''
    if field == 'kind':
        return KINDS.get(text, OTHER)
    if field == 'source':
        return text if text in DELEGATED else ''
    if field in ('turn', 'fork', 'parent'):
        return text if _ID.fullmatch(text) else None
    return ''


class _Line:
    """一行 JSON 的扫描器，可在任意位置停下再续。

    只核语法，只记白名单字段。got 里没有的字段是没出现，'' 是出现了但用不上，
    None 是写法可疑：重复、带转义或不合格。对象里有带转义的键，整个对象记为可疑。
    """

    __slots__ = ('at', 'stack', 'path', 'key', 'want', 'skip', 'bad', 'got')

    def __init__(self, at: int, stack: str = '', path: Optional[List[str]] = None, key: str = '',
                 want: str = 'V', skip: str = '', bad: bool = False,
                 got: Optional[Dict[str, Any]] = None) -> None:
        self.at = at               # 行首偏移
        self.stack = stack         # 未闭合的括号
        self.path = path or []     # 其中走进白名单的对象
        self.key = key             # 刚读到的键对应的字段，不在白名单为空
        self.want = want           # 接下来该是：V 值，v 值或 ]，K 键，k 键或 }，c 冒号，n 逗号或闭合，E 行尾
        self.skip = skip           # 正在跳过的字符串：k 键，v 值
        self.bad = bad
        self.got = got if got is not None else {}

    def save(self) -> List[Any]:
        return [self.at, self.stack, self.path, self.key, self.want, self.skip, self.bad, self.got]

    @property
    def blank(self) -> bool:
        return not (self.stack or self.bad) and self.want == 'V'

    def feed(self, data: bytes, i: int) -> Tuple[int, bool]:
        """从 data[i] 往下认，停在行尾、被截断的记号或数据末尾。返回停下的位置，以及本行是否已完。"""
        end = len(data)
        while i < end:
            if self.bad:
                cut = data.find(b'\n', i)
                return (end, False) if cut < 0 else (cut + 1, True)
            if self.skip:
                i = _BODY.match(data, i).end()
                if i == end or _HALF_ESCAPE.match(data, i):
                    break
                if data[i:i + 1] == b'"':
                    self.want, self.skip = ('c' if self.skip == 'k' else 'n'), ''
                    i += 1
                else:
                    self.bad = True
                continue
            i = _SPACE.match(data, i).end()
            if i == end:
                break
            if data[i:i + 1] == b'\n':
                return i + 1, True
            after = self._token(data, i)
            if after is None:
                break
            i = after
        return i, False

    def _token(self, data: bytes, i: int) -> Optional[int]:
        """认一个记号，返回它之后的位置；记号还没写全返回 None。"""
        char, want = data[i:i + 1], self.want
        if want == 'n':
            if char == b',':
                self.want = 'K' if self.stack[-1] == '{' else 'V'
                return i + 1
            if char == (b'}' if self.stack[-1] == '{' else b']'):
                return self._close(i)
        elif want == 'c':
            if char == b':':
                self.want = 'V'
                return i + 1
        elif want in 'Kk':
            if char == b'"':
                return self._name(data, i)
            if char == b'}' and want == 'k':
                return self._close(i)
        elif want in 'Vv':
            if char == b'{' or (char == b'[' and self.stack):
                return self._open(char, i)
            if char == b']' and want == 'v':
                return self._close(i)
            if self.stack:                 # 最外层只收对象
                return self._plain(data, i) if char == b'"' else self._scalar(data, i)
        self.bad = True
        return i

    def _name(self, data: bytes, i: int) -> Optional[int]:
        if len(self.stack) == len(self.path) + 1:
            inside = self.path[-1] if self.path else ''
            plain = _PLAIN.match(data, i)
            if plain:
                self.key = _FIELDS[inside].get(plain.group(1).decode('ascii'), '')
                self.want = 'c'
                return plain.end()
            if _HALF_PLAIN.match(data, i):
                return None
            if _ESCAPED.match(data, i):    # 可能是换了写法的白名单键
                self.got[inside] = None
        self.skip = 'k'
        return i + 1

    def _plain(self, data: bytes, i: int) -> Optional[int]:
        if self.key:
            plain = _PLAIN.match(data, i)
            if plain:
                self._note(_value(self.key, plain.group(1).decode('ascii')))
                self.want = 'n'
                return plain.end()
            if _HALF_PLAIN.match(data, i):
                return None
            self._note(None)
        self.skip = 'v'
        return i + 1

    def _scalar(self, data: bytes, i: int) -> Optional[int]:
        whole = _SCALAR.match(data, i)
        if whole:
            self._note('')
            self.want = 'n'
            return whole.end()
        if _HALF_SCALAR.match(data, i):
            return None
        self.bad = True
        return i

    def _open(self, char: bytes, i: int) -> int:
        if len(self.stack) >= MAX_DEPTH:
            self.bad = True
            return i
        field = self.key
        self._note('')
        self.stack += char.decode('ascii')
        if char == b'{' and field in _FIELDS and field:
            self.path.append(field)
        self.want = 'k' if char == b'{' else 'v'
        return i + 1

    def _close(self, i: int) -> int:
        if self.path and len(self.stack) == len(self.path) + 1:
            self.path.pop()
        self.stack = self.stack[:-1]
        self.want = 'n' if self.stack else 'E'
        return i + 1

    def _note(self, value: Union[str, int, None]) -> None:
        if self.key:
            self.got[self.key] = None if self.key in self.got else value
            self.key = ''


class _Changed(Exception):
    """读的过程中流变短了。"""


class _Source:
    """带读量账的只读视图。留着最近相接的一两块，跨块的行在同一次调用里不用重读。"""

    def __init__(self, stream: BinaryIO, limit: int) -> None:
        self.stream, self.left, self.used = stream, limit, 0
        stream.seek(0, 2)
        self.size = stream.tell()
        self.base, self.data = 0, b''

    def _read(self, a: int, n: int) -> bytes:
        self.stream.seek(a)
        parts, need = [], n
        while need:
            part = self.stream.read(need)
            if not part:
                raise _Changed
            self.used += len(part)
            self.left -= len(part)
            need -= len(part)
            parts.append(part)
        fresh = b''.join(parts)
        if a == self.base + len(self.data) and len(self.data) + n <= 2 * CHUNK:
            self.data += fresh
        else:
            near = self.data[:CHUNK] if a + n == self.base else b''
            self.base, self.data = a, fresh + near
        return fresh

    def _room(self, want: int, step: int) -> int:
        """这一块能读多少：留出收尾核对的量，不够一小步就不读。"""
        n = min(step, want, self.left - 2 * WINDOW)
        return n if n >= min(STEP, want) else 0

    def ahead(self, a: int, stop: int, step: int = CHUNK) -> bytes:
        """从 a 往后的一块，不过 stop；读量不够返回空。"""
        if self.base <= a < self.base + len(self.data):
            return self.data[a - self.base:stop - self.base]
        n = self._room(stop - a, step)
        return self._read(a, n) if n else b''

    def behind(self, b: int, floor: int) -> Tuple[int, bytes]:
        """b 之前的一块，不过 floor；返回起点和内容，读量不够内容为空。"""
        if self.base < b <= self.base + len(self.data):
            a = max(self.base, floor)
            return a, self.data[a - self.base:b - self.base]
        n = self._room(b - floor, CHUNK)
        return b - n, self._read(b - n, n) if n else b''

    def window(self, a: int, b: int) -> bytes:
        """核对来源用的一小段。"""
        if self.base <= a and b <= self.base + len(self.data):
            return self.data[a - self.base:b - self.base]
        return self._read(a, b - a) if b > a else b''


def _fresh() -> Dict[str, Any]:
    """空账。偏移都是字节，head / tail / back 是没认完的活：[已认到哪, 行内状态]。"""
    return {
        'size': 0,                # 上次看到的长度
        'head': [0, None],        # 首行，认完为 None
        'floor': 0,               # 首行之后的第一个字节
        'meta': [None, None, None],
        'low': None,              # [low, tail) 已逐行认过，没找到行首之前为 None
        'tail': None,
        'probe': None,            # 往回找换行找到哪了
        'back': None,             # [从哪个行首起, 活]
        'turns': {},
        'gap': -1,                # 最靠后的一条认不出的行
        'marks': [],
        'said': '',               # 上次回报内容的摘要
    }


class _Scan:
    """把流里还没认过的完整行记进账里，读量用完就停在能续的地方。"""

    def __init__(self, source: _Source, book: Dict[str, Any]) -> None:
        self.source, self.book = source, book

    def run(self) -> str:
        """返回还差什么：空为已认全，否则是原因。"""
        source, book = self.source, self.book
        size = source.size
        if book['head']:
            if not self._lines(book['head'], size, first=True):
                return 'scanning'
            if book['head'][1] is not None:
                return 'partial_tail'
            if not size:
                return 'no_evidence'
            book['floor'], book['head'] = book['head'][0], None
        floor = book['floor']
        if book['tail'] is None:
            edge = self._break(size, floor)
            if edge is None:
                return 'scanning'
            book['low'], book['tail'] = edge, [edge, None]
        if not self._lines(book['tail'], size):
            return 'new_tail'
        while not self._enough():
            if not book['back']:
                edge = self._break(book['low'] - 1, floor)
                if edge is None:
                    return 'scanning'
                book['back'] = [edge, [edge, None]]
            edge, job = book['back']
            if not self._lines(job, book['low']):
                return 'scanning'
            book['low'], book['back'] = edge, None
        book['probe'] = book['back'] = None
        return '' if book['tail'] == [size, None] else 'partial_tail'

    def _enough(self) -> bool:
        """已连续认全的范围里有最后一次开始，在它之后还有活动的别的轮也有了开始或结束；或者已经认到首行。"""
        low, turns = self.book['low'], self.book['turns'].values()
        start = max((turn['start'][0] for turn in turns if turn['start']), default=-1)
        return low <= self.book['floor'] or start >= low and all(
            turn['seen'] < start or any(turn[side] and turn[side][0] >= low for side in ('start', 'end'))
            for turn in turns)

    def _break(self, end: int, floor: int) -> Optional[int]:
        """从 end 往回一块块找，返回块里第一个换行之后的行首；到了 floor 就是 floor，读量用完返回 None。"""
        book = self.book
        b = end if book['probe'] is None else book['probe']
        while b > floor:
            a, data = self.source.behind(b, floor)
            if not data:
                book['probe'] = b
                return None
            if a == floor:
                break
            cut = data.find(b'\n')
            if cut >= 0:
                book['probe'] = None
                return a + cut + 1
            b = a
        book['probe'] = None
        return floor

    def _lines(self, job: List[Any], stop: int, first: bool = False) -> bool:
        """从 job 的位置认到 stop，整行入账；first 只认一行。返回是否认到了头。"""
        pos, saved = job
        line = _Line(*saved) if saved else _Line(pos)
        data = b''
        while True:
            have = pos + len(data)
            more = self.source.ahead(have, stop, HEAD if first else CHUNK) if have < stop else b''
            data += more
            i, ended = 0, True
            while ended and i < len(data):
                i, ended = line.feed(data, i)
                if ended:
                    self._enter(line)
                    line = _Line(pos + i)
                    if first:
                        job[:] = [pos + i, None]
                        return True
            pos, data = pos + i, data[i:]
            if not more:
                job[:] = [pos, line.save() if pos > line.at else None]
                return pos + len(data) >= stop

    def _enter(self, line: _Line) -> None:
        """一整行入账。认不出的行只记位置。"""
        if line.blank:
            return
        at, got = line.at, line.got
        kind = got.get('type', '')
        if line.bad or line.want != 'E' or kind is None or '' in got:
            self._gap(at)
        elif kind == META and at == 0 and got.get('payload') is not None:
            source = 'subagent' if 'subagent' in got else got.get('source')
            self.book['meta'] = [source or None, got.get('fork') or None, got.get('parent') or None]
        elif kind == EVENT:
            self._event(at, got.get('payload'), got.get('kind'), got.get('turn'), got.get('ts'))

    def _event(self, at: int, payload: Optional[str], kind: Optional[str],
               key: Optional[str], ms: Union[int, str, None]) -> None:
        ms = ms if isinstance(ms, int) else None
        if payload is None or not kind:
            self._gap(at)
            return
        if kind in (COMPLETE, ABORTED):
            if not key:
                self._gap(at)
                return
            turn = self._turn(key)
            if turn['end'] is None or at < turn['end'][0]:
                turn['end'] = [at, ms, kind]
        elif not key or ms is None:
            if kind != OTHER:
                self._gap(at)
            return
        else:
            turn = self._turn(key)
            if kind == START and (turn['start'] is None or at > turn['start'][0]):
                turn['start'] = [at, ms]
            elif kind in (WAIT, RESUME):
                turn[kind] = max(turn[kind], at)
            if at > turn['seen']:
                turn['seen'], turn['last'] = at, ms
            turn['peak'] = ms if turn['peak'] is None else max(turn['peak'], ms)
        self._trim()

    def _gap(self, at: int) -> None:
        self.book['gap'] = max(self.book['gap'], at)

    def _turn(self, key: str) -> Dict[str, Any]:
        """一轮的账。块是从后往前认的，所以每一项都只看偏移，与入账先后无关。

        start 最后一次开始 [偏移, 时间]；seen / last 最靠后一条活动的偏移和时间；peak 出现过的最大时间；
        wait / resume 最后一次等待、恢复的偏移；end 第一次结束 [偏移, 时间, 怎样结束]。
        """
        return self.book['turns'].setdefault(
            key, {'start': None, 'seen': -1, 'last': None, 'peak': None, WAIT: -1, RESUME: -1, 'end': None})

    def _trim(self) -> None:
        """轮数超了就丢证据最靠前的一轮，并把它最后的位置记成认不出；最后开始的一轮不丢。"""
        turns = self.book['turns']
        if len(turns) <= MAX_TURNS:
            return
        keep = _latest(turns)
        out = min((key for key in turns if key != keep), key=lambda key: _reach(turns[key]))
        self._gap(_reach(turns.pop(out)))


def _reach(turn: Dict[str, Any]) -> int:
    """这一轮最靠后的证据在哪。"""
    return max(turn['seen'], turn['end'][0] if turn['end'] else -1)


def _latest(turns: Dict[str, Dict[str, Any]]) -> Optional[str]:
    """最后开始的一轮；都没见到开始，就取证据最靠后的一轮。"""
    return max(turns, default=None, key=lambda key: (
        turns[key]['start'][0] if turns[key]['start'] else -1, _reach(turns[key])))


def _over(index: IndexTurn) -> bool:
    """索引说这一轮已经结束。"""
    return index.completed_ms is not None or str(index.status or '').lower() in ENDED


def _order(index: Optional[IndexTurn], turns: Dict[str, Dict[str, Any]], name: str) -> str:
    """索引里的那一轮相对 name：same / older / newer / unclear，没有索引为空。"""
    if index is None:
        return ''
    if index.turn_id == name:
        return 'same'
    turn, other = turns[name], turns.get(index.turn_id)
    if turn['start'] and other and other['start']:
        return 'older'                     # name 是流里最后开始的
    mine = turn['start'][1] if turn['start'] else turn['end'][1] if turn['end'] else turn['last']
    if mine is None:
        return 'unclear'
    if index.started_ms is not None and index.started_ms > mine:
        return 'newer'
    if index.started_ms is not None and index.started_ms < mine and turn['start']:
        return 'older'
    return 'older' if index.completed_ms is not None and index.completed_ms <= mine else 'unclear'


def _judge(book: Dict[str, Any], lack: str, index: Optional[IndexTurn],
           now_ms: int) -> Tuple[str, str, Optional[str]]:
    """按账上的事实定状态，返回状态、原因和所说的是哪一轮。

    只看最后开始的那一轮自己的证据，别的轮只用来发现对不上的地方；说不准的一律 unknown。
    """
    turns = book['turns']
    name = _latest(turns)
    if lack in ('scanning', 'new_tail') or name is None:
        return UNKNOWN, lack or ('gap' if book['gap'] >= 0 else 'no_evidence'), None
    if lack:
        return UNKNOWN, lack, name
    turn = turns[name]
    start, end, last = turn['start'], turn['end'], turn['last']
    order, late = _order(index, turns, name), now_ms + SKEW_MS

    if start and end and end[0] < start[0]:
        return UNKNOWN, 'conflict', name                         # 结束之后又开始
    if book['gap'] > (end[0] if end else turn['seen']):
        return UNKNOWN, 'gap', name                              # 之后有认不出的行
    for key, other in turns.items():
        if key == name:
            continue
        if other['start']:
            if start and other['start'][1] > start[1] + SKEW_MS:
                return UNKNOWN, 'conflict', name                 # 先后与时间相反
        elif not other['end'] and other['seen'] > (start[0] if start else -1):
            if order != 'older' or key != index.turn_id:
                return UNKNOWN, 'conflict', name                 # 另有一轮在动，不知何时开始
    if any(ms is not None and ms > late for ms in (turn['peak'], end[1] if end else None)):
        return UNKNOWN, 'future_time', name
    if order == 'newer':
        return UNKNOWN, 'index_newer', name
    if order == 'unclear':
        return UNKNOWN, 'conflict', name
    if end:
        if start and end[1] is not None and end[1] + SKEW_MS < start[1]:
            return UNKNOWN, 'conflict', name
        return TERMINAL, end[2], name
    if not start:
        return UNKNOWN, 'start_missing', name
    if order == 'same' and _over(index):
        if index.completed_ms is None or index.completed_ms < last:
            return UNKNOWN, 'conflict', name                     # 索引说完了，流里还在动
        if index.completed_ms > late:
            return UNKNOWN, 'future_time', name
        return TERMINAL, 'index_ended', name
    if turn[WAIT] > max(turn[RESUME], start[0]):
        if turn[WAIT] == turn['seen']:
            return WAITING, 'waiting', name
        return UNKNOWN, 'after_wait', name                       # 等待之后有活动，却没写明恢复
    if now_ms - last > (LONE_MS if turn['seen'] == start[0] else STALE_MS):
        return UNKNOWN, 'stale', name
    return WORKING, 'running', name


def _digest(key: bytes, data: bytes) -> str:
    return hashlib.blake2b(data, key=key, digest_size=12).hexdigest()


def _seal(key: bytes, value: Any) -> str:
    return _digest(key, json.dumps(value, sort_keys=True, separators=(',', ':')).encode('ascii'))


def _unpack(cursor: Any, key: bytes) -> Optional[Dict[str, Any]]:
    """取出游标里的账；版本、绑定键或内容对不上返回 None。"""
    if not isinstance(cursor, Mapping) or cursor.get('v') != VERSION:
        return None
    book = cursor.get('book')
    try:
        whole = isinstance(book, dict) and cursor.get('seal') == _seal(key, book)
    except (TypeError, ValueError, RecursionError):
        return None
    return copy.deepcopy(book) if whole else None


def _still(source: _Source, book: Dict[str, Any], key: bytes) -> bool:
    """还是不是上次那份流：没有变短，开头和已读处的内容没变。"""
    return source.size >= book['size'] and all(
        _digest(key, source.window(a, b)) == seal for a, b, seal in book['marks'])


def _mark(source: _Source, book: Dict[str, Any], key: bytes) -> None:
    """记下长度、开头和已读处的摘要，供下次核对。只存摘要，不存内容。"""
    spot = (book['tail'] or book['head'] or [book['floor']])[0]
    kept = {(a, b): seal for a, b, seal in book['marks']}
    spans = [(0, min(WINDOW, source.size)), (max(0, spot - WINDOW), spot)]
    book['marks'] = [[a, b, kept.get((a, b)) or _digest(key, source.window(a, b))] for a, b in spans if a < b]
    book['size'] = source.size


def _index(index: Union[IndexTurn, Mapping[str, Any], None]) -> Optional[IndexTurn]:
    if index is None:
        return None
    take = index.get if isinstance(index, Mapping) else lambda field: getattr(index, field, None)
    turn = IndexTurn(*(take(field) for field in IndexTurn._fields))
    return turn if turn.turn_id else None


def resolve(stream: BinaryIO, binding: Any, index: Union[IndexTurn, Mapping[str, Any], None] = None,
            cursor: Optional[Mapping[str, Any]] = None, *, now_ms: int,
            limit: Optional[int] = None) -> Reading:
    """读一次，回报这个来源最近一轮的状态。

    binding 是调用方的不透明键，写法须稳定（str、bytes、int 等）；换了键，旧游标就作废。
    index 是调用方索引里的一轮，可以过旧；它只用来核对，单凭它不会报运行。
    limit 不得小于 MIN_LIMIT。读写错误照原样抛出；读的过程中流变短，回 source_changed。
    """
    limit = DEFAULT_LIMIT if limit is None else limit
    if limit < MIN_LIMIT:
        raise ValueError('limit 不得小于 %d' % MIN_LIMIT)
    known = _index(index)
    key = hashlib.blake2b(repr(binding).encode('utf-8', 'surrogatepass'), digest_size=32).digest()
    book = _unpack(cursor, key)
    spot = stream.tell()
    source = None
    try:
        source = _Source(stream, limit)
        if book is not None and not _still(source, book, key):
            book = None
        restarted = cursor is not None and book is None
        if book is None:
            book = _fresh()
        lack = _Scan(source, book).run()
        _mark(source, book, key)
    except _Changed:
        return Reading(UNKNOWN, UNKNOWN, 'source_changed', None, None, None, None, binding,
                       None, None, None, None, cursor is not None, source.used, None)
    finally:
        stream.seek(spot)

    state, reason, name = _judge(book, lack, known, now_ms)
    turn = book['turns'][name] if name is not None else None
    started = turn['start'][1] if turn and turn['start'] else None
    ended = turn['end'][1] if turn and turn['end'] else None
    active = max((ms for ms in (turn['last'], ended) if ms is not None), default=None) if turn else None
    if reason == 'index_ended':
        ended = known.completed_ms
    origin, branch_of, parent = book['meta']
    said = _seal(key, [state, reason, name, started, ended, active, origin, branch_of, parent])
    same = said == book['said']
    book['said'] = said if lack not in ('scanning', 'new_tail') else ''
    return Reading(UNCHANGED if same else state, state, reason, name, started, ended, active, binding,
                   origin, DELEGATED.get(origin), branch_of, parent, restarted, source.used,
                   {'v': VERSION, 'book': book, 'seal': _seal(key, book)})
