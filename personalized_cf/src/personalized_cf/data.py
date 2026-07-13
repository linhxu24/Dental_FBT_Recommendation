from dataclasses import dataclass
from pathlib import Path

import pandas as pd


REQUIRED_COLUMNS = {
    "order_id",
    "product_id",
    "quantity",
    "customer_id",
    "created_date",
}


@dataclass(frozen=True)
class TemporalSplit:
    train: pd.DataFrame
    test: pd.DataFrame
    eligible_users: tuple[str, ...]
    cutoff: pd.Timestamp | None = None


def load_transactions(path: str | Path) -> pd.DataFrame:
    source = Path(path)
    frame = pd.read_csv(
        source,
        usecols=lambda column: column in REQUIRED_COLUMNS | {"product_name"},
        dtype={
            "order_id": "string",
            "product_id": "string",
            "customer_id": "string",
        },
    )

    missing = REQUIRED_COLUMNS.difference(frame.columns)
    if missing:
        raise ValueError(f"Missing required columns: {sorted(missing)}")

    frame["quantity"] = pd.to_numeric(frame["quantity"], errors="coerce")
    frame["created_date"] = pd.to_datetime(frame["created_date"], errors="coerce", utc=True)
    frame = frame.dropna(
        subset=["order_id", "product_id", "customer_id", "quantity", "created_date"]
    )
    frame = frame[frame["quantity"] > 0].copy()

    frame["order_id"] = frame["order_id"].str.strip()
    frame["product_id"] = frame["product_id"].str.strip()
    frame["customer_id"] = frame["customer_id"].str.strip()
    frame = frame[
        (frame["order_id"] != "")
        & (frame["product_id"] != "")
        & (frame["customer_id"] != "")
    ]

    aggregation: dict[str, str] = {
        "quantity": "sum",
        "created_date": "max",
    }
    if "product_name" in frame.columns:
        aggregation["product_name"] = "last"

    return (
        frame.groupby(
            ["order_id", "customer_id", "product_id"],
            as_index=False,
            sort=False,
        )
        .agg(aggregation)
        .sort_values(["created_date", "order_id", "product_id"])
        .reset_index(drop=True)
    )


def leave_last_order_out(
    transactions: pd.DataFrame,
    min_orders_per_user: int = 2,
) -> TemporalSplit:
    if min_orders_per_user < 2:
        raise ValueError("min_orders_per_user must be at least 2")

    order_times = (
        transactions.groupby(["customer_id", "order_id"], as_index=False)["created_date"]
        .max()
        .sort_values(["customer_id", "created_date", "order_id"])
    )
    order_times["order_rank_desc"] = order_times.groupby("customer_id").cumcount(ascending=False)
    order_counts = order_times.groupby("customer_id")["order_id"].transform("count")
    eligible_orders = order_times[order_counts >= min_orders_per_user]
    test_orders = eligible_orders[eligible_orders["order_rank_desc"] == 0][
        ["customer_id", "order_id"]
    ]

    test_keys = pd.MultiIndex.from_frame(test_orders)
    row_keys = pd.MultiIndex.from_frame(transactions[["customer_id", "order_id"]])
    is_test = row_keys.isin(test_keys)

    eligible_users = tuple(sorted(test_orders["customer_id"].astype(str).unique()))
    return TemporalSplit(
        train=transactions.loc[~is_test].copy(),
        test=transactions.loc[is_test].copy(),
        eligible_users=eligible_users,
    )


def global_time_split(
    transactions: pd.DataFrame,
    train_fraction: float = 0.80,
    min_train_products: int = 2,
) -> TemporalSplit:
    if not 0 < train_fraction < 1:
        raise ValueError("train_fraction must be between 0 and 1")
    if min_train_products < 1:
        raise ValueError("min_train_products must be positive")

    order_times = (
        transactions.groupby("order_id", as_index=False)["created_date"]
        .max()
        .sort_values(["created_date", "order_id"])
        .reset_index(drop=True)
    )
    if len(order_times) < 2:
        raise ValueError("At least two orders are required for temporal evaluation")

    split_index = min(max(int(len(order_times) * train_fraction), 1), len(order_times) - 1)
    cutoff = order_times.iloc[split_index]["created_date"]
    train_order_ids = set(
        order_times.loc[order_times["created_date"] < cutoff, "order_id"].astype(str)
    )
    test_order_ids = set(
        order_times.loc[order_times["created_date"] >= cutoff, "order_id"].astype(str)
    )
    train = transactions[transactions["order_id"].astype(str).isin(train_order_ids)].copy()
    test = transactions[transactions["order_id"].astype(str).isin(test_order_ids)].copy()

    train_product_counts = train.groupby("customer_id")["product_id"].nunique()
    test_users = set(test["customer_id"].astype(str))
    eligible_users = tuple(
        sorted(
            str(user_id)
            for user_id, product_count in train_product_counts.items()
            if product_count >= min_train_products and str(user_id) in test_users
        )
    )
    return TemporalSplit(
        train=train,
        test=test,
        eligible_users=eligible_users,
        cutoff=cutoff,
    )


def product_catalog(transactions: pd.DataFrame) -> dict[str, str]:
    if "product_name" not in transactions.columns:
        return {}
    catalog = transactions.dropna(subset=["product_name"]).drop_duplicates(
        "product_id", keep="last"
    )
    return dict(zip(catalog["product_id"].astype(str), catalog["product_name"].astype(str)))
