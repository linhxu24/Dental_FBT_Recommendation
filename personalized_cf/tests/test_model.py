import pandas as pd

from personalized_cf.config import ModelConfig
from personalized_cf.model import UserKNNRecommender


def _transactions() -> pd.DataFrame:
    frame = pd.DataFrame(
        [
            ("a1", "A", "1", "2026-01-01"),
            ("a1", "A", "2", "2026-01-01"),
            ("a2", "A", "3", "2026-02-01"),
            ("b1", "B", "1", "2026-01-02"),
            ("b1", "B", "2", "2026-01-02"),
            ("c1", "C", "4", "2026-01-03"),
        ],
        columns=["order_id", "customer_id", "product_id", "created_date"],
    )
    frame["created_date"] = pd.to_datetime(frame["created_date"], utc=True)
    return frame


def test_similar_user_products_are_recommended() -> None:
    model = UserKNNRecommender(
        ModelConfig(n_neighbors=2, interaction_mode="binary")
    ).fit(_transactions())

    recommendations = model.recommend("B", top_n=5)

    assert recommendations[0].product_id == "3"
    assert recommendations[0].neighbor_support_count == 1


def test_seen_products_are_never_recommended() -> None:
    model = UserKNNRecommender(ModelConfig(n_neighbors=2)).fit(_transactions())

    product_ids = {item.product_id for item in model.recommend("B", top_n=10)}

    assert product_ids.isdisjoint({"1", "2"})


def test_unknown_user_returns_no_personalized_results() -> None:
    model = UserKNNRecommender(ModelConfig(n_neighbors=2)).fit(_transactions())

    assert model.recommend("unknown", top_n=5) == []


def test_single_order_rich_profile_can_be_serving_eligible() -> None:
    rows = []
    for index in range(6):
        rows.append(("o-rich", "rich", f"p{index}", "2026-01-01"))
    for neighbor in range(6):
        for index in range(6):
            rows.append((f"o-{neighbor}", f"n{neighbor}", f"p{index}", "2026-01-02"))
        rows.append((f"o-{neighbor}-2", f"n{neighbor}", "candidate", "2026-01-03"))
    frame = pd.DataFrame(
        rows, columns=["order_id", "customer_id", "product_id", "created_date"]
    )
    frame["created_date"] = pd.to_datetime(frame["created_date"], utc=True)
    model = UserKNNRecommender(ModelConfig(n_neighbors=10)).fit(frame)
    evidence = model.profile_evidence("rich", min_valid_neighbors=5)
    assert evidence.eligible
    assert evidence.completed_orders == 1
    assert evidence.eligibility_reason == "single_order_rich_profile"
