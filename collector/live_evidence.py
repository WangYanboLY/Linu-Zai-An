"""判断一轮对话是否确实在跑，以及最近的答复是否确实待读。

三个公开函数都是纯函数：不读文件、数据库、进程、网络或环境，也不改动传入的数据。
时刻一律为毫秒整数。缺失、不是整数、不大于零或晚于 now 的时刻都不能作证。时限均含边界。
"""

_MINUTE = 60 * 1000
_HOUR = 60 * _MINUTE

_FRESH = 6 * _HOUR  # 开始、线程更新和活进程的状态，在此期间内可信
_ACTIVE = 5 * _MINUTE  # 超长轮或旧线程须有这么近的活动
_ANSWER = 48 * _HOUR  # 结束更早的答复不再算待读，只有 codex_unread 的 confirmed 例外
_WAITING = 7 * 24 * _HOUR  # 等待本人处理的状态保留这么久


def _integer(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _past(now, value):
    """value 是已经到来的时刻。"""
    return _integer(now) and _integer(value) and 0 < value <= now


def _within(now, value, span):
    """value 是已经到来、离 now 不超过 span 的时刻。"""
    return _past(now, value) and now - value <= span


def codex_running(now, start, updated, event):
    """调用者已确认当前轮在执行中，这里核对时间上是否可信，返回布尔值。

    开始与线程更新都在 6 小时内即可信。超长轮或旧线程则须有 event：本轮开始后、
    最近 5 分钟内的可核活动。updated 会因改名或写文件而变新，不能代替 event。
    """
    if not _past(now, start):
        return False
    if _within(now, start, _FRESH) and _within(now, updated, _FRESH):
        return True
    return _within(now, event, _ACTIVE) and event >= start


def _placed(turn, turns):
    """键和序号齐全，且在会话中各只出现一次，才说得清这一轮排在哪里。"""
    key, seq = turn.get("key"), turn.get("seq")
    return (
        key not in (None, "")
        and _integer(seq)
        and sum(other.get("key") == key for other in turns) == 1
        and sum(other.get("seq") == seq for other in turns) == 1
    )


def _ordered(turns):
    """每一轮的键和序号都齐全且不重复，整个会话的先后才完整可靠。"""
    keys, seqs = ([turn.get(field) for turn in turns] for field in ("key", "seq"))
    try:
        distinct = len(set(keys)) == len(set(seqs)) == len(turns)
    except TypeError:
        return False  # 列表、字典之类不能当键
    return distinct and None not in keys and "" not in keys and all(map(_integer, seqs))


def codex_unread(now, source, turns, first, last, *, child=False, automatic=False, confirmed=False):
    """返回原生未读区间内最新一份给本人的答复（原记录），不能确定时返回 None。

    turns 是同一会话的各轮，排列不限，先后只看 seq。first、last 是区间首末两轮的键。
    答复须出自本人发问的根轮，有最终答复，并在 48 小时内成功结束。
    confirmed 只有为 True 时，才表示调用侧已按轮键在同一会话核齐这个区间。这时答复不限
    48 小时，但所有各轮的键和序号都须齐全且不重复，其余要求不变。
    """
    if child or automatic or source not in ("user", "agent_created_thread"):
        return None
    if not isinstance(turns, (list, tuple)) or not all(isinstance(turn, dict) for turn in turns):
        return None

    ends = [turn for key in (first, last) for turn in turns if turn.get("key") == key]
    if len(ends) != 2 or not all(_placed(turn, turns) for turn in ends):
        return None

    # 写明没有本人发问的是后台轮，在跑、结束或未发布都不影响前面的答复。
    # 没写明的可能正是本人后续发问，不能当后台轮略过。
    asked = [turn for turn in turns if turn.get("user") is not False]
    if not asked or not all(_integer(turn.get("seq")) for turn in asked):
        return None

    # 只看本人最后一问。它没有合格的答复时，更早的答复也不再是新答。
    latest = max(asked, key=lambda turn: turn["seq"])
    if not (
        _placed(latest, turns)
        and ends[0]["seq"] <= latest["seq"] <= ends[1]["seq"]
        and all(latest.get(flag) is True for flag in ("user", "root", "final"))
    ):
        return None

    done = latest.get("done")
    if _within(now, done, _ANSWER) or (confirmed is True and _past(now, done) and _ordered(turns)):
        return latest
    return None


def _state(now, row):
    status, changed, end = row.get("status"), row.get("changed"), row.get("end")
    if row.get("alive") is not True or not _past(now, changed):
        return "unknown"
    if status == "busy" and end is not None:
        if not _past(now, end):
            return "unknown"  # 有结束标记，却说不清是否在 busy 之后
        if end > changed:
            status, changed = "idle", end
    for name, state, kept in (
        ("busy", "working", _FRESH),
        ("waiting", "waiting", _WAITING),
        ("idle", "idle", _FRESH),
    ):
        if status == name and now - changed <= kept:
            return state
    return "unknown"


def _reading(now, row):
    native = row.get("native")
    if native is True:
        return "unread"
    if native is False:
        return "read"
    end, asked, focused = row.get("end"), row.get("asked"), row.get("focused")
    if row.get("final") is not True or not _past(now, end) or not _past(now, focused):
        return "unknown"
    if focused >= end:
        return "read"
    # 没有 asked 即没有后续发问的记录。有 asked 却不早于末答，或时刻不可用，就不能排除后续发问。
    if asked is not None and not (_past(now, asked) and asked < end):
        return "unknown"
    return "unfocused" if _within(now, end, _ANSWER) else "unknown"


def claude_evidence(now, row):
    """返回 (state, evidence)，执行与待读分别判断。

    state 为 working、waiting、idle 或 unknown。只认已核活进程自己的状态，进程还在或文件较新都不算在跑。
    evidence 为 unread、unfocused、read 或 unknown。原生标记优先；unfocused 只是推断，
    意为末答之后没有再聚焦，缺聚焦记录时不作此推断。
    归档、自动或子代理（archived、automatic、child）不产生待读，执行状态照常判断。
    """
    if not isinstance(row, dict):
        return "unknown", "unknown"
    evidence = _reading(now, row)
    if evidence in ("unread", "unfocused") and any(row.get(flag) for flag in ("archived", "automatic", "child")):
        evidence = "unknown"
    return _state(now, row), evidence
