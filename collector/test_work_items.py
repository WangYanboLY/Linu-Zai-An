"""Synthetic conversations only: nothing here opens a real session, database or dispatch list."""

import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest

from collector import Collector, now_ms
import triage
from work_items import asks_user, check_mark, checkpoint_line, digest, embedded_calls, explicit_refs, linked_conversation, \
    parse_dispatch

THREAD = "00000000-0000-4000-8000-{:012d}"
PROJECT_LINK = "https://claude.ai/epitaxy/project/chan_Demo1?thread=cmsg_Demo2"


def stamp(at):
    return dt.datetime.fromtimestamp(at / 1000, dt.timezone.utc).isoformat().replace("+00:00", "Z")


class Desk:
    """A made-up Mac: Codex threads, Claude sessions and a dispatch list in one folder."""

    def __init__(self, directory):
        self.root = Path(directory)
        self.now = now_ms()
        self.codex, self.claude, self.desktop = (self.root / name for name in ("codex", "claude", "desktop"))
        for folder in (self.codex, self.claude / "sessions", self.claude / "projects" / "demo", self.desktop):
            folder.mkdir(parents=True)
        with sqlite3.connect(self.codex / "state_5.sqlite") as state:
            state.execute("CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, name TEXT, agent_path TEXT, source TEXT, "
                          "thread_source TEXT, updated_at INTEGER, updated_at_ms INTEGER, archived INTEGER, rollout_path TEXT)")
            state.execute("CREATE TABLE thread_spawn_edges (parent_thread_id TEXT, child_thread_id TEXT)")
        with sqlite3.connect(self.codex / "thread_history_1.sqlite") as history:
            history.execute("CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, status TEXT, started_at INTEGER, "
                            "completed_at INTEGER, duration_ms INTEGER, error_json TEXT, final_agent_item_id TEXT, "
                            "rollout_ordinal INTEGER)")
            history.execute("CREATE TABLE thread_items (thread_id TEXT, turn_id TEXT, item_id TEXT, rollout_ordinal INTEGER, "
                            "item_type TEXT, created_at_ms INTEGER, updated_at_ordinal INTEGER, item_json TEXT, "
                            "started_at_ms INTEGER, completed_at_ms INTEGER)")
        self.ordinal = 0
        self.dispatch = self.root / "数据.js"
        self.restart()

    def restart(self):
        self.collector = Collector(home=self.root / "out", codex_home=self.codex, claude_home=self.claude,
                                   desktop_home=self.desktop, dispatch_file=self.dispatch)

    def poll(self):
        self.collector.snapshot()
        if self.collector.work_error:
            raise AssertionError(self.collector.work_error)
        value = json.loads((self.root / "out" / "work.json").read_text(encoding="utf-8"))
        self.works = {work["id"]: work for work in value["works"]}
        self.events = value["events"]
        return value

    def rows(self, *rows, synthetic=False):
        self.dispatch.write_text("window.JIAOBAN_DATA = " + json.dumps(
            {"合成数据": synthetic, "交办": list(rows)}, ensure_ascii=False) + ";\n", encoding="utf-8")

    # Codex

    def thread(self, number, cwd="/demo/alpha", source="user", title="合成对话", child=False):
        key = THREAD.format(number)
        with sqlite3.connect(self.codex / "state_5.sqlite") as state:
            state.execute("INSERT INTO threads VALUES (?,?,?,?,NULL,'vscode',?,?,?,0,?)",
                          (key, cwd, title, None, source, self.now // 1000, self.now, str(self.codex / (key + ".jsonl"))))
            if child:
                state.execute("INSERT INTO thread_spawn_edges VALUES ('parent', ?)", (key,))
        self.turn(number, "inProgress")
        return "codex:" + key

    def turn(self, number, status, at=None):
        key, self.ordinal = THREAD.format(number), self.ordinal + 1
        with sqlite3.connect(self.codex / "thread_history_1.sqlite") as history:
            history.execute("DELETE FROM thread_turns WHERE thread_id = ?", (key,))
            history.execute("INSERT INTO thread_turns VALUES (?,'turn',?,?,?,1000,NULL,NULL,?)",
                            (key, status, (self.now - 600_000) // 1000,
                             (at or self.now) // 1000 if status != "inProgress" else None, self.ordinal))

    def item(self, number, value, ago=60_000):
        self.ordinal += 1
        at = self.now - ago
        with sqlite3.connect(self.codex / "thread_history_1.sqlite") as history:
            history.execute("INSERT INTO thread_items VALUES (?,'turn',?,?,?,?,?,?,?,?)",
                            (THREAD.format(number), value.get("id", str(self.ordinal)), self.ordinal, value["type"], at,
                             self.ordinal, json.dumps(value, ensure_ascii=False), at, at))

    def told(self, number, text, ago=300_000):
        self.item(number, {"type": "userMessage", "content": [{"type": "text", "text": text}]}, ago)

    def ready(self, number, summary="交付已备好", ready=True, ago=60_000):
        self.item(number, {"type": "mcpToolCall", "id": "up{}".format(self.ordinal), "tool": "update_up_next",
                           "status": "completed", "arguments": {"result_ready": ready, "history_summary": summary}}, ago)

    def rollout(self, number, *events):
        with (self.codex / (THREAD.format(number) + ".jsonl")).open("a", encoding="utf-8") as handle:
            for ago, kind, payload in events:
                handle.write(json.dumps({"timestamp": stamp(self.now - ago), "type": kind, "payload": payload},
                                        ensure_ascii=False) + "\n")

    def codex_plan(self, number, call, ago, *steps):
        self.rollout(number, (ago, "response_item", {
            "type": "function_call", "name": "update_plan", "call_id": call,
            "arguments": json.dumps({"plan": [{"step": text, "status": status} for text, status in steps]})}))

    # Claude Code

    def session(self, name, status="busy", waiting=None):
        value = {"pid": os.getpid(), "sessionId": name, "cwd": "/demo/beta", "entrypoint": "cli", "status": status,
                 "statusUpdatedAt": self.now - 30_000}
        if waiting:
            value["waitingFor"] = waiting
        (self.claude / "sessions" / (name + ".json")).write_text(json.dumps(value))
        (self.claude / "projects" / "demo" / (name + ".jsonl")).touch()
        return "claude-code:" + name

    def claude_event(self, name, kind, ago, content, stop=None, **extra):
        value = {"type": kind, "timestamp": stamp(self.now - ago), "message": {"role": kind, "content": content}, **extra}
        if stop:
            value["message"]["stop_reason"] = stop
        with (self.claude / "projects" / "demo" / (name + ".jsonl")).open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(value, ensure_ascii=False) + "\n")

    def tool(self, name, tool, call, inputs, ago=60_000, **extra):
        self.claude_event(name, "assistant", ago, [{"type": "tool_use", "id": call, "name": tool, "input": inputs}],
                          "tool_use", **extra)

    def todos(self, name, call, *steps, ago=60_000, **extra):
        self.tool(name, "TodoWrite", call, {"todos": [{"content": text, "status": status, "activeForm": "正在" + text}
                                                      for text, status in steps]}, ago, **extra)

    def ended(self, name, text="好了", ago=30_000, **extra):
        self.claude_event(name, "assistant", ago, [{"type": "text", "text": text}], "end_turn", **extra)


def row(number="DEMO-03", **values):
    return {"编号": number, "项目": "合成项目", "事项": "整理图表", "主责": "甲", "承办": "乙", "状态": "在办", **values}


class ParsingTests(unittest.TestCase):
    def test_the_dispatch_list_is_strict_json_and_never_synthetic(self):
        def parse(body):
            return parse_dispatch("window.JIAOBAN_DATA = " + body)
        self.assertEqual(len(parse('{"合成数据": false, "交办": [{"编号": "A-1"}, {"编号": "A-1"}, {"项目": "无编号"}]};')), 1)
        self.assertIsNone(parse('{"合成数据": true, "交办": []};'))
        self.assertIsNone(parse('{"合成数据": 0, "交办": []};'))
        self.assertIsNone(parse('{"交办": []};'))
        self.assertIsNone(parse('{合成数据: false, 交办: []};'))
        self.assertIsNone(parse('{"合成数据": false, "交办": []}; alert(1);'))
        self.assertIsNone(parse('{"合成数据": false, "交办": [], "x": NaN};'))
        self.assertIsNone(parse_dispatch('{"合成数据": false, "交办": []}'))

    def test_links_name_a_conversation_only_when_they_are_exact(self):
        thread = THREAD.format(7)
        self.assertEqual(linked_conversation("codex://threads/" + thread)[0], "codex:" + thread)
        self.assertEqual(linked_conversation(PROJECT_LINK)[0], "claude-project:cmsg_Demo2")
        self.assertEqual(linked_conversation(PROJECT_LINK + "&tab=1")[2], PROJECT_LINK)
        local = "local_" + thread
        self.assertEqual(linked_conversation("claude://code/continue?session=" + local, {"s": {"local_id": local}})[0],
                         "claude-code:s")
        for bad in ("https://claude.ai/epitaxy/project/chan_Demo1", "https://claude.ai.evil.test/chat/" + thread,
                    "http://claude.ai/chat/" + thread, PROJECT_LINK + "&thread=cmsg_Other",
                    "https://claude.ai/epitaxy/project/chan_Demo1?thread=other", "file:///tmp/a", "codex://threads/x", None):
            self.assertIsNone(linked_conversation(bad), bad)

    def test_only_an_explicit_hand_over_is_a_checkpoint(self):
        for text in ("进展如下\n请主上决策：用甲还是乙", "**请你确认**：方案乙", "CHECKPOINT: 图已出", "需要你批准部署"):
            self.assertIsNotNone(checkpoint_line(text), text)
        for text in ("要我继续吗？", "已交陆准验收", "不必请主上确认", "等你确认后我再继续别的", "请陆准确认", "待副官验收"):
            self.assertIsNone(checkpoint_line(text), text)
        self.assertTrue(asks_user("阻点：待主上裁决预算"))
        for text in ("待副官验收", "无需请主上确认", "已请主上确认", "等同事答复", None):
            self.assertFalse(asks_user(text), text)

    def test_weak_mentions_are_not_references(self):
        self.assertEqual(explicit_refs("交办 DEMO-03，整理图表"), ["ref:DEMO-03"])
        self.assertEqual(explicit_refs("沿用 PET-021", ["PET-02"]), ["id:PET-021"])
        self.assertEqual(explicit_refs("整理图表"), [])
        self.assertEqual(explicit_refs(" ".join("AB-{}".format(n) for n in range(9))), [])
        self.assertEqual(explicit_refs("交付物：/demo/out/图.txt"), ["file:/demo/out/图.txt"])

    def assert_deliverable_refs(self, text, expected):
        # 第二遍运行同一份函数代码，只在复制出来的全局命名空间里把 os 换成 None。
        # 解析若又依赖 os.path，在 Mac 上也会立即报错；真正的 os 和被测模块都不变。
        import types

        without_os = types.FunctionType(
            explicit_refs.__code__,
            {**explicit_refs.__globals__, "os": None},
            argdefs=explicit_refs.__defaults__,
        )
        for label, refs in (("host", explicit_refs), ("without os", without_os)):
            with self.subTest(text=text, run=label):
                self.assertEqual(refs(text), expected)

    def test_deliverable_identity_keeps_chinese_and_spaces(self):
        self.assert_deliverable_refs(
            "交付物：/demo/项目 资料/结果 图.txt",
            ["file:/demo/项目 资料/结果 图.txt"],
        )

    def test_deliverable_identity_resolves_dot_segments(self):
        for path, expected in (
            ("/demo/./out/图.txt", "/demo/out/图.txt"),
            ("/demo/out/../图.txt", "/demo/图.txt"),
        ):
            self.assert_deliverable_refs("交付物：" + path, ["file:" + expected])

    def test_deliverable_identity_needs_depth_and_extension(self):
        for path in ("/图.txt", "/demo/../图.txt", "/demo/out/结果", "/demo/out.d/结果"):
            self.assert_deliverable_refs("交付物：" + path, [])

    def test_deliverable_identity_ignores_windows_paths(self):
        for path in (
            r"C:\demo\out\图.txt",
            "C:/demo/out/图.txt",
            r"\\server\share\图.txt",
            r"/demo\out\图.txt",
        ):
            self.assert_deliverable_refs("交付物：" + path, [])

    def test_a_plan_inside_a_script_is_read_as_data(self):
        found = embedded_calls('await tools.update_plan({plan: [{step: "画图", status: "pending"}]});'.replace("'", '"'), "update_plan")
        self.assertEqual(found, [{"plan": [{"step": "画图", "status": "pending"}]}])
        self.assertEqual(embedded_calls("update_plan({plan: build()})", "update_plan"), [])


@unittest.skipIf(os.name == "nt", "work items are a Mac feature")
class WorkTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.desk = Desk(folder.name)

    def kinds(self):
        return sorted(event["kind"] for event in self.desk.events)

    def links(self, work):
        return {link["id"] for link in self.desk.works[work]["conversations"]}

    def test_work_and_conversations_are_many_to_many_across_platforms_and_projects(self):
        desk = self.desk
        gpt, claude = desk.thread(1), desk.session("s1")
        project = "claude-project:cmsg_Demo2"
        desk.rows(row("DEMO-03", 原件=[{"名称": "线程", "链接": PROJECT_LINK}]), row("DEMO-04", 项目="另一项目"))
        desk.told(1, "交办 DEMO-03，整理图表；顺带看 DEMO-04")
        desk.claude_event("s1", "user", 200_000, "请接手 DEMO-03")
        desk.poll()
        self.assertEqual(self.links("dispatch:DEMO-03"), {gpt, claude, project})
        self.assertEqual(self.links("dispatch:DEMO-04"), {gpt})
        self.assertEqual(desk.works["dispatch:DEMO-04"]["project"], "另一项目")
        self.assertEqual(desk.works["dispatch:DEMO-03"]["state"], "running")

    def test_a_link_alone_never_means_running(self):
        self.desk.thread(1)
        self.desk.rows(row(原件=[{"名称": "a", "链接": PROJECT_LINK}, {"名称": "b", "链接": "codex://threads/" + THREAD.format(1)}]))
        self.desk.poll()
        self.assertEqual(self.desk.works["dispatch:DEMO-03"]["state"], "open")
        self.assertEqual(len(self.links("dispatch:DEMO-03")), 2)

    def test_same_title_project_or_name_does_not_join_work(self):
        desk = self.desk
        for number in (1, 2):
            desk.thread(number, title="整理图表")
            desk.codex_plan(number, "call{}".format(number), 60_000, ("画图", "in_progress"), ("核对", "pending"))
        desk.poll()
        self.assertEqual(len(desk.works), 2)
        self.assertTrue(all(len(work["conversations"]) == 1 for work in desk.works.values()))

    def test_unregistered_work_shows_steps_and_joins_on_an_explicit_deliverable(self):
        desk = self.desk
        gpt, claude = desk.thread(1), desk.session("s1")
        desk.told(1, "做一版\n交付物：/demo/out/report.txt")
        desk.poll()
        self.assertEqual(desk.works, {})
        desk.claude_event("s1", "user", 200_000, "补数据\n交付物：/demo/out/report.txt")
        desk.todos("s1", "t1", ("清洗", "completed"), ("制表", "in_progress"))
        desk.poll()
        (work,) = desk.works.values()
        self.assertEqual({link["id"] for link in work["conversations"]}, {gpt, claude})
        self.assertEqual((work["completed"], work["total"], work["stage"]), (1, 2, "正在制表"))

    def test_claude_task_tools_are_counted(self):
        desk = self.desk
        desk.session("s1")
        for number in ("1", "2"):
            desk.tool("s1", "TaskCreate", "c" + number, {"subject": "步骤" + number}, 90_000)
            desk.claude_event("s1", "user", 80_000, [{"type": "tool_result", "tool_use_id": "c" + number,
                                                      "content": "Task #{} created successfully".format(number)}])
        desk.tool("s1", "TaskUpdate", "u1", {"taskId": "1", "status": "completed"}, 70_000)
        desk.poll()
        (work,) = desk.works.values()
        self.assertEqual((work["completed"], work["total"]), (1, 2))

    def test_an_ordinary_ending_is_silent(self):
        desk = self.desk
        desk.thread(1)
        desk.told(1, "解释一下这个概念")
        desk.item(1, {"type": "agentMessage", "id": "A", "phase": "final_answer", "text": "很长的回答。" * 500 + "要我继续吗？"})
        desk.turn(1, "completed")
        desk.session("s1", "idle")
        desk.claude_event("s1", "user", 90_000, "随便聊聊")
        desk.ended("s1", "说完了。还想看别的吗？")
        desk.poll()
        self.assertEqual(desk.events, [])

    def test_a_running_thread_can_reach_a_checkpoint(self):
        desk = self.desk
        gpt = desk.thread(1)
        desk.told(1, "交办 DEMO-03，整理图表")
        question = {"type": "agentMessage", "id": "A", "phase": "final_answer", "delivery": "async", "text": "",
                    "questions": [{"title": "请确认是否采用方案乙", "options": None}]}
        desk.item(1, question)
        desk.poll()
        (work,), (event,) = desk.works.values(), desk.events
        self.assertEqual((work["state"], work["number"]), ("running", "DEMO-03"))
        self.assertEqual((event["kind"], event["conversation"], event["works"]), ("question", gpt, [work["id"]]))
        desk.restart()
        desk.poll()
        self.assertEqual([again["id"] for again in desk.events], [event["id"]])
        desk.turn(1, "completed")
        desk.poll()
        self.assertEqual([again["id"] for again in desk.events], [event["id"]])
        desk.item(1, {**question, "id": "B", "questions": [{"title": "再确认配色", "options": None}]}, 50_000)
        desk.poll()
        self.assertEqual(len({again["id"] for again in desk.events}), 2)
        desk.told(1, "用方案乙，配色照旧，继续", 40_000)
        desk.poll()
        self.assertEqual(desk.events, [])

    def test_a_ready_result_calls_once_while_the_thread_runs(self):
        desk = self.desk
        desk.thread(1)
        desk.told(1, "做一张图")
        desk.ready(1, ready=False, ago=100_000)
        desk.poll()
        (work,) = desk.works.values()
        self.assertEqual((work["state"], desk.events), ("running", []))
        desk.ready(1, ago=90_000)
        desk.ready(1, ago=80_000)
        desk.poll()
        (event,) = desk.events
        self.assertEqual((event["kind"], desk.works[work["id"]]["state"]), ("ready", "running"))
        desk.turn(1, "completed")
        desk.restart()
        desk.poll()
        self.assertEqual([again["id"] for again in desk.events], [event["id"]])
        self.assertEqual(desk.works[work["id"]]["state"], "done")
        desk.ready(1, "第二版备好", ago=10_000)
        desk.poll()
        self.assertNotEqual(desk.events[0]["id"], event["id"])

    def test_a_ready_result_for_an_open_dispatch_is_internal(self):
        desk = self.desk
        desk.thread(1)
        desk.told(1, "交办 DEMO-03，整理图表")
        desk.ready(1)
        desk.rows(row(提交时刻=stamp(desk.now), 验收="陆准", 状态="待验"))
        desk.poll()
        self.assertEqual(desk.events, [])
        desk.rows(row(提交时刻=stamp(desk.now), 验收="陆准", 状态="已验收", 验收时刻=stamp(desk.now)))
        desk.poll()
        self.assertEqual(self.kinds(), ["done"])

    def test_children_schedules_and_sidechains_do_not_call(self):
        desk = self.desk
        desk.thread(1, child=True)
        desk.thread(2, source="automation")
        for number in (1, 2):
            desk.told(number, "做一张图")
            desk.ready(number)
            desk.item(number, {"type": "agentMessage", "id": "Q", "text": "请主上决策：甲或乙", "questions": [{"title": "甲还是乙？"}]})
        desk.session("s1")
        desk.todos("s1", "t1", ("子步骤", "completed"), isSidechain=True)
        desk.ended("s1", "请主上确认", isSidechain=True)
        desk.poll()
        self.assertEqual(desk.events, [])

    def test_a_finished_plan_calls_when_its_turn_ends(self):
        desk = self.desk
        desk.session("s1")
        desk.claude_event("s1", "user", 200_000, "把三张表合并成一张")
        desk.todos("s1", "t1", ("读取", "completed"), ("合并", "in_progress"), ago=90_000)
        desk.ended("s1", "先停一下", 85_000)
        desk.poll()
        self.assertEqual(desk.events, [])
        desk.todos("s1", "t2", ("读取", "completed"), ("合并", "completed"), ago=60_000)
        desk.poll()
        self.assertEqual(desk.events, [])
        desk.ended("s1")
        desk.poll()
        (event,) = desk.events
        self.assertEqual(event["kind"], "done")
        # New work in the same conversation is a work item of its own.
        desk.claude_event("s1", "user", 20_000, "另外给网站换一个首页标题")
        desk.todos("s1", "t3", ("改标题", "in_progress"), ("截图核对", "pending"), ago=10_000)
        desk.poll()
        self.assertEqual(sorted(work["state"] for work in desk.works.values()), ["done", "running"])
        self.assertEqual([again["id"] for again in desk.events], [event["id"]])

    def test_new_work_in_the_thread_of_an_accepted_dispatch_is_separate(self):
        desk = self.desk
        gpt = desk.thread(1)
        desk.rows(row(状态="已验收", 验收="陆准", 验收时刻=stamp(desk.now - 200_000),
                      原件=[{"名称": "线程", "链接": "codex://threads/" + THREAD.format(1)}]))
        desk.told(1, "交办 DEMO-03，整理图表", 400_000)
        desk.told(1, "现在做一件新的事情，画封面", 100_000)
        desk.codex_plan(1, "call1", 60_000, ("起草", "in_progress"), ("定稿", "pending"))
        desk.poll()
        old = desk.works.pop("dispatch:DEMO-03")
        (new,) = desk.works.values()
        self.assertEqual((old["state"], new["state"]), ("done", "running"))
        self.assertEqual({link["id"] for link in old["conversations"] + new["conversations"]}, {gpt})

    def test_a_dispatch_calls_the_user_only_when_it_is_addressed_to_them(self):
        desk = self.desk
        for quiet in (row(状态="待验", 验收="陆准", 提交时刻=stamp(desk.now)), row(阻点="等同事答复"), row(退补="补图例"),
                      row(记录=[{"时刻": stamp(desk.now), "人": "乙", "事": "已交陆准"}])):
            desk.rows(quiet)
            desk.poll()
            self.assertEqual(desk.events, [], quiet)
        blocked = row(阻点="待主上裁决用甲或乙")
        desk.rows(blocked)
        desk.poll()
        (event,) = desk.events
        self.assertEqual((event["kind"], event["works"]), ("decision", ["dispatch:DEMO-03"]))
        desk.rows({**blocked, "记录": [{"时刻": stamp(desk.now), "人": "乙", "事": "另补一张图"}]})
        desk.poll()
        self.assertEqual(desk.events[0]["id"], event["id"])
        desk.rows(blocked, synthetic=True)
        desk.poll()
        self.assertEqual((desk.works, desk.events), ({}, []))

    def test_an_undated_request_from_before_the_first_look_is_old(self):
        desk = self.desk
        desk.rows(row(阻点="待主上裁决用甲或乙"))
        desk.poll()
        self.assertEqual(desk.events[0]["at"], "1970-01-01T00:00:00Z")
        desk.rows(row(阻点="待主上裁决新的事项"))
        desk.poll()
        self.assertGreater(desk.events[0]["at"], "2020")

    def test_ratios_need_a_real_total(self):
        desk = self.desk
        desk.rows(row("A-1", 已完成量=3, 总量=9), row("A-2", 已完成量=3), row("A-3", 已完成量=9, 总量=3), row("A-4", 已完成量=0, 总量=0))
        desk.poll()
        self.assertEqual([(work["completed"], work["total"]) for work in desk.works.values()], [(3, 9)] + [(None, None)] * 3)

    def test_a_real_approval_calls_without_any_work_item(self):
        desk = self.desk
        claude = desk.session("s1", "waiting", "permission prompt")
        desk.poll()
        (event,) = desk.events
        self.assertEqual((event["kind"], event["conversation"], event["works"]), ("approval", claude, []))

    def test_a_question_that_blocks_claude_is_one_event(self):
        desk = self.desk
        desk.session("s1", "waiting", "input needed")
        desk.tool("s1", "AskUserQuestion", "q1", {"questions": [{"question": "用甲还是乙？"}]})
        desk.poll()
        self.assertEqual(self.kinds(), ["question"])
        desk.claude_event("s1", "user", 10_000, [{"type": "tool_result", "tool_use_id": "q1", "content": "甲"}])
        desk.session("s1")
        desk.poll()
        self.assertEqual(desk.events, [])

    def test_messages_are_not_kept(self):
        desk = self.desk
        desk.thread(1)
        desk.told(1, "交办 DEMO-03，这句私话不该留下")
        desk.item(1, {"type": "agentMessage", "id": "A", "text": "这段正文也不该留下"})
        desk.ready(1, "这条摘要也不该留下")
        desk.poll()
        kept = "".join(path.read_text(encoding="utf-8") for path in (desk.root / "out").glob("work*.json"))
        self.assertNotIn("不该留下", kept)
        self.assertEqual((desk.root / "out" / "work-scan.json").stat().st_mode & 0o077, 0)

    def test_a_long_transcript_is_read_from_near_its_end_and_only_once(self):
        desk = self.desk
        desk.session("s1")
        path = desk.claude / "projects" / "demo" / "s1.jsonl"
        with path.open("w") as handle:
            for _ in range(10):
                handle.write('{"filler":"' + "x" * 999_000 + '"}\n')
        desk.todos("s1", "t1", ("甲", "in_progress"), ("乙", "pending"))
        desk.poll()
        self.assertEqual(len(desk.works), 1)
        state = desk.collector.work_items.conversations["claude-code:s1"]
        self.assertEqual(state["offset"], path.stat().st_size)

    def test_trouble_with_work_items_leaves_the_conversations_alone(self):
        self.desk.thread(1)
        self.desk.collector.work_items.update = lambda *_: 1 / 0
        self.assertEqual(len(self.desk.collector.snapshot()["tasks"]), 1)
        self.assertTrue(self.desk.collector.work_error)

    def test_a_guess_is_not_marked_as_a_real_request(self):
        desk = self.desk
        desk.thread(1)
        desk.turn(1, "failed")
        task, = desk.collector.snapshot()["tasks"]
        self.assertEqual((task["lane"], task.get("needs_you")), ("attention", True))
        self.assertEqual(desk.poll()["events"], [])


Q1 = "请用户确认 Q1 用蓝还是绿"


@unittest.skipIf(os.name == "nt", "work items are a Mac feature")
class CheckpointTests(unittest.TestCase):
    """One request about one work item calls once, whoever repeats it and in whatever form."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.desk = Desk(folder.name)
        self.rung = []

    def poll(self, restart=False):
        """Poll the way the app does: an event calls the first time its id turns up."""
        if restart:
            self.desk.restart()
        self.desk.poll()
        ids = [event["id"] for event in self.desk.events]
        self.assertEqual(len(ids), len(set(ids)))
        new = [event for event in self.desk.events if event["id"] not in {old["id"] for old in self.rung}]
        self.rung += new
        return new

    def card(self, number, title=Q1, call="A1", ago=200_000):
        self.desk.item(number, {"type": "agentMessage", "id": call, "phase": "final_answer", "delivery": "async", "text": "",
                                "questions": [{"title": title, "options": None}]}, ago)

    def case(self, *more, **values):
        self.desk.rows(row("CASE-01", **values), row("CASE-02", 状态="已验收", 验收="陆准",
                                                      验收时刻=stamp(self.desk.now - 900_000)), *more)

    def pair(self, a="交办 CASE-01，画主图", b="请接手 CASE-01"):
        """Codex A and Claude B on the same dispatch."""
        desk = self.desk
        self.case()
        self.a, self.b = desk.thread(1), desk.session("b")
        desk.told(1, a, 500_000)
        desk.claude_event("b", "user", 500_000, b)

    def needs(self, name, text, ago, replied=None):
        folder = self.desk.desktop / "claude-code-sessions" / "x" / "y"
        folder.mkdir(parents=True, exist_ok=True)
        at = self.desk.now - ago
        (folder / "local_{}.json".format(name)).write_text(json.dumps({
            "cliSessionId": name, "sessionId": "local_" + THREAD.format(9), "title": "合成", "cwd": "/demo/beta",
            "lastActivityAt": at, "lastTurnEdgeAt": at, "latestUserFrameAt": self.desk.now - (replied or 500_000),
            "lastAssistantUuid": "u", "postTurnSummaryFor": "u", "postTurnSummary": {"needs_action": text}}))

    def test_the_whole_course_of_one_dispatch(self):
        desk = self.desk
        a, b = desk.thread(1), desk.session("b")
        desk.thread(3, child=True)
        self.case(已完成量=2, 总量=5)
        desk.told(1, "交办 CASE-02，画旧图", 1_000_000)
        desk.told(1, "交办 CASE-01，画主图", 500_000)
        desk.claude_event("b", "user", 500_000, "请接手 CASE-01")
        self.assertEqual([(event["kind"], event["works"]) for event in self.poll()], [("done", ["dispatch:CASE-02"])])
        desk.item(3, {"type": "agentMessage", "id": "C", "text": "子任务说完了"}, 300_000)
        desk.turn(3, "completed")
        self.assertEqual(self.poll(), [])
        desk.ended("b", "已交陆准核对", 250_000)
        self.assertEqual(self.poll(), [])
        self.card(1)
        (first,) = self.poll()
        self.assertEqual((first["kind"], first["conversation"], first["works"]), ("question", a, ["dispatch:CASE-01"]))
        self.assertEqual(desk.works["dispatch:CASE-01"]["state"], "running")
        desk.ended("b", "进展如下。\n**请用户确认：Q1 用蓝还是绿？**", 190_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual({event["id"]: event["conversations"] for event in desk.events if event["kind"] != "done"},
                         {first["id"]: [a, b]})
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual(len(desk.events), 2)
        desk.told(1, "用蓝", 150_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual([event["kind"] for event in desk.events], ["done"])
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual([event["kind"] for event in desk.events], ["done"])
        self.card(1, "请用户确认 Q2 用横排还是竖排", "A2", 100_000)
        (second,) = self.poll()
        self.assertEqual((second["works"], second["conversation"]), (["dispatch:CASE-01"], a))
        self.case(已完成量=3, 总量=5)
        self.assertEqual(self.poll(), [])
        self.assertEqual(desk.works["dispatch:CASE-01"]["completed"], 3)
        self.case(状态="已验收", 验收="陆准", 已完成量=5, 总量=5, 验收时刻=stamp(desk.now - 50_000))
        (done,) = self.poll()
        self.assertEqual((done["kind"], done["works"]), ("done", ["dispatch:CASE-01"]))
        self.assertEqual([event["kind"] for event in desk.events], ["done", "done"])
        desk.ended("b", "收尾。\n" + Q1, 20_000)
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual([event["kind"] for event in desk.events], ["done", "done"])
        self.assertEqual(len(self.rung), 4)

    def test_forms_of_the_same_request_compare_equal(self):
        same = check_mark(Q1)
        for text in ("问你：请用户确认 Q1 用蓝还是绿？", "等你：" + Q1, "**请你确认**：Q1，用蓝还是绿。", "待主上确认Q1用蓝还是绿",
                     "CHECKPOINT: 请用户确认 Q1 用蓝还是绿", "请用户确认　Ｑ１ 用蓝还是绿"):
            self.assertEqual(check_mark(text), same, text)
        for text in ("请用户确认 Q2 用蓝还是绿", "请用户确认 Q1 用蓝还是红", "请用户确认 Q1 用蓝"):
            self.assertNotEqual(check_mark(text), same, text)
        self.assertNotEqual(check_mark("请确认 1.5 倍"), check_mark("请确认 15 倍"))
        for text in ("请你确认", "请用户确认以下方案：", "在等你回答", "方案写好了，等你确认"):
            self.assertIsNone(check_mark(text), text)
        tail = "很长的说明" * 60
        self.assertEqual(check_mark(triage.request(Q1 + tail)), check_mark(checkpoint_line("  > **" + Q1 + tail)))

    def test_the_id_does_not_depend_on_who_asks_first_or_is_left(self):
        desk = self.desk
        self.pair()
        desk.ended("b", Q1 + "。", 210_000)
        (first,) = [event for event in self.poll() if event["kind"] != "done"]
        self.card(1)
        self.assertEqual(self.poll(), [])
        with sqlite3.connect(desk.codex / "state_5.sqlite") as state:
            state.execute("UPDATE threads SET archived = 1")
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual([(event["id"], event["conversation"]) for event in desk.events if event["kind"] != "done"],
                         [(first["id"], self.b)])

    def test_a_desktop_summary_and_a_dispatch_blocker_are_the_same_request(self):
        desk = self.desk
        self.pair()
        self.card(1)
        self.assertEqual(len(self.poll()), 2)
        desk.session("b", "idle")
        desk.ended("b", "说完了", 180_000)
        self.needs("b", "Q1 用蓝还是绿", 170_000)
        self.assertEqual(len(self.poll()), 1)  # Without "确认" it is not the same sentence, and nothing guesses.
        self.needs("b", "请你确认 Q1 用蓝还是绿？", 170_000)
        self.case(阻点="待主上确认 Q1 用蓝还是绿")
        self.assertEqual(self.poll(), [])
        self.assertEqual(len(desk.events), 2)
        desk.told(1, "蓝", 100_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual([event["kind"] for event in desk.events], ["done"])

    def test_an_answer_to_a_desktop_summary_settles_the_copies(self):
        desk = self.desk
        self.pair()
        desk.session("b", "idle")
        desk.ended("b", "说完了", 180_000)
        self.needs("b", Q1, 170_000)
        self.card(1)
        self.assertEqual(len(self.poll()), 2)
        desk.claude_event("b", "user", 100_000, "绿")
        self.needs("b", Q1, 170_000, 100_000)
        self.poll()
        self.assertEqual([event["kind"] for event in desk.events], ["done"])

    def test_without_common_work_the_same_words_are_two_requests(self):
        for a, b in (("做一张图", "画一张图"), ("交办 CASE-01，画主图", "请接手 CASE-03")):
            with self.subTest(a), tempfile.TemporaryDirectory() as folder:
                desk = self.desk = Desk(folder)
                self.rung = []
                self.pair(a, b)
                self.case(row("CASE-03"))
                self.card(1)
                desk.ended("b", Q1, 190_000)
                self.assertEqual(len(self.poll()), 3)
                desk.told(1, "蓝", 100_000)
                self.poll()
                self.assertEqual([event["conversation"] for event in desk.events], [None, self.b])

    def test_an_answer_elsewhere_or_from_an_agent_settles_nothing(self):
        desk = self.desk
        self.pair()
        desk.thread(2)
        desk.told(2, "交办 CASE-01，核对图例", 500_000)
        desk.thread(4, child=True)
        desk.told(4, "交办 CASE-01，画草稿", 500_000)
        self.card(4, call="C1", ago=205_000)
        self.card(1)
        self.poll()
        before = [event["id"] for event in desk.events]
        self.assertEqual(len(before), 2)
        desk.told(2, "继续", 100_000)
        desk.told(4, "继续", 100_000)
        desk.claude_event("b", "user", 100_000, "继续")
        self.assertEqual(self.poll(), [])
        self.assertEqual([event["id"] for event in desk.events], before)

    def test_an_interruption_or_a_notice_is_not_an_answer(self):
        desk = self.desk
        self.pair()
        desk.ended("b", Q1, 210_000)
        self.card(1)
        self.poll()
        desk.claude_event("b", "user", 100_000, "<task-notification><status>completed</status></task-notification>")
        desk.claude_event("b", "user", 90_000, "[Request interrupted by user]")
        self.poll()
        self.assertEqual(sorted(event["kind"] for event in desk.events), ["done", "question"])

    def test_copies_written_or_read_after_the_answer_are_silent(self):
        desk = self.desk
        self.pair()
        # The request, its answer and the copy are all read in one go.
        self.card(1)
        desk.told(1, "用蓝，其他地方的图例也照这个颜色统一一下", 150_000)
        desk.ended("b", Q1, 190_000)
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])
        desk.item(1, {"type": "agentMessage", "id": "T", "text": "收到。\n" + Q1}, 140_000)
        desk.ended("b", "再说一次\n" + Q1, 130_000)
        self.tool_question("b", 120_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual(len(desk.events), 1)

    def tool_question(self, name, ago, call="q1", text=Q1):
        self.desk.tool(name, "AskUserQuestion", call, {"questions": [{"question": text}]}, ago)

    def test_a_card_read_after_the_newer_message_still_settles_the_copy(self):
        desk = self.desk
        self.pair()
        desk.rollout(1, (500_000, "event_msg", {"type": "user_message", "message": "交办 CASE-01，画主图"}),
                     (150_000, "event_msg", {"type": "user_message", "message": "用蓝，其他地方的图例也照这个颜色统一一下"}))
        desk.ended("b", Q1, 190_000)
        self.card(1)
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])

    def test_a_new_card_from_the_answered_conversation_asks_again(self):
        desk = self.desk
        self.pair()
        self.card(1)
        desk.ended("b", Q1, 190_000)
        self.poll()
        desk.told(1, "蓝", 150_000)
        self.poll()
        self.card(1, call="A1", ago=140_000)  # The same card, updated by the app.
        self.assertEqual(self.poll(), [])
        self.card(1, call="A9", ago=100_000)
        (again,) = self.poll()
        self.assertNotIn(again["id"], [event["id"] for event in self.rung[:-1]])
        self.assertEqual(self.poll(restart=True), [])
        desk.told(1, "还是蓝", 50_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual([event["kind"] for event in desk.events], ["done"])

    def test_a_conversation_that_only_writes_can_ask_again_after_a_reply(self):
        desk = self.desk
        self.pair()
        desk.ended("b", Q1, 190_000)
        self.assertEqual(len(self.poll()), 2)
        desk.claude_event("b", "user", 150_000, "先改字号")
        self.poll()
        self.assertEqual(len(desk.events), 1)
        desk.ended("b", "改好了\n" + Q1, 100_000)
        self.assertEqual(len(self.poll()), 1)

    def test_unnamed_requests_are_never_joined(self):
        desk = self.desk
        self.pair()
        desk.session("c")
        desk.claude_event("c", "user", 500_000, "请接手 CASE-01")
        for name in ("b", "c"):
            desk.ended(name, "请用户确认以下方案：", 190_000)
        self.assertEqual(len(self.poll()), 3)

    def test_a_request_that_names_its_work_is_not_given_to_another(self):
        desk = self.desk
        self.pair("交办 CASE-01 和 工单 CASE-03，一起画")
        self.case(row("CASE-03"))
        self.card(1, "请用户确认 CASE-03 用蓝还是绿")
        (asked,) = [event for event in self.poll() if event["kind"] != "done"]
        self.assertEqual(asked["works"], ["dispatch:CASE-03"])
        self.case(row("CASE-03"), 状态="已验收", 验收时刻=stamp(desk.now - 50_000))
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])
        self.assertIn(asked["id"], [event["id"] for event in desk.events])

    def test_acceptance_clears_only_its_own_requests(self):
        desk = self.desk
        self.pair()
        desk.thread(2)
        desk.told(2, "交办 CASE-03，画附图", 500_000)
        self.case(row("CASE-03"))
        self.card(1)
        self.card(2, call="C1")
        desk.ended("b", "请用户确认以下方案：", 190_000)
        self.assertEqual(len(self.poll()), 4)
        self.case(row("CASE-03"), 状态="已验收", 验收时刻=stamp(desk.now - 100_000))
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])
        self.assertEqual([event["works"] for event in desk.events if event["kind"] != "done"], [["dispatch:CASE-03"]])
        # New work in the thread of the accepted dispatch is news again.
        desk.told(1, "现在做一件新的事情，画封面用的底图", 80_000)
        self.card(1, call="N1", ago=60_000)
        (new,) = self.poll()
        self.assertEqual((new["conversation"], new["works"]), (self.a, []))
        self.assertEqual(self.poll(restart=True), [])

    def test_a_permission_outlives_acceptance_and_is_not_hidden(self):
        desk = self.desk
        self.pair()
        desk.ended("b", Q1, 190_000)
        self.poll()
        desk.session("b", "waiting", "permission prompt")
        self.assertEqual([event["kind"] for event in self.poll()], ["approval"])
        self.case(状态="已验收", 验收时刻=stamp(desk.now - 10_000))
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])
        self.assertEqual(sorted(event["kind"] for event in desk.events), ["approval", "done", "done"])

    def test_a_blocking_copy_is_settled_without_a_second_call(self):
        desk = self.desk
        self.pair()
        self.card(1)
        desk.session("b", "waiting", "input needed")
        self.tool_question("b", 190_000)
        self.assertEqual(len(self.poll()), 2)
        desk.told(1, "蓝", 150_000)
        self.assertEqual(self.poll(), [])
        self.assertEqual(len(desk.events), 1)

    def test_an_answer_to_a_blocking_question_settles_the_other_side(self):
        desk = self.desk
        self.pair()
        self.card(1)
        self.tool_question("b", 190_000)
        self.poll()
        desk.claude_event("b", "user", 150_000, [{"type": "tool_result", "tool_use_id": "q1", "content": "蓝"}])
        self.poll()
        self.assertEqual([event["kind"] for event in desk.events], ["done"])

    def test_a_dispatch_is_done_once_however_its_acceptance_is_written_up(self):
        desk = self.desk
        self.case()
        self.poll()
        self.case(状态="已验收")
        self.assertEqual([event["kind"] for event in self.poll()], ["done"])
        for value in (stamp(desk.now), stamp(desk.now)[:10]):
            self.case(状态="已验收", 验收时刻=value)
            self.assertEqual(self.poll(restart=True), [])
        self.assertGreater(self.rung[-1]["at"], stamp(desk.now - 1000))

    def test_work_sent_back_can_ask_again(self):
        desk = self.desk
        self.pair()
        self.card(1)
        self.poll()
        self.case(状态="已验收", 验收时刻=stamp(desk.now - 150_000))
        self.poll()
        self.case(状态="退回")
        self.assertEqual(self.poll(), [])
        self.card(1, call="A5", ago=100_000)
        self.assertEqual([event["kind"] for event in self.poll()], ["question"])
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual(len(desk.events), 2)

    def test_opposite_orders_and_a_shared_conversation_keep_other_work_apart(self):
        desk = self.desk
        self.pair("交办 CASE-01 和 工单 CASE-03，一起画")
        self.case(row("CASE-03"))
        self.card(1)
        desk.ended("b", Q1, 190_000)
        desk.session("c")
        desk.claude_event("c", "user", 500_000, "请接手 CASE-03")
        self.poll()
        desk.ended("c", Q1, 180_000)
        (other,) = self.poll()
        self.assertEqual(other["works"], ["dispatch:CASE-03"])
        self.assertEqual(sorted(event["works"] for event in desk.events if event["kind"] != "done"),
                         [["dispatch:CASE-01"], ["dispatch:CASE-03"]])
        desk.told(1, "蓝", 100_000)
        self.assertEqual(self.poll(restart=True), [])
        self.assertEqual([event["id"] for event in desk.events if event["kind"] != "done"], [other["id"]])

    def test_a_file_from_before_keeps_the_names_of_its_requests(self):
        desk = self.desk
        self.pair()
        self.card(1)
        self.poll()
        path = desk.root / "out" / "work-scan.json"
        saved = json.loads(path.read_text(encoding="utf-8"))
        del saved["checks"], saved["closures"]
        for state in saved["conversations"].values():
            for name in ("open", "answers", "assigned"):
                del state[name]
            for asked in state["pending"].values():
                del asked["mark"], asked["named"]
        path.write_text(json.dumps(saved), encoding="utf-8")
        self.poll(restart=True)
        old = "event:" + digest(self.a, "question", "A1")
        self.assertIn(old, [event["id"] for event in desk.events])
        desk.ended("b", Q1, 100_000)
        self.assertEqual(self.poll(restart=True), [])
        desk.told(1, "蓝", 50_000)
        self.poll()
        self.assertEqual([event["kind"] for event in desk.events], ["done"])

    def test_what_is_kept_is_hashed_and_expires(self):
        desk = self.desk
        self.pair()
        self.card(1)
        self.poll()
        desk.told(1, "蓝", 50_000)
        self.poll()
        kept = json.loads((desk.root / "out" / "work-scan.json").read_text(encoding="utf-8"))
        state = kept["conversations"][self.a]
        text = json.dumps([kept["checks"], kept["closures"], state["open"], state["answers"], state["assigned"]],
                          ensure_ascii=False)
        self.assertNotRegex(text, "Q1|CASE|蓝|" + THREAD.format(1))
        items = desk.collector.work_items
        items._prune(desk.now + 40 * 24 * 60 * 60 * 1000)
        self.assertEqual((items.checks, items.closures), ({}, {}))


if __name__ == "__main__":
    unittest.main()
