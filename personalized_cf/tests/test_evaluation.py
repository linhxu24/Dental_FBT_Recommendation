import pandas as pd

from personalized_cf.config import ModelConfig
from personalized_cf.evaluation import evaluate_model
from personalized_cf.model import UserKNNRecommender


def test_evaluation_only_scores_novel_hidden_products() -> None:
    train = pd.DataFrame(
        [
            ("a1", "A", "1"),
            ("a1", "A", "2"),
            ("a2", "A", "3"),
            ("b1", "B", "1"),
            ("b1", "B", "2"),
        ],
        columns=["order_id", "customer_id", "product_id"],
    )
    train["created_date"] = pd.Timestamp("2026-01-01", tz="UTC")
    test = pd.DataFrame(
        [("b2", "B", "3")],
        columns=["order_id", "customer_id", "product_id"],
    )
    test["created_date"] = pd.Timestamp("2026-02-01", tz="UTC")
    model = UserKNNRecommender(ModelConfig(n_neighbors=2)).fit(train)

    metrics = evaluate_model(model, test, ("B",), top_k=5)

    assert metrics.hit_rate == 1.0
    assert metrics.recall == 1.0
    assert metrics.ndcg == 1.0
