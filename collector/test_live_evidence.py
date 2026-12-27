"""live_evidence 的自测。数据全部自造，只调用三个公开函数。"""

import copy
import inspect
import itertools
import unittest

from live_evidence import claude_evidence, codex_running, codex_unread

NOW = 1_800_000_000_000
MINUTE = 60 * 1000
HOUR = 60 * MINUTE
DAY = 24 * HOUR

NOT_TIMES = (None, True, 0, -1, float(NOW - HOUR), str(NOW - HOUR), [], {})
BAD_TIMES = NOT_TIMES + (NOW + 1,)


class CodexRunning(unittest.TestCase):
    def test_fresh_turn_in_fresh_thread(self):
        """开始与线程更新都在 6 小时内即为真，含边界，不必有活动"""
        for start, updated in itertools.product((0, HOUR, 6 * HOUR), repeat=2):
            with self.subTest(start=start, updated=updated):
                self.assertIs(codex_running(NOW, NOW - start, NOW - updated, None), True)

    def test_long_turn_or_old_thread_needs_activity(self):
        """超长轮或旧线程只认最近 5 分钟内的活动，线程更新再新也不算"""
        cases = {
            "超长轮，刚改名或写过文件": (NOW - 6 * HOUR - 1, NOW),
            "旧线程": (NOW - HOUR, NOW - 6 * HOUR - 1),
            "两者都旧": (NOW - 3 * DAY, NOW - 2 * DAY),
            "线程更新缺失": (NOW - HOUR, None),
            "线程更新在未来": (NOW - HOUR, NOW + 1),
        }
        events = (
            (NOW, True),
            (NOW - 5 * MINUTE, True),
            (NOW - 5 * MINUTE - 1, False),
            (NOW + 1, False),
            (None, False),
        )
        for (name, (start, updated)), (event, expected) in itertools.product(cases.items(), events):
            with self.subTest(name, event=event):
                self.assertIs(codex_running(NOW, start, updated, event), expected)

    def test_activity_of_another_turn(self):
        """本轮开始之前的活动属于别的轮，再近也不算"""
        start = NOW - MINUTE
        for event, expected in ((start - 1, False), (start, True), (start + 1, True)):
            with self.subTest(event=event - start):
                self.assertIs(codex_running(NOW, start, NOW - 7 * HOUR, event), expected)

    def test_unknown_or_future_start(self):
        """开始未知、异常或在未来时不可证实，哪怕其余都新"""
        for start in BAD_TIMES:
            with self.subTest(start=start):
                self.assertIs(codex_running(NOW, start, NOW, NOW), False)

    def test_bad_values(self):
        """now 异常为假；updated、event 异常只当没有，不影响另一条依据"""
        for bad in NOT_TIMES:
            with self.subTest(now=bad):
                self.assertIs(codex_running(bad, NOW - HOUR, NOW - HOUR, NOW - MINUTE), False)
        for bad in BAD_TIMES:
            with self.subTest(bad=bad):
                self.assertIs(codex_running(NOW, NOW - HOUR, NOW - HOUR, bad), True)
                self.assertIs(codex_running(NOW, NOW - 7 * HOUR, NOW, bad), False)
                self.assertIs(codex_running(NOW, NOW - HOUR, bad, None), False)
                self.assertIs(codex_running(NOW, NOW - HOUR, bad, NOW), True)


def turn(key, seq, **change):
    """默认为本人发问、一小时前答完的根轮。"""
    return {"key": key, "seq": seq, "done": NOW - HOUR, "final": True, "user": True, "root": True, **change}


def background(key, seq, **change):
    return turn(key, seq, **{"user": False, "root": False, **change})


def unread(turns, first, last, source="user", **flags):
    return codex_unread(NOW, source, turns, first, last, **flags)


class CodexUnread(unittest.TestCase):
    def test_returns_the_original_record(self):
        """本人会话和代理所建会话都返回原记录本身"""
        for source in ("user", "agent_created_thread"):
            with self.subTest(source):
                answer = turn("a", 1)
                self.assertIs(unread([answer], "a", "a", source), answer)

    def test_other_threads(self):
        """其他来源、子代理和自动会话没有结果"""
        turns = [turn("a", 1)]
        for source in (None, "", "User", "subagent", "automation", {"subagent": "user"}, ["user"]):
            with self.subTest(source=source):
                self.assertIsNone(unread(turns, "a", "a", source))
        for flag, source in itertools.product(("child", "automatic"), ("user", "agent_created_thread")):
            with self.subTest(flag, source=source):
                self.assertIsNone(unread(turns, "a", "a", source, **{flag: True}))

    def test_newest_in_range_whatever_the_order(self):
        """列表怎样排都取区间内序号最新的一份"""
        # b 的结束时刻反而早于 a，先后仍以序号为准。
        a, b, c = turn("a", 1, done=NOW), turn("b", 2), background("c", 3)
        for order in itertools.permutations((a, b, c)):
            with self.subTest("".join(item["key"] for item in order)):
                self.assertIs(unread(list(order), "a", "c"), b)
                self.assertIs(unread(list(order), "b", "b"), b)
                self.assertIsNone(unread(list(order), "a", "a"))
                self.assertIsNone(unread(list(order), "c", "c"))

    def test_background_turns_do_not_hide_the_answer(self):
        """后台续轮在跑、结束或未发布都不吞没前一条，它自己也不算待读"""
        answer = turn("a", 1)
        cases = {
            "在跑": {"done": None, "final": False},
            "结束": {"done": NOW},
            "未发布": {"done": NOW, "final": False},
        }
        for (name, change), root in itertools.product(cases.items(), (False, True)):
            with self.subTest(name, root=root):
                turns = [background("b", 2, root=root, **change), answer, background("c", 3)]
                for last in "abc":
                    self.assertIs(unread(turns, "a", last), answer)
                self.assertIsNone(unread(turns, "b", "c"))

    def test_follow_up_question_retires_the_old_answer(self):
        """本人已接着发问，旧答不再冒充新答，后一问在区间内外都一样"""
        old = turn("a", 1)
        cases = {
            "在跑": {"done": None, "final": False},
            "没有成功结束": {"done": None},
            "没有最终答复": {"final": False},
            "不是自身根轮": {"root": False},
            "结束时刻异常": {"done": NOW + 1},
        }
        for name, change in cases.items():
            with self.subTest(name):
                turns = [old, turn("b", 2, **change), background("c", 3)]
                for last in "abc":
                    self.assertIsNone(unread(turns, "a", last))
        answered = turn("b", 2)
        self.assertIs(unread([old, answered], "a", "b"), answered)
        self.assertIsNone(unread([old, answered], "a", "a"))

    def test_age_of_the_answer(self):
        """只取 48 小时内成功结束的答复，含边界"""
        for done in (NOW, NOW - 48 * HOUR):
            with self.subTest(done=done):
                answer = turn("a", 1, done=done)
                self.assertIs(unread([answer], "a", "a"), answer)
        for done in (NOW - 48 * HOUR - 1, *BAD_TIMES):
            with self.subTest(done=done):
                self.assertIsNone(unread([turn("a", 1, done=done)], "a", "a"))

    def test_range_missing_or_reversed(self):
        """区间端点缺失、不在会话里或首末颠倒时返回空"""
        turns = [turn("a", 1), background("b", 2)]
        self.assertIs(unread(turns, "a", "b"), turns[0])
        for first, last in ((None, "b"), ("a", None), (None, None), ("", "b"), ("x", "b"), ("a", "x"), ("b", "a")):
            with self.subTest(first=first, last=last):
                self.assertIsNone(unread(turns, first, last))
        for key in (None, ""):
            with self.subTest("端点与答复都没有键", key=key):
                self.assertIsNone(unread([turn(key, 1)], key, key))

    def test_range_ambiguous(self):
        """区间端点或答复的键、序号重复，或没有可用序号，位置说不清时返回空"""
        answer, end = turn("b", 2), background("c", 3)
        turns = [background("a", 1), answer, end]
        self.assertIs(unread(turns, "a", "c"), answer)
        for key, seq in (("a", 4), ("b", 4), ("c", 4), ("d", 1), ("d", 2), ("d", 3)):
            with self.subTest(key=key, seq=seq):
                self.assertIsNone(unread([*turns, background(key, seq)], "a", "c"))
        self.assertIsNone(unread([*turns, dict(answer)], "a", "c"))
        self.assertIsNone(unread([*turns, turn("d", 2)], "a", "c"))
        for seq in (None, True, "3", 3.0):
            with self.subTest(seq=seq):
                self.assertIsNone(unread([turns[0], answer, background("c", seq)], "a", "c"))

    def test_incomplete_answer(self):
        """答复缺任何一个字段，或标记不是布尔真值，都不作数"""
        around = [background("a", 1), background("c", 3)]
        for field in ("key", "seq", "done", "final", "user", "root"):
            with self.subTest(missing=field):
                answer = turn("b", 2)
                del answer[field]
                self.assertIsNone(unread([answer], "b", "b"))
                self.assertIsNone(unread([*around, answer], "a", "c"))
        for flag, value in itertools.product(("final", "user", "root"), (None, False, 1, "true")):
            with self.subTest(flag, value=value):
                self.assertIsNone(unread([turn("b", 2, **{flag: value})], "b", "b"))

    def test_incomplete_neighbours(self):
        """后台轮缺字段或重复也不吞没前一条；说不清是不是本人后续发问的则从严"""
        answer = turn("b", 2)
        for others in ([{"user": False}, {"user": False}], [background("c", 3)] * 2, [{"key": "a", "seq": 1}]):
            with self.subTest(others=others):
                self.assertIs(unread([*others, answer], "b", "b"), answer)
        for later in ({"key": "c", "seq": 3}, {"key": "c", "seq": 3, "user": None}, {"key": "c", "user": True}, {}, None):
            with self.subTest(later=later):
                self.assertIsNone(unread([answer, later], "b", "b"))

    def test_nothing_usable(self):
        """没有各轮记录，或 now 异常时返回空"""
        for turns in ([], None, {}, "a", 5):
            with self.subTest(turns=turns):
                self.assertIsNone(unread(turns, "a", "a"))
        for now in NOT_TIMES:
            with self.subTest(now=now):
                self.assertIsNone(codex_unread(now, "user", [turn("a", 1)], "a", "a"))

    def test_every_conversation_of_three_turns(self):
        """三轮会话的全部组合与全部区间，都与逐条照规则筛选的结果一致"""
        kinds = [
            {"user": user, "root": root, "final": final, "done": done}
            for user, root, final in itertools.product((False, True), repeat=3)
            for done in (None, NOW, NOW - 3 * DAY)
        ]
        ranges = list(itertools.combinations_with_replacement(range(3), 2))
        for chosen in itertools.product(kinds, repeat=3):
            turns = [{"key": key, "seq": seq, **kind} for seq, (key, kind) in enumerate(zip("abc", chosen))]
            for low, high in ranges:
                fit = [
                    item
                    for item in turns[low : high + 1]
                    if item["user"] and item["root"] and item["final"] and item["done"] == NOW
                    if not any(later["user"] for later in turns[item["seq"] + 1 :])
                ]
                expected = fit[-1] if fit else None
                if unread(turns[::-1], "abc"[low], "abc"[high]) is not expected:
                    self.fail(f"{turns} 的区间 {low} 到 {high} 应得 {expected}")


# 一个月前答完，早已过了 48 小时。
OLD = NOW - 30 * DAY


class ConfirmedRange(unittest.TestCase):
    def test_signatures(self):
        """confirmed 加在关键字参数末尾，默认为 False；其他入口的参数不变"""
        for function, signature in (
            (codex_unread, "(now, source, turns, first, last, *, child=False, automatic=False, confirmed=False)"),
            (codex_running, "(now, start, updated, event)"),
            (claude_evidence, "(now, row)"),
        ):
            with self.subTest(function.__name__):
                self.assertEqual(str(inspect.signature(function)), signature)

    def test_old_answer_in_a_confirmed_range(self):
        """区间已核齐时，过了 48 小时的答复仍返回原记录；没有核齐则为空"""
        for source, done in itertools.product(("user", "agent_created_thread"), (NOW - 48 * HOUR - 1, OLD, 1)):
            answer = turn("b", 40, done=done)
            # 序号只比先后，不必连续。
            turns = [background("c", 90, done=None, final=False), answer, background("a", 10)]
            before = copy.deepcopy(turns)
            for first, last in ("ac", "ab", "bb", "bc"):
                with self.subTest(source, done=done, first=first, last=last):
                    self.assertIs(unread(turns, first, last, source, confirmed=True), answer)
                    self.assertIsNone(unread(turns, first, last, source))
            self.assertEqual(turns, before)

    def test_only_true_confirms(self):
        """只有 True 才算核齐，其他值都照默认判"""
        old, recent = turn("a", 1, done=OLD), turn("a", 1)
        for value in (False, None, 0, 1, "true", [True]):
            with self.subTest(value=value):
                self.assertIsNone(unread([old], "a", "a", confirmed=value))
                self.assertIs(unread([recent], "a", "a", confirmed=value), recent)

    def test_only_the_age_limit_is_lifted(self):
        """核齐只免去年龄限制，其余任何一条不合仍为空"""
        answer = turn("b", 2, done=OLD)
        turns = [background("a", 1), answer, background("c", 3)]
        self.assertIs(unread(turns, "a", "c", confirmed=True), answer)
        for options in ({"child": True}, {"automatic": True}, {"source": "subagent"}, {"source": None}):
            with self.subTest(options=options):
                self.assertIsNone(unread(turns, "a", "c", confirmed=True, **options))
        for first, last in ((None, "c"), ("a", None), ("", "c"), ("x", "c"), ("a", "x"), ("c", "a"), ("a", "a"), ("c", "c")):
            with self.subTest(first=first, last=last):
                self.assertIsNone(unread(turns, first, last, confirmed=True))
        for change in (
            *({"done": done} for done in BAD_TIMES),
            *({flag: value} for flag in ("final", "user", "root") for value in (None, False, 1)),
        ):
            with self.subTest(change=change):
                self.assertIsNone(unread([turns[0], {**answer, **change}, turns[2]], "a", "c", confirmed=True))
        for now in NOT_TIMES:
            with self.subTest(now=now):
                self.assertIsNone(codex_unread(now, "user", turns, "a", "c", confirmed=True))

    def test_follow_up_question_still_counts(self):
        """核齐后，本人已接着发问，或说不清有没有接着发问，旧答仍不算新答"""
        answer = turn("b", 2, done=OLD)
        cases = {
            "在跑": {"done": None, "final": False},
            "没有最终答复": {"final": False},
            "不是自身根轮": {"root": False},
            "结束时刻在未来": {"done": NOW + 1},
            "没写明是否本人发问": {"user": None},
        }
        for (name, change), last in itertools.product(cases.items(), "bc"):
            with self.subTest(name, last=last):
                self.assertIsNone(unread([answer, turn("c", 3, **change)], "b", last, confirmed=True))
        newer = turn("c", 3, done=OLD + DAY)
        self.assertIs(unread([answer, newer], "b", "c", confirmed=True), newer)
        self.assertIsNone(unread([answer, newer], "b", "b", confirmed=True))

    def test_order_must_be_complete(self):
        """免去年龄限制时，后台轮的键和序号也须齐全且不重复；48 小时内的答复仍照默认判"""
        others = [background("a", 1), background("c", 3)]
        old, recent = turn("b", 2, done=OLD), turn("b", 2)
        self.assertIs(unread([*others, old], "b", "b", confirmed=True), old)
        unclear = [
            {"user": False},
            *(background(key, 4) for key in (None, "", "c", ["d"])),
            *(background("d", seq) for seq in (None, "4", 4.0, True, [4], 3)),
        ]
        for extra in unclear:
            with self.subTest(key=extra.get("key"), seq=extra.get("seq")):
                self.assertIsNone(unread([*others, extra, old], "b", "b", confirmed=True))
                self.assertIs(unread([*others, extra, recent], "b", "b", confirmed=True), recent)

    def test_every_conversation_once_confirmed(self):
        """三轮会话的全部组合里，核齐后的旧答复与刚答完时照默认判的结果一致"""
        kinds = [
            {"user": user, "root": root, "final": final, "done": done}
            for user, root, final in itertools.product((False, True), repeat=3)
            for done in (None, OLD)
        ]
        for chosen in itertools.product(kinds, repeat=3):
            turns = [{"key": key, "seq": seq, **kind} for seq, (key, kind) in enumerate(zip("abc", chosen))]
            fresh = [{**item, "done": item["done"] and NOW} for item in turns]
            for first, last in itertools.combinations_with_replacement("abc", 2):
                expected = unread(fresh, first, last)
                if unread(turns, first, last, confirmed=True) is not (expected and turns[expected["seq"]]):
                    self.fail(f"{turns} 的区间 {first} 到 {last} 应与 {expected} 相当")

    def test_claude_keeps_its_own_limit(self):
        """Claude 的推断仍限 48 小时，row 里写了 confirmed 也不放宽"""
        end = NOW - 48 * HOUR - 1
        row = {"final": True, "end": end, "asked": end - 2, "focused": end - 1}
        for extra in ({}, {"confirmed": True}):
            with self.subTest(extra=extra):
                self.assertEqual(claude_evidence(NOW, {**row, **extra}), ("unknown", "unknown"))


def state(**row):
    return claude_evidence(NOW, row)[0]


def reading(**row):
    return claude_evidence(NOW, row)[1]


# 两小时前发问，一小时前答完，其间看过一眼，此后没有再聚焦。
ANSWERED = {"final": True, "end": NOW - HOUR, "asked": NOW - 2 * HOUR, "focused": NOW - 90 * MINUTE}


class ClaudeState(unittest.TestCase):
    def test_status_of_a_live_process(self):
        """活进程的 busy、idle 六小时内有效，waiting 保留七天，含边界"""
        for status, expected, kept in (
            ("busy", "working", 6 * HOUR),
            ("idle", "idle", 6 * HOUR),
            ("waiting", "waiting", 7 * DAY),
        ):
            for age, result in ((0, expected), (kept, expected), (kept + 1, "unknown")):
                with self.subTest(status, age=age):
                    self.assertEqual(state(alive=True, status=status, changed=NOW - age), result)

    def test_process_or_recent_file_alone(self):
        """只有进程、只有较新的时间，或状态不认识，都不判在跑"""
        for row in (
            {},
            {"alive": True},
            {"changed": NOW},
            {"alive": True, "changed": NOW},
            {"alive": True, "status": "busy"},
            {"status": "busy", "changed": NOW},
            {"alive": True, "status": "running", "changed": NOW},
            {"alive": True, "status": ["busy"], "changed": NOW},
        ):
            with self.subTest(row=row):
                self.assertEqual(state(**row), "unknown")

    def test_process_not_verified(self):
        """进程未核实为活时，留下的状态不作数，有结束时刻也一样"""
        for alive, status in itertools.product((False, None, 1, "yes"), ("busy", "waiting", "idle")):
            with self.subTest(alive=alive, status=status):
                self.assertEqual(state(alive=alive, status=status, changed=NOW), "unknown")
                self.assertEqual(state(alive=alive, status=status, changed=NOW - HOUR, end=NOW), "unknown")

    def test_later_end_corrects_old_busy(self):
        """较晚的结束把旧 busy 纠正为 idle；较早或同时的结束属于上一轮"""
        changed = NOW - HOUR
        for end, expected in (
            (None, "working"),
            (changed - 1, "working"),
            (changed, "working"),
            (changed + 1, "idle"),
            (NOW, "idle"),
        ):
            with self.subTest(end=end):
                self.assertEqual(state(alive=True, status="busy", changed=changed, end=end), expected)
        # busy 本身早已过期，结束仍可纠正；结束也过了六小时，则同样不再新鲜。
        for end, expected in ((NOW - 6 * HOUR, "idle"), (NOW - 6 * HOUR - 1, "unknown")):
            with self.subTest("busy 已过期", end=end):
                self.assertEqual(state(alive=True, status="busy", changed=NOW - 8 * HOUR, end=end), expected)

    def test_unusable_end(self):
        """有结束标记但时刻不可用，分不清先后，busy 不作数"""
        for end in BAD_TIMES:
            if end is None:
                continue
            with self.subTest(end=end):
                self.assertEqual(state(alive=True, status="busy", changed=NOW - HOUR, end=end), "unknown")

    def test_end_does_not_cancel_waiting(self):
        """结束只纠正 busy，不取消 waiting"""
        self.assertEqual(state(alive=True, status="waiting", changed=NOW - DAY, end=NOW), "waiting")

    def test_bad_times(self):
        """状态时间缺失、异常或在未来，或 now 异常，都是 unknown"""
        for status in ("busy", "waiting", "idle"):
            for changed in BAD_TIMES:
                with self.subTest(status, changed=changed):
                    self.assertEqual(state(alive=True, status=status, changed=changed), "unknown")
            for now in NOT_TIMES:
                with self.subTest(status, now=now):
                    row = {"alive": True, "status": status, "changed": NOW - HOUR, **ANSWERED}
                    self.assertEqual(claude_evidence(now, row), ("unknown", "unknown"))


class ClaudeReading(unittest.TestCase):
    def test_native_flag_comes_first(self):
        """原生标记优先于一切推断；不是布尔值则当作没有"""
        for row in ({}, ANSWERED, {**ANSWERED, "focused": NOW}, {**ANSWERED, "asked": NOW}, {**ANSWERED, "final": False}):
            with self.subTest(row=row):
                self.assertEqual(reading(**row, native=True), "unread")
                self.assertEqual(reading(**row, native=False), "read")
                for native in (None, 0, 1, "true"):
                    self.assertEqual(reading(**row, native=native), reading(**row))

    def test_unfocused_since_the_answer(self):
        """48 小时内的末答，此前有聚焦、此后没有，推断 unfocused，含边界"""
        self.assertEqual(reading(**ANSWERED), "unfocused")
        for age, expected in ((0, "unfocused"), (48 * HOUR, "unfocused"), (48 * HOUR + 1, "unknown")):
            with self.subTest(age=age):
                end = NOW - age
                self.assertEqual(reading(final=True, end=end, asked=end - 2, focused=end - 1), expected)

    def test_focused_after_the_answer(self):
        """末答当时或之后聚焦过即为已读，不当未读"""
        end = ANSWERED["end"]
        for focused, expected in ((end - 1, "unfocused"), (end, "read"), (end + 1, "read"), (NOW, "read")):
            with self.subTest(focused=focused - end):
                self.assertEqual(reading(**{**ANSWERED, "focused": focused}), expected)
        self.assertEqual(reading(final=True, end=NOW - 3 * DAY, focused=NOW - 2 * DAY), "read")

    def test_no_focus_on_record(self):
        """没有可用的聚焦记录时不能当真未读"""
        for focused in BAD_TIMES:
            with self.subTest(focused=focused):
                self.assertEqual(reading(**{**ANSWERED, "focused": focused}), "unknown")

    def test_follow_up_question(self):
        """末答之后又有发问，或发问时刻不可用，都不推断；没有发问记录则可以"""
        end = ANSWERED["end"]
        for asked in (end, end + 1, NOW, *BAD_TIMES[1:]):
            with self.subTest(asked=asked):
                self.assertEqual(reading(**{**ANSWERED, "asked": asked}), "unknown")
        for asked in (end - 1, None):
            with self.subTest(asked=asked):
                self.assertEqual(reading(**{**ANSWERED, "asked": asked}), "unfocused")

    def test_missing_fields(self):
        """缺终答标记、结束或聚焦时刻，或终答标记不是布尔真值，都是 unknown"""
        for field in ("final", "end", "focused"):
            with self.subTest(missing=field):
                self.assertEqual(reading(**{name: value for name, value in ANSWERED.items() if name != field}), "unknown")
        for final in (None, False, 1, "end_turn"):
            for focused in (ANSWERED["focused"], NOW):
                with self.subTest(final=final, focused=focused):
                    self.assertEqual(reading(**{**ANSWERED, "final": final, "focused": focused}), "unknown")
        for end in BAD_TIMES:
            with self.subTest(end=end):
                self.assertEqual(reading(**{**ANSWERED, "end": end}), "unknown")

    def test_archived_automatic_or_child(self):
        """归档、自动或子代理不产生待读；已读仍为已读，执行状态照判"""
        rows = (
            ({"native": True}, "unread", "unknown"),
            (ANSWERED, "unfocused", "unknown"),
            ({"native": False}, "read", "read"),
            ({**ANSWERED, "focused": NOW}, "read", "read"),
        )
        busy = {"alive": True, "status": "busy", "changed": NOW}
        for flag, (row, plain, flagged) in itertools.product(("archived", "automatic", "child"), rows):
            with self.subTest(flag, row=row):
                self.assertEqual(claude_evidence(NOW, {**busy, **row, flag: False}), ("working", plain))
                self.assertEqual(claude_evidence(NOW, {**busy, **row, flag: True}), ("working", flagged))


class Together(unittest.TestCase):
    def test_running_and_reading_coexist(self):
        """执行与待读分别判断，任意组合都可并存"""
        states = {
            "working": {"alive": True, "status": "busy", "changed": NOW - MINUTE},
            "waiting": {"alive": True, "status": "waiting", "changed": NOW - DAY},
            "idle": {"alive": True, "status": "idle", "changed": NOW - MINUTE},
            "unknown": {"alive": True},
        }
        readings = {
            "unread": {**ANSWERED, "native": True},
            "unfocused": ANSWERED,
            "read": {**ANSWERED, "focused": NOW},
            "unknown": {**ANSWERED, "focused": None},
        }
        for (one, first), (other, second) in itertools.product(states.items(), readings.items()):
            with self.subTest(state=one, evidence=other):
                self.assertEqual(claude_evidence(NOW, {**first, **second}), (one, other))

    def test_not_a_row(self):
        """row 不是字典时两项都是 unknown"""
        for row in (None, [], "busy", 5):
            with self.subTest(row=row):
                self.assertEqual(claude_evidence(NOW, row), ("unknown", "unknown"))

    def test_inputs_stay_as_they_were(self):
        """传入的列表和字典不被改动"""
        turns = [background("c", 3), turn("b", 2), turn("a", 1), {"user": False}]
        rows = [
            {"alive": True, "status": "busy", "changed": NOW - 2 * HOUR, "native": True, "archived": True, **ANSWERED},
            {"alive": True, "status": "waiting", "changed": NOW, **ANSWERED},
            {},
        ]
        before = copy.deepcopy((turns, rows))
        self.assertIs(unread(turns, "a", "c"), turns[1])
        self.assertIsNone(unread(turns, "c", "a"))
        for row in rows:
            claude_evidence(NOW, row)
        self.assertEqual((turns, rows), before)


if __name__ == "__main__":
    unittest.main()
