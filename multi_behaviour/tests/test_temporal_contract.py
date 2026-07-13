import pandas as pd


def test_session_target_occurs_after_context() -> None:
    events = pd.DataFrame([
        ("s1", "view", "2026-01-01T00:00:00Z"),
        ("s1", "purchase", "2026-01-01T00:01:00Z"),
    ], columns=["session_id", "event_type", "event_at"])
    events["event_at"] = pd.to_datetime(events["event_at"], utc=True)
    context_max = events[events["event_type"] != "purchase"]["event_at"].max()
    target_min = events[events["event_type"] == "purchase"]["event_at"].min()
    assert context_max < target_min
