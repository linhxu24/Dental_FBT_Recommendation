import pandas as pd

from reorder.model import evaluate_reorder_timing, generate_reorder_candidates


def regular_history() -> pd.DataFrame:
    frame = pd.DataFrame(
        [
            ("o1", "u1", "p1", 2, "2026-01-01"),
            ("o2", "u1", "p1", 3, "2026-01-31"),
            ("o3", "u1", "p1", 2, "2026-03-02"),
        ],
        columns=["order_id", "customer_id", "product_id", "quantity", "created_date"],
    )
    frame["created_date"] = pd.to_datetime(frame["created_date"], utc=True)
    return frame


def test_regular_history_produces_due_candidate() -> None:
    candidates = generate_reorder_candidates(
        regular_history(),
        as_of=pd.Timestamp("2026-03-30", tz="UTC"),
        horizon_days=10,
    )

    assert len(candidates) == 1
    assert candidates.iloc[0]["median_interval_days"] == 30
    assert candidates.iloc[0]["days_until_due"] == 2


def test_reorder_evaluation_predicts_regular_cycle() -> None:
    metrics = evaluate_reorder_timing(regular_history(), tolerance_days=1)

    assert metrics["evaluated_customer_products"] == 1
    assert metrics["mae_days"] == 0
    assert metrics["within_tolerance_rate"] == 1
