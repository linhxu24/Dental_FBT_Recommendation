import pandas as pd

from multi_behaviour.model import WeightedBehaviourRecommender


def test_purchase_can_train_similarity_but_is_hidden_at_serving() -> None:
    events = pd.DataFrame([
        ("e1", "s1", "p1", "add_to_cart", "2026-01-01T00:00:00Z"),
        ("e2", "s1", "p2", "purchase", "2026-01-01T00:01:00Z"),
        ("e3", "s2", "p1", "product_view", "2026-01-02T00:00:00Z"),
    ], columns=["event_id", "session_id", "product_id", "event_type", "event_at"])
    model = WeightedBehaviourRecommender().fit(events)
    result = model.recommend(events[events["session_id"] == "s2"], top_n=1)
    assert result[0].product_id == "p2"
