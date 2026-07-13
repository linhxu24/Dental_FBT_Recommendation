import math

import numpy as np
import pandas as pd


def normalize_transactions(frame: pd.DataFrame) -> pd.DataFrame:
    required = {"order_id", "customer_id", "product_id", "quantity", "created_date"}
    missing = required.difference(frame.columns)
    if missing:
        raise ValueError(f"Missing transaction columns: {sorted(missing)}")
    clean = frame.copy()
    clean["created_date"] = pd.to_datetime(clean["created_date"], errors="coerce", utc=True)
    clean["quantity"] = pd.to_numeric(clean["quantity"], errors="coerce")
    clean = clean.dropna(subset=list(required))
    clean = clean[clean["quantity"] > 0]
    for column in ("order_id", "customer_id", "product_id"):
        clean[column] = clean[column].astype(str).str.strip()
    return (
        clean.groupby(
            ["order_id", "customer_id", "product_id"], as_index=False
        )
        .agg(quantity=("quantity", "sum"), created_date=("created_date", "max"))
        .sort_values("created_date")
    )


def generate_reorder_candidates(
    transactions: pd.DataFrame,
    as_of: pd.Timestamp | None = None,
    min_purchases: int = 2,
    horizon_days: int = 30,
) -> pd.DataFrame:
    if min_purchases < 2:
        raise ValueError("min_purchases must be at least 2")
    clean = normalize_transactions(transactions)
    reference = _utc_timestamp(as_of or clean["created_date"].max())
    rows: list[dict[str, object]] = []

    for (customer_id, product_id), group in clean.groupby(
        ["customer_id", "product_id"]
    ):
        ordered = group.sort_values("created_date")
        if len(ordered) < min_purchases:
            continue
        dates = ordered["created_date"].drop_duplicates().sort_values()
        if len(dates) < min_purchases:
            continue
        intervals = dates.diff().dropna().dt.total_seconds() / 86400.0
        median_interval = float(intervals.median())
        if not np.isfinite(median_interval) or median_interval <= 0:
            continue
        interval_mean = float(intervals.mean())
        interval_std = float(intervals.std(ddof=0)) if len(intervals) > 1 else 0.0
        interval_cv = interval_std / interval_mean if interval_mean > 0 else 1.0
        last_purchase = dates.iloc[-1]
        expected_next = last_purchase + pd.to_timedelta(median_interval, unit="D")
        days_until_due = (expected_next - reference).total_seconds() / 86400.0
        if days_until_due > horizon_days:
            continue

        repeat_confidence = min(1.0, (len(dates) - 1) / 3.0)
        stability = 1.0 / (1.0 + interval_cv)
        scale = max(median_interval * 0.25, 1.0)
        urgency = 1.0 / (1.0 + math.exp(days_until_due / scale))
        score = repeat_confidence * stability * urgency
        rows.append(
            {
                "customer_id": str(customer_id),
                "product_id": str(product_id),
                "purchase_count": int(len(dates)),
                "average_quantity": float(ordered["quantity"].mean()),
                "median_interval_days": median_interval,
                "interval_cv": interval_cv,
                "last_purchase_at": last_purchase,
                "expected_next_purchase_at": expected_next,
                "days_until_due": days_until_due,
                "reorder_score": score,
            }
        )

    if not rows:
        return pd.DataFrame(
            columns=[
                "customer_id", "product_id", "purchase_count",
                "average_quantity", "median_interval_days", "interval_cv",
                "last_purchase_at", "expected_next_purchase_at",
                "days_until_due", "reorder_score", "reorder_rank",
            ]
        )
    result = pd.DataFrame(rows).sort_values(
        ["customer_id", "reorder_score", "product_id"],
        ascending=[True, False, True],
    )
    result["reorder_rank"] = result.groupby("customer_id").cumcount() + 1
    return result.reset_index(drop=True)


def evaluate_reorder_timing(
    transactions: pd.DataFrame,
    tolerance_days: int = 14,
) -> dict[str, float | int]:
    clean = normalize_transactions(transactions)
    absolute_errors: list[float] = []
    for _, group in clean.groupby(["customer_id", "product_id"]):
        dates = group["created_date"].drop_duplicates().sort_values()
        if len(dates) < 3:
            continue
        train_dates = dates.iloc[:-1]
        intervals = train_dates.diff().dropna().dt.total_seconds() / 86400.0
        if intervals.empty:
            continue
        predicted = train_dates.iloc[-1] + pd.to_timedelta(
            float(intervals.median()), unit="D"
        )
        actual = dates.iloc[-1]
        absolute_errors.append(abs((actual - predicted).total_seconds() / 86400.0))

    if not absolute_errors:
        return {
            "evaluated_customer_products": 0,
            "mae_days": 0.0,
            "within_tolerance_rate": 0.0,
            "tolerance_days": tolerance_days,
        }
    errors = np.asarray(absolute_errors)
    return {
        "evaluated_customer_products": int(len(errors)),
        "mae_days": float(errors.mean()),
        "within_tolerance_rate": float(np.mean(errors <= tolerance_days)),
        "tolerance_days": tolerance_days,
    }


def _utc_timestamp(value: pd.Timestamp) -> pd.Timestamp:
    timestamp = pd.Timestamp(value)
    if timestamp.tzinfo is None:
        return timestamp.tz_localize("UTC")
    return timestamp.tz_convert("UTC")
