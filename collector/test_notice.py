"""通知署名的合成测试：人名、对话 id、页面和历史库都是临时编的。"""
import copy
import json
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import work_items  # noqa: E402

START = 1_700_000_000


def talk(number):
    return f"00000000-0000-4000-8000-{number:012d}"


def person(number, text):
    return f'<a href="codex://threads/{talk(number)}">{text}</a>'


def event(works=(), conversation=None, second=100, **extra):
    at = datetime.fromtimestamp(START + second, timezone.utc).isoformat()
    return {"id": "e", "kind": "question", "reason": "缺资料", "at": at,
            "works": list(works), "conversation": conversation, **extra}


class NoticeRecipientTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.source = root / "调度" / "数据.js"
        self.source.parent.mkdir()
        self.page = root / "案头.html"
        self.history = root / "history.sqlite"
        self.write_page(person(1, "赵甲") + person(2, "钱乙") + person(3, "孙丙"))
        self.write_turns((1, "t1", "t1", 50, "userMessage"))

    def write_page(self, people, outside=""):
        self.page.write_text(
            f'{outside}<div class="reps"><details>{people}</details></div>', encoding="utf-8")

    def write_turns(self, *turns):
        """每项是（对话，轮，根轮，开始秒数，条目类型[，发言毫秒]）。"""
        self.history.unlink(missing_ok=True)
        db = sqlite3.connect(self.history)
        db.execute("CREATE TABLE thread_turns (thread_id, turn_id, root_turn_id, started_at, rollout_ordinal)")
        db.execute("CREATE TABLE thread_items (thread_id, turn_id, item_type, created_at_ms)")
        for order, (number, turn, root, second, item, *said) in enumerate(turns):
            db.execute("INSERT INTO thread_turns VALUES (?, ?, ?, ?, ?)",
                       (talk(number), turn, root, START + second, order))
            created = said[0] if said else (START + second) * 1000
            db.execute("INSERT INTO thread_items VALUES (?, ?, ?, ?)", (talk(number), turn, item, created))
        db.commit()
        db.close()

    def names(self, *events, works=(), rows=(), repeated=()):
        before = copy.deepcopy(events)
        result = work_items.with_notice_recipients(
            list(events), list(works), list(rows), self.source, self.history, repeated)
        self.assertEqual(events, before, "传入的事件不应被改")
        plain = [{key: value for key, value in item.items() if key != "notice_recipient"} for item in result]
        self.assertEqual(plain, list(before), "其余字段不应变化")
        return [item.get("notice_recipient") for item in result]

    def test_names_assignee_not_acceptor_or_deliverer(self):
        row = {"编号": "S1", "交办对象": "赵甲", "主责": "李丁", "承办": "孙丙", "验收": "钱乙", "裁决人": "钱乙"}
        given = event(["dispatch:S1"], talk(3))
        self.assertEqual(self.names(given, rows=[row]), ["赵甲"])
        del row["交办对象"]
        self.assertEqual(self.names(given, rows=[row]), [None])
        row["主办"] = "赵甲"
        self.assertEqual(self.names(given, rows=[row]), ["赵甲"])

    def test_filled_field_must_be_one_person(self):
        for value in ("赵甲、钱乙", "赵甲和钱乙", "设计组", "项目经理", "待定", "负责首页的人", "董事会", "委员会", "总裁", "待分配", "Demo", ["赵甲"]):
            with self.subTest(value=value):
                row = {"编号": "S1", "交办对象": value, "主办": "赵甲"}
                self.assertEqual(self.names(event(["dispatch:S1"]), rows=[row]), [None])

    def test_only_labelled_origin_link_identifies(self):
        cases = [
            ([("用户交办对话", 1), ("验收对话", 2), ("代交对话", 3)], "赵甲"),
            ([("原交办对话", 1)], "赵甲"),
            ([("交办说明", 1)], None),
            ([("协调对话", 1)], None),
            ([("用户交办对话", 1), ("原交办对话", 2)], None),
            ([("用户交办对话", 9)], None),
        ]
        for entries, expected in cases:
            links = [(name, f"codex://threads/{talk(number)}") for name, number in entries]
            for originals in ([{"名称": name, "链接": link} for name, link in links],
                              [f"[{name}]({link})" for name, link in links]):
                with self.subTest(originals=originals):
                    row = {"编号": "S1", "原件": originals}
                    self.assertEqual(self.names(event(["dispatch:S1"], talk(3)), rows=[row]), [expected])

    def test_direct_question_needs_one_matching_conversation(self):
        def work(*numbers):
            return {"id": "result:x", "number": None, "title": "首页",
                    "conversations": [{"id": talk(number)} for number in numbers]}

        self.assertEqual(self.names(event(conversation=talk(1))), ["赵甲"])
        linked = event(["result:x"], talk(1))
        self.assertEqual(self.names(linked, works=[work(1)]), ["赵甲"])
        for works in ([work(1, 2)], [work(2)], []):
            with self.subTest(works=works):
                self.assertEqual(self.names(linked, works=works), [None])
        self.assertEqual(self.names(event(conversation=talk(1), conversations=[talk(1), talk(2)])), [None])

    def test_forwarded_or_answered_for_others_is_not_direct(self):
        ask = event(conversation=talk(1))
        self.write_turns((1, "t1", "t1", 50, "userMessage"), (1, "t2", "别处的轮", 80, "userMessage"))
        self.assertEqual(self.names(ask, event(conversation=talk(1), second=60)), [None, "赵甲"])
        self.write_turns((1, "t1", "t1", 50, "agentMessage"))
        self.assertEqual(self.names(ask), [None])
        self.write_turns((1, "t1", "t1", 150, "userMessage"))
        self.assertEqual(self.names(ask), [None], "事件之后的交代不算")

    def test_several_works_must_agree(self):
        rows = [{"编号": "S1", "交办对象": "赵甲"}, {"编号": "S2", "主办": "赵甲"}, {"编号": "S3", "交办对象": "钱乙"}]
        cases = [(["S1", "S2"], "赵甲"), (["S1", "S3"], None), (["S1", "S9"], None)]
        for numbers, expected in cases:
            with self.subTest(numbers=numbers):
                given = event([f"dispatch:{number}" for number in numbers])
                self.assertEqual(self.names(given, rows=rows), [expected])
        self.assertEqual(self.names(event(["dispatch:S1"]), rows=[rows[0], dict(rows[0])]), [None], "同号两行不算单一")

    def test_only_codex_or_bare_ids_are_direct(self):
        def work(*ids):
            return {"id": "result:x", "conversations": [{"id": item} for item in ids]}

        bare, prefixed = talk(1), "codex:" + talk(1)
        for given in (bare, prefixed):
            for linked in (bare, prefixed):
                with self.subTest(given=given, linked=linked):
                    ask = event(["result:x"], given, conversations=[linked])
                    self.assertEqual(self.names(ask, works=[work(linked)]), ["赵甲"])
        for other in ("claude:" + bare, "codex://threads/" + bare, bare + " ", "不明"):
            with self.subTest(other=other):
                self.assertEqual(self.names(event(conversation=other)), [None])
                self.assertEqual(self.names(event(conversation=bare, conversations=[other])), [None])
                self.assertEqual(self.names(event(["result:x"], bare), works=[work(bare, other)]), [None])

    def test_user_message_must_come_before_event(self):
        early, late = event(conversation=talk(1), second=70), event(conversation=talk(1), second=81)
        older = (1, "t0", "t0", 10, "userMessage")
        self.write_turns(older, (1, "t1", "t1", 50, "userMessage", (START + 80) * 1000))
        self.assertEqual(self.names(early, late), [None, "赵甲"])
        for said in (None, 0, START + 60, "坏"):
            with self.subTest(said=said):
                self.write_turns(older, (1, "t1", "t1", 50, "userMessage", said))
                self.assertEqual(self.names(late), [None], "时间不可信就不署，也不往前找")
        for change in ("UPDATE thread_turns SET started_at = NULL WHERE turn_id = 't1'",
                       "ALTER TABLE thread_items RENAME COLUMN created_at_ms TO other"):
            with self.subTest(change=change):
                self.write_turns(older, (1, "t1", "t1", 50, "userMessage"))
                db = sqlite3.connect(self.history)
                db.execute(change)
                db.commit()
                db.close()
                self.assertEqual(self.names(late), [None])

    def test_origin_name_and_link_are_read_as_a_pair(self):
        link = f"codex://threads/{talk(1)}"
        for entry, expected in (
            ({"名称": "原交办对话", "链接": link, "备注": "验收对话"}, "赵甲"),
            ({"名称": "验收对话", "链接": link, "备注": "原交办对话"}, None),
            ({"名称": "原交办对话", "链接": "https://example.invalid/", "备注": link}, None),
        ):
            with self.subTest(entry=entry):
                row = {"编号": "S1", "原件": [entry]}
                self.assertEqual(self.names(event(["dispatch:S1"]), rows=[row]), [expected])

    def test_repeated_number_is_never_signed(self):
        def load(board, *rows):
            text = "window.JIAOBAN_DATA = " + json.dumps({"合成数据": False, "交办": rows}, ensure_ascii=False) + ";\n"
            self.source.write_text(text, encoding="utf-8")
            return board.read()

        first, second = {"编号": "S1", "交办对象": "赵甲"}, {"编号": "S1", "交办对象": "钱乙"}
        given = event(["dispatch:S1"])
        for pair in ((first, second), (second, first)):
            with self.subTest(pair=pair):
                board = work_items.Dispatches(self.source)
                rows = load(board, *pair)
                self.assertEqual([row["编号"] for row in rows], ["S1"], "任务列表仍只留第一条")
                self.assertEqual(work_items.parse_dispatch(self.source.read_text(encoding="utf-8")), rows)
                self.assertEqual(self.names(given, rows=rows, repeated=board.repeated), [None])
        rows = load(board, first)
        self.assertEqual(self.names(given, rows=rows, repeated=board.repeated), ["赵甲"], "改正后应恢复")
        load(board, first, second)
        self.source.unlink()
        self.assertEqual(board.read(), [])
        self.assertEqual(board.repeated, set(), "重号应随缓存清空")

    def test_roster_trusts_only_plain_names_in_people_area(self):
        ask = event(conversation=talk(1))
        for text in ("回主对话", "首页项目", "值班经理", "赵甲正在整理首页"):
            with self.subTest(text=text):
                self.write_page(person(1, text))
                self.assertEqual(self.names(ask), [None])
        self.write_page(person(1, "赵甲") + person(1, "钱乙"))
        self.assertEqual(self.names(ask), [None], "同一对话两个名字算冲突")
        self.write_page("", outside=person(1, "赵甲"))
        self.assertEqual(self.names(ask), [None], "人员区外的链接不算")
        self.write_page(person(1, "赵甲"))
        real = self.page.rename(self.page.with_name("别处.html"))
        try:
            self.page.symlink_to(real)
        except OSError:
            return  # 这台机器不让建符号链接
        self.assertEqual(self.names(ask), [None], "符号链接不读")

    def test_missing_or_broken_sources_keep_given_names(self):
        rows = [{"编号": "S1", "交办对象": "赵甲"}]
        events = [event(["dispatch:S1"]), event(conversation=talk(1))]
        self.assertEqual(self.names(*events, rows=rows), ["赵甲", "赵甲"])
        self.history.write_text("坏", encoding="utf-8")
        self.assertEqual(self.names(*events, rows=rows), ["赵甲", None])
        self.history.unlink()
        self.assertEqual(self.names(*events, rows=rows), ["赵甲", None])
        self.write_turns((1, "t1", "t1", 50, "userMessage"))
        for source in (self.source.with_name("别的.js"), None):
            with mock.patch.object(self, "source", source):
                self.assertEqual(self.names(*events, rows=rows), ["赵甲", None])
        self.page.unlink()
        self.assertEqual(self.names(*events, rows=rows), ["赵甲", None])

    def test_one_bad_event_does_not_block_others(self):
        rows = [{"编号": "S1", "交办对象": "赵甲"}]
        self.assertEqual(self.names({"id": "坏", "works": 3}, event(["dispatch:S1"]), rows=rows), [None, "赵甲"])

    def test_history_checks_are_capped_newest_first(self):
        with mock.patch.object(work_items, "_NOTICE_CHECKS", 1):
            found = self.names(event(conversation=talk(1)), event(conversation=talk(1), second=200))
        self.assertEqual(found, [None, "赵甲"])


if __name__ == "__main__":
    unittest.main()
