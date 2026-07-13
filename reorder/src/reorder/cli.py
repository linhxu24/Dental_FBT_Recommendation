import argparse
import json
from pathlib import Path

import pandas as pd

from .model import evaluate_reorder_timing, generate_reorder_candidates


def main() -> None:
    parser = argparse.ArgumentParser(description="Rule-based reorder POC")
    parser.add_argument("--input", default="data/data_2026.csv")
    parser.add_argument("--output", default="reorder/artifacts/latest")
    parser.add_argument("--horizon-days", type=int, default=30)
    parser.add_argument("--top-n", type=int, default=5)
    args = parser.parse_args()

    frame = pd.read_csv(
        args.input,
        usecols=["order_id", "customer_id", "product_id", "quantity", "created_date"],
        dtype={"order_id": "string", "customer_id": "string", "product_id": "string"},
    )
    candidates = generate_reorder_candidates(
        frame,
        horizon_days=args.horizon_days,
    )
    candidates = candidates[candidates["reorder_rank"] <= max(args.top_n, 1)]
    metrics = evaluate_reorder_timing(frame)
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    candidates.to_csv(output / "reorder_candidates.csv", index=False)
    summary = {
        "poc_status": "evaluation_only",
        "candidate_rows": len(candidates),
        "customers_with_candidates": int(candidates["customer_id"].nunique()),
        "evaluation": metrics,
        "note": "No MVP quality gate until business reorder window is approved.",
    }
    (output / "summary.json").write_text(
        json.dumps(summary, indent=2), encoding="utf-8"
    )
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
