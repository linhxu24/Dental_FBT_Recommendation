import subprocess
import sys
from pathlib import Path

import pandas as pd


def test_builder_requires_business_approval(tmp_path: Path) -> None:
    source = tmp_path / "orders.csv"
    pd.DataFrame([{
        "order_id": "1", "customer_id": "u1", "product_id": "p1",
        "quantity": 1, "created_date": "2026-01-01T00:00:00Z",
    }]).to_csv(source, index=False)
    result = subprocess.run(
        [
            sys.executable, "reorder/scripts/build_mvp_artifact.py",
            "--input", str(source), "--output", str(tmp_path / "artifact"),
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode != 0
    assert "business-approved" in result.stderr
