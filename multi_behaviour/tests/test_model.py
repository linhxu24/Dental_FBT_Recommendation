import pandas as pd

from multi_behaviour.model import WeightedBehaviourRecommender


def events() -> pd.DataFrame:
    return pd.DataFrame(
        [
            ("e1", "s1", "p1", "product_view", "2026-01-01T10:00:00Z"),
            ("e2", "s1", "p2", "add_to_cart", "2026-01-01T10:01:00Z"),
            ("e3", "s2", "p1", "product_view", "2026-01-02T10:00:00Z"),
            ("e4", "s2", "p2", "product_click", "2026-01-02T10:01:00Z"),
            ("e5", "demo", "p1", "product_view", "2026-01-03T10:00:00Z"),
        ],
        columns=["event_id", "session_id", "product_id", "event_type", "event_at"],
    )


def test_weighted_behaviour_recommends_co_visited_product() -> None:
    model = WeightedBehaviourRecommender().fit(events())
    session = events()[events()["session_id"] == "demo"]

    result = model.recommend(session, top_n=5)

    assert result[0].product_id == "p2"
    assert result[0].reason_product_id == "p1"


def test_seen_products_are_not_recommended() -> None:
    model = WeightedBehaviourRecommender().fit(events())
    session = events()[events()["session_id"] == "demo"]

    result = model.recommend(session, top_n=5)

    assert "p1" not in {item.product_id for item in result}
