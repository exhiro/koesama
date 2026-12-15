import json

from haas2me.timing import DEFAULT_RATE, Estimator


def test_estimate_uses_defaults_until_there_are_samples():
    e = Estimator()
    assert e.estimate("whole", 100) == round(DEFAULT_RATE["whole"] * 100, 2)
    e.add("whole", 100, 2.0)
    e.add("whole", 50, 1.0)
    assert e.estimate("whole", 100) == round(DEFAULT_RATE["whole"] * 100, 2)  # まだ2件
    e.add("whole", 50, 1.0)
    assert e.estimate("whole", 100) == 2.0  # 4秒 ÷ 200字 = 0.02 秒/字
    assert e.estimate("instruct", 0) == 0


def test_estimator_reads_past_timings(tmp_path):
    path = tmp_path / "sessions.jsonl"
    rows = [{"timing": {"whole": {"chars": 100, "seconds": 1.0, "estimate": 1.3}}}] * 3 + [{"timing": None}, {}]
    path.write_text("\n".join(json.dumps(r) for r in rows) + "\nこわれた行\n", encoding="utf-8")
    assert Estimator(path).estimate("whole", 200) == 2.0
