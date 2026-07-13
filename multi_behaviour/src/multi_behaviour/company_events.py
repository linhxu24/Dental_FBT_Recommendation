from __future__ import annotations

from typing import Any

import pandas as pd


REQUIRED_COMPANY_COLUMNS = {
    "id",
    "customer_id",
    "activity",
    "type",
    "created_date",
    "product_id",
}


def normalize_company_events(
    raw: pd.DataFrame,
    session_gap_minutes: int = 30,
) -> tuple[pd.DataFrame, dict[str, Any]]:
    """Map the company analytics export to the Multi-behaviour contract."""
    if session_gap_minutes < 1:
        raise ValueError("session_gap_minutes must be positive")
    missing = REQUIRED_COMPANY_COLUMNS.difference(raw.columns)
    if missing:
        raise ValueError(f"Missing company event columns: {sorted(missing)}")

    frame = raw.copy()
    frame["event_at"] = pd.to_datetime(
        frame["created_date"], errors="coerce", utc=True
    )
    activity = frame["activity"].fillna("").astype(str)
    source_type = frame["type"].astype("string")
    frame["event_type"] = pd.Series("", index=frame.index, dtype="string")
    frame.loc[source_type.eq("12"), "event_type"] = "product_view"
    frame.loc[
        source_type.eq("11") & activity.str.startswith("Thêm sản phẩm"),
        "event_type",
    ] = "add_to_cart"
    frame.loc[
        source_type.eq("11") & activity.str.startswith("Xóa sản phẩm"),
        "event_type",
    ] = "remove_from_cart"

    raw_rows = len(frame)
    order_events_without_product = int(
        (source_type.eq("6") & frame["product_id"].isna()).sum()
    )
    frame = frame[
        frame["event_type"].ne("")
        & frame["id"].notna()
        & frame["customer_id"].notna()
        & frame["product_id"].notna()
        & frame["event_at"].notna()
    ].copy()

    for column in ("id", "customer_id", "product_id"):
        frame[column] = frame[column].astype(str).str.strip()
    frame = frame[
        frame["id"].ne("")
        & frame["customer_id"].ne("")
        & frame["product_id"].ne("")
    ]
    frame = frame.sort_values(["customer_id", "event_at", "id"])
    frame = frame.drop_duplicates("id", keep="last")

    new_session = frame.groupby("customer_id")["event_at"].diff().gt(
        pd.Timedelta(minutes=session_gap_minutes)
    )
    new_session |= frame.groupby("customer_id").cumcount().eq(0)
    frame["session_sequence"] = (
        new_session.groupby(frame["customer_id"]).cumsum().astype(int)
    )
    frame["session_id"] = (
        frame["customer_id"] + ":" + frame["session_sequence"].astype(str)
    )
    frame = frame.rename(columns={"id": "event_id", "url": "source_page"})

    optional = [
        column
        for column in ("source_page", "device", "product_variant_id")
        if column in frame.columns
    ]
    normalized = frame[
        [
            "event_id",
            "customer_id",
            "session_id",
            "product_id",
            "event_type",
            "event_at",
            *optional,
        ]
    ].reset_index(drop=True)

    session_stats = normalized.groupby("session_id").agg(
        event_count=("event_id", "size"),
        product_count=("product_id", "nunique"),
        add_to_cart_count=("event_type", lambda values: (values == "add_to_cart").sum()),
    )
    summary: dict[str, Any] = {
        "raw_rows": raw_rows,
        "normalized_rows": len(normalized),
        "dropped_rows": raw_rows - len(normalized),
        "customers": int(normalized["customer_id"].nunique()),
        "sessions": int(normalized["session_id"].nunique()),
        "products": int(normalized["product_id"].nunique()),
        "event_types": {
            str(key): int(value)
            for key, value in normalized["event_type"].value_counts().items()
        },
        "sessions_with_add_to_cart": int((session_stats["add_to_cart_count"] > 0).sum()),
        "sessions_with_multiple_products": int((session_stats["product_count"] > 1).sum()),
        "session_gap_minutes": session_gap_minutes,
        "event_start": normalized["event_at"].min().isoformat(),
        "event_end": normalized["event_at"].max().isoformat(),
        "order_events_without_product": order_events_without_product,
        "purchase_ground_truth_available": False,
        "purchase_ground_truth_limitation": (
            "Source type 6 contains order IDs in activity text but no product IDs or "
            "order-item linkage. It cannot be used as a purchase target."
        ),
    }
    return normalized, summary
