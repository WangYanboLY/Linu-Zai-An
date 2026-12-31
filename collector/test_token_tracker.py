import importlib.util
import json
from pathlib import Path
import time
import sqlite3
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("token_tracker", Path(__file__).with_name("token_tracker.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
SID = "01a20000-0000-7000-8000-000000000001"
OTHER = "01a20000-0000-7000-8000-000000000002"
NOW = int(time.time())


def usage(i, c, o):
    return dict(input_tokens=i, cached_input_tokens=c, output_tokens=o)


def event(kind, payload, t):
    return dict(type=kind, payload=payload, timestamp=t)


def record(t, sid, rid, u, total):
    return event("token_usage_record", dict(thread_id=sid, response_id=rid, usage=u,
                                            thread_token_usage=total), t)


def snapshot(t, total, last, end=None, used=0):
    limits = {"limit_id": "codex", "primary": {"window_minutes": 300, "resets_at": end, "used_percent": used}} if end else {}
    return event("event_msg", dict(type="token_count", info=dict(total_token_usage=total,
                 last_token_usage=last), rate_limits=limits), t)


class TrackerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.root = self.home / ".codex/sessions"
        self.root.mkdir(parents=True)
        self.path = self.root / "a.jsonl"
        self.write([event("session_meta", dict(id=SID), NOW-500)])
    def tearDown(self):
        self.tmp.cleanup()
    def write(self, lines, path=None, mode="w"):
        with (path or self.path).open(mode) as f:
            for obj in lines:
                f.write(json.dumps(obj)+"\n")
    def get(self):
        return m.collect(self.home, NOW)["sources"][0]["windows"]
    def test_accounting_incremental_and_duplicate(self):
        a, b = usage(100,70,10), usage(50,20,5)
        total = usage(150,90,15)
        self.write([record(NOW-400,SID,"r1",a,a),snapshot(NOW-399,a,a),
                    snapshot(NOW-390,a,a),record(NOW-100,SID,"r2",b,total),
                    snapshot(NOW-99,total,b)], mode="a")
        first = self.get()
        self.assertEqual((first[0]["total"],first[0]["cached"]), (75,90))
        self.assertEqual(sum(r["tokens"] for r in first[0]["rows"]),75)
        self.assertAlmostEqual(sum(r["share"] for r in first[0]["rows"]),1)
        self.assertIsNone(first[1]["start"])
        self.assertEqual(self.get(),first)
        duplicate = self.root / "copy.jsonl"
        duplicate.write_bytes(self.path.read_bytes())
        self.assertEqual(self.get()[0]["total"],75)
        self.write([record(NOW-10,SID,"r3",usage(20,5,2),usage(170,95,17)),
                    snapshot(NOW-9,usage(170,95,17),usage(20,5,2))],mode="a")
        self.assertEqual(self.get()[0]["total"],92)
    def test_legacy_reset_and_fork(self):
        self.write([snapshot(NOW-400,usage(100,60,10),usage(100,60,10),NOW-300,80),
                    snapshot(NOW-200,usage(120,70,12),usage(20,10,2),NOW+17700),
                    snapshot(NOW-100,usage(120,70,12),usage(20,10,2),NOW+17700)],mode="a")
        fork = self.root / "fork.jsonl"
        self.write([event("session_meta",dict(id=OTHER,forked_from_id=SID),NOW-50),
                    record(NOW-40,SID,"inherited",usage(1000,0,0),usage(1000,0,0)),
                    record(NOW-30,OTHER,"own",usage(10,0,1),usage(10,0,1))],fork)
        w=self.get()
        self.assertEqual(w[0]["total"],73)
        self.assertEqual(w[1]["start"],NOW-300)
        self.assertEqual(w[1]["total"],23)
        self.assertIsNone(w[3]["start"])
    def test_partial_and_counter_rollback(self):
        self.write([snapshot(NOW-100,usage(100,50,10),usage(100,50,10)),
                    snapshot(NOW-90,usage(20,5,2),usage(20,5,2)),
                    snapshot(NOW-80,usage(30,10,3),usage(10,5,1))],mode="a")
        with self.path.open("ab") as f:
            f.write(b'{"type":')
        self.assertEqual(self.get()[0]["total"],83)
    def test_missing_data_no_private_fields(self):
        self.write([event("response_item",dict(text="private secret"),NOW-20)],mode="a")
        result=json.dumps(m.collect(self.home,NOW))
        self.assertNotIn("private secret",result)
        self.assertNotIn(SID,result)
        self.assertNotIn(str(self.home),result)
    def test_claude_stream_and_accounts(self):
        root = self.home/".claude/projects"
        root.mkdir(parents=True)
        msg = dict(type="assistant",sessionId=SID,timestamp=NOW-20,
                   message=dict(id="msg-test",usage=dict(input_tokens=10,
                     cache_creation_input_tokens=5,cache_read_input_tokens=50,output_tokens=2)))
        later = dict(msg, message=dict(msg["message"], usage=dict(
                    input_tokens=10,cache_creation_input_tokens=5,
                    cache_read_input_tokens=50,output_tokens=4)))
        self.write([msg,later],root/"a.jsonl")
        w=m.collect(self.home,NOW)["sources"][1]["windows"][0]
        self.assertEqual((w["total"],w["cached"]),(19,50))
        self.assertEqual(w["rows"][0]["name"],"Claude")
        self.assertEqual(m.collect(self.home,NOW)["sources"][1]["windows"][0],w)
    def test_branch_is_its_own_row_and_mirror_is_not_counted_twice(self):
        root = self.home/".claude/projects"
        child = root/"subagents/agent-private-label.jsonl"
        child.parent.mkdir(parents=True)
        def msg(mid):
            return dict(type="assistant", sessionId=SID, timestamp=NOW-15,
                        message=dict(id=mid,model="claude-opus-5-6",
                                     usage=dict(input_tokens=10, output_tokens=3)))
        self.write([msg("parent"), msg("mirror")],root/"a.jsonl")
        self.write([msg("mirror"), msg("child")],child)
        for _ in range(2):
            w = m.collect(self.home,NOW)["sources"][1]["windows"][2]
            self.assertEqual([row["tokens"] for row in w["rows"]],[26,13])
            self.assertEqual(w["total"],39)
            self.assertTrue(w["rows"][0]["name"].startswith("分支 "))
            self.assertNotIn("private",str(w))
    def test_state_names_disambiguation(self):
        root = self.home/".codex"
        db = sqlite3.connect(root/"state_5.sqlite")
        db.execute("CREATE TABLE threads(id TEXT,agent_nickname TEXT,agent_path TEXT,title TEXT)")
        db.executemany("INSERT INTO threads VALUES(?,?,?,?)",[
            (SID,"Halley","/root/jy_review","private"),
            (OTHER,"Mill","/root/jy_review","private")])
        db.commit()
        db.close()
        names = m.state_names(self.home)
        self.assertEqual(len(names),2)
        self.assertEqual(len(set(names.values())),2)
        self.assertTrue(all(v.startswith("jy_review · ") for v in names.values()))
        self.assertNotIn("private",str(names))
    def test_current_model_changes_without_changing_totals(self):
        db = sqlite3.connect(self.home/".codex/state_5.sqlite")
        db.execute("CREATE TABLE threads(id TEXT,model TEXT,reasoning_effort TEXT,title TEXT)")
        db.execute("INSERT INTO threads VALUES(?,?,?,?)", (SID,"gpt-6.3-astra","ultra","private"))
        db.commit()
        u=usage(100,80,15)
        self.write([snapshot(NOW-5,u,u)],mode="a")
        row=self.get()[0]["rows"][0]
        self.assertEqual((row["model"],row["effort"],row["model_kind"],row["tokens"]),("6.3 Astra","ultra","current",35))
        db.execute("UPDATE threads SET model='gpt-6-luna'")
        db.commit()
        newer=self.get()[2]["rows"][0]
        self.assertEqual((newer["model"],newer["tokens"]),("6 Luna",35))
        self.assertNotIn("private",str(newer))
        self.assertIsNone(m.compact_model("private xyz"))
        db.close()

    def test_mixed_and_recent_models(self):
        root=self.home/".claude/projects"
        root.mkdir(parents=True)
        def part(model,t):
            return dict(type="assistant",sessionId=SID,timestamp=t,
                        message=dict(id=str(t),model=model,usage=dict(input_tokens=2,output_tokens=4)))
        self.write([part("claude-sonnet-4-6",NOW-4000),part("claude-opus-5-6[1m]",NOW-5)],root/"a.jsonl")
        windows=m.collect(self.home,NOW)["sources"][1]["windows"]
        day, hour = (windows[i]["rows"][0] for i in (0,2))
        self.assertEqual((day["tokens"],day["model_kind"],day["last_model"]),(12,"mixed","Opus 5.6"))
        self.assertEqual((hour["tokens"],hour["model_kind"],hour["model"]),(6,"recent","Opus 5.6"))
        self.assertEqual(m.collect(self.home,NOW)["sources"][1]["windows"],windows)
        self.assertEqual(m.model_summary([("6 Luna",None,1),("6.2 Sol",None,2)], True)["model_kind"],"mixed")

    def test_early_reset_estimate(self):
        obs=[(NOW-200,NOW+1000,95),(NOW-10,NOW+17995,1)]
        self.assertEqual(m.observed_start(obs,300,NOW),(NOW-5,"按官方窗口推算"))


if __name__ == "__main__":
    unittest.main()
