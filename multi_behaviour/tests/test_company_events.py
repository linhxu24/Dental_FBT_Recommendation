import pandas as pd

from multi_behaviour.company_events import normalize_company_events


def test_company_mapping_and_session_gap() -> None:
    raw = pd.DataFrame(
        [
            ("1", "u1", "Xem sản phẩm", "12", "2026-01-01T00:00:00Z", "p1"),
            ("2", "u1", "Thêm sản phẩm A vào giỏ hàng", "11", "2026-01-01T00:10:00Z", "p2"),
            ("3", "u1", "Xóa sản phẩm A khỏi giỏ hàng", "11", "2026-01-01T01:00:00Z", "p2"),
            ("4", "u1", "Đặt đơn hàng #1", "6", "2026-01-01T01:01:00Z", None),
        ],
        columns=["id", "customer_id", "activity", "type", "created_date", "product_id"],
    )

    events, summary = normalize_company_events(raw, session_gap_minutes=30)

    assert list(events["event_type"]) == [
        "product_view",
        "add_to_cart",
        "remove_from_cart",
    ]
    assert list(events["session_id"]) == ["u1:1", "u1:1", "u1:2"]
    assert summary["order_events_without_product"] == 1
    assert summary["purchase_ground_truth_available"] is False
