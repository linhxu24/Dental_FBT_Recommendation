import pandas as pd

from personalized_cf.data import global_time_split, leave_last_order_out


def test_leave_last_order_out_uses_latest_order_per_user() -> None:
    transactions = pd.DataFrame(
        [
            ("o1", "u1", "p1", "2026-01-01"),
            ("o2", "u1", "p2", "2026-02-01"),
            ("o3", "u2", "p1", "2026-01-05"),
        ],
        columns=["order_id", "customer_id", "product_id", "created_date"],
    )
    transactions["created_date"] = pd.to_datetime(
        transactions["created_date"], utc=True
    )

    split = leave_last_order_out(transactions)

    assert split.eligible_users == ("u1",)
    assert set(split.test["order_id"]) == {"o2"}
    assert set(split.train["order_id"]) == {"o1", "o3"}


def test_global_time_split_has_no_future_leakage() -> None:
    transactions = pd.DataFrame(
        [
            ("o1", "u1", "p1", "2026-01-01"),
            ("o2", "u1", "p2", "2026-01-02"),
            ("o3", "u1", "p3", "2026-01-03"),
            ("o4", "u1", "p4", "2026-01-04"),
            ("o5", "u1", "p5", "2026-01-05"),
        ],
        columns=["order_id", "customer_id", "product_id", "created_date"],
    )
    transactions["created_date"] = pd.to_datetime(
        transactions["created_date"], utc=True
    )

    split = global_time_split(transactions, train_fraction=0.8)

    assert split.train["created_date"].max() < split.cutoff
    assert split.test["created_date"].min() >= split.cutoff


def test_global_time_split_never_splits_one_order() -> None:
    transactions = pd.DataFrame(
        [
            ("o1", "u1", "p1", "2026-01-01 09:00:00"),
            ("o2", "u1", "p2", "2026-01-02 09:00:00"),
            ("o3", "u1", "p3", "2026-01-03 09:00:00"),
            ("o3", "u1", "p4", "2026-01-03 09:00:01"),
        ],
        columns=["order_id", "customer_id", "product_id", "created_date"],
    )
    transactions["created_date"] = pd.to_datetime(
        transactions["created_date"], utc=True
    )

    split = global_time_split(transactions, train_fraction=0.67)

    assert set(split.train["order_id"]).isdisjoint(set(split.test["order_id"]))
