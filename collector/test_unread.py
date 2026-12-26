import contextlib
import copy
import sqlite3
import tempfile
import unittest
from pathlib import Path

import collector

TITLE = "同一标题"

TURNS = (
    ("parent", "p1"),
    ("parent", "shared"),
    ("child", "c1"),
    ("child", "c2"),
    ("child", "c3"),
    ("child", "shared"),
    ("research", "r1"),
    ("other", "o1"),
    # 空串编号的脏数据，用来证明空值是靠判定挡下，而不是碰巧查不到。
    ("", "p1"),
    ("parent", ""),
)

ITEMS = (
    ("parent", "p1", "userMessage"),
    ("parent", "p1", "agentMessage"),
    ("child", "c1", "agentMessage"),
    ("child", "c2", "agentMessage"),
    ("child", "c3", "userMessage"),
    ("child", "c3", "agentMessage"),
    ("child", "shared", "agentMessage"),
    ("research", "r1", "reasoning"),
    ("research", "r1", "webSearch"),
    ("research", "r1", "agentMessage"),
    ("other", "o1", "agentMessage"),
)


def make_history(path, change=None):
    """建一份合成历史库；change 是建好后再执行的一条改动。"""
    with contextlib.closing(sqlite3.connect(str(path))) as db:
        db.execute("CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT)")
        db.execute("CREATE TABLE thread_items (thread_id TEXT, turn_id TEXT, item_type TEXT)")
        db.executemany("INSERT INTO thread_turns VALUES (?, ?)", TURNS)
        db.executemany("INSERT INTO thread_items VALUES (?, ?, ?)", ITEMS)
        if change:
            db.execute(change)
        db.commit()
    return path


class SubagentReplyTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.history = make_history(self.folder / "history.sqlite")

    def run_case(self, history=None, thread_id="child", parent="parent", turn_id="c1",
                 root="p1", turn_thread=None, turn_status="completed", **task_fields):
        """默认是一个已确认的子轮，各用例只改需要的字段；返回调用前后的三份字典。"""
        thread = {"id": thread_id, "title": TITLE, "attached_thread_parent_id": parent}
        turn = {
            "thread_id": thread_id if turn_thread is None else turn_thread,
            "turn_id": turn_id,
            "root_turn_id": root,
            "status": turn_status,
        }
        task = {
            "id": "task-1",
            "title": TITLE,
            "lane": "answers",
            "reason": "合成原因",
            "needs_you": False,
            "status": "done",
            "unread": True,
            "count": 3,
        }
        task.update(task_fields)
        after = (thread, turn, task)
        before = copy.deepcopy(after)
        collector.drop_subagent_reply_lane(history or self.history, *after)
        return before, after

    def assert_kept(self, **case):
        before, after = self.run_case(**case)
        self.assertEqual(before, after)

    def assert_filtered(self, **case):
        """只少 lane 与 reason，其余字段和另外两份字典都不变。"""
        before, after = self.run_case(**case)
        del before[2]["lane"], before[2]["reason"]
        self.assertEqual(before, after)

    def test_confirmed_child_turns(self):
        """确认子轮：普通与深研究两类，answers 与猜问的 attention 都过滤。"""
        for thread_id, turn_id in (("child", "c1"), ("research", "r1")):
            for lane in ("answers", "attention"):
                with self.subTest(thread_id=thread_id, lane=lane):
                    self.assert_filtered(thread_id=thread_id, turn_id=turn_id, lane=lane)

    def test_same_title(self):
        """父与子同标题：子轮过滤，主对话最终报告保留。"""
        self.assert_filtered()
        for root in ("p1", None):
            with self.subTest(root=root):
                self.assert_kept(thread_id="parent", parent=None, turn_id="p1", root=root)

    def test_attachment_alone(self):
        """仅附挂：没有父轮证据就保留。"""
        for root in (None, "o1", "gone"):
            with self.subTest(root=root):
                self.assert_kept(thread_id="other", turn_id="o1", root=root)

    def test_required_items(self):
        """真实决策、出错、进行中和其他 lane 一律保留。"""
        cases = (
            {"lane": "attention", "needs_you": True},
            {"lane": "answers", "needs_you": True},
            {"lane": "attention", "status": "waiting"},
            {"lane": "attention", "status": "failed"},
            {"lane": "answers", "status": "working"},
            {"turn_status": "failed"},
            {"turn_status": "inProgress"},
            {"turn_status": None},
            {"lane": "running"},
            {"lane": "reminders"},
            {"lane": None},
        )
        for case in cases:
            with self.subTest(**case):
                self.assert_kept(**case)

    def test_later_own_turns(self):
        """子会话后续自主轮：根轮是本轮、子会话前一轮或空，都保留。"""
        for root in ("c2", "c1", None):
            with self.subTest(root=root):
                self.assert_kept(turn_id="c2", root=root)

    def test_direct_user_message(self):
        """子轮里用户直接发言则保留，同一会话的其他子轮不受影响。"""
        self.assert_kept(turn_id="c3")
        self.assert_filtered(turn_id="c1")

    def test_wrong_or_missing_parent(self):
        """错父、父缺失、父编号为空、根轮在祖父会话，都保留。"""
        for parent in ("other", "gone", None, ""):
            with self.subTest(parent=parent):
                self.assert_kept(parent=parent)
        self.assert_kept(thread_id="research", parent="child", turn_id="r1", root="p1")

    def test_self_reference(self):
        """同号自环：两例在库里都能命中，只靠编号相同挡下。"""
        self.assert_kept(parent="child", root="c2")
        self.assert_kept(turn_id="shared", root="shared")

    def test_empty_ids(self):
        """四个编号任一为空都保留。"""
        for name in ("thread_id", "parent", "turn_id", "root"):
            for value in (None, ""):
                with self.subTest(name=name, value=value):
                    self.assert_kept(**{name: value})

    def test_turn_from_another_thread(self):
        """本轮不属于当前会话时保留。"""
        self.assert_kept(turn_thread="other")

    def test_missing_tables_columns_or_rows(self):
        """缺表、缺列或父轮无记录都保留。"""
        changes = (
            "DROP TABLE thread_turns",
            "DROP TABLE thread_items",
            "ALTER TABLE thread_turns RENAME COLUMN thread_id TO gone",
            "ALTER TABLE thread_turns RENAME COLUMN turn_id TO gone",
            "ALTER TABLE thread_items RENAME COLUMN thread_id TO gone",
            "ALTER TABLE thread_items RENAME COLUMN turn_id TO gone",
            "ALTER TABLE thread_items RENAME COLUMN item_type TO gone",
            "DELETE FROM thread_turns",
        )
        for number, change in enumerate(changes):
            with self.subTest(change=change):
                history = make_history(self.folder / f"changed-{number}.sqlite", change)
                self.assert_kept(history=history)

    def test_unreadable_history(self):
        """历史文件不存在、不是数据库或是空库，无法查实就保留。"""
        garbage = self.folder / "garbage.sqlite"
        garbage.write_bytes(b"not a database\n" * 100)
        blank = self.folder / "blank.sqlite"
        blank.touch()
        for history in (self.folder / "absent.sqlite", garbage, blank):
            with self.subTest(history=history.name):
                self.assert_kept(history=history)

    def test_child_without_items(self):
        """子本轮没有任何条目时，父轮查实即过滤（见文首边界）。"""
        history = make_history(self.folder / "no-items.sqlite", "DELETE FROM thread_items")
        self.assert_filtered(history=history)

    def test_ids_are_bound(self):
        """编号按参数绑定，不拼进查询。"""
        self.assert_kept(root="x' OR '1'='1")


if __name__ == "__main__":
    unittest.main()
