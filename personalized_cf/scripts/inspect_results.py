import argparse
import json
from pathlib import Path

import pandas as pd


def main() -> None:
    parser = argparse.ArgumentParser(description="Inspect User-CF POC artifacts")
    parser.add_argument(
        "--artifacts",
        default="personalized_cf/artifacts/latest",
    )
    parser.add_argument("--user-id", default=None)
    parser.add_argument("--top-n", type=int, default=5)
    args = parser.parse_args()

    artifacts = Path(args.artifacts)
    summary = json.loads((artifacts / "summary.json").read_text(encoding="utf-8"))
    recommendations = pd.read_csv(
        artifacts / "recommendations.csv",
        dtype={"user_id": "string", "product_id": "string"},
    )

    print("POC status:", summary["poc_status"])
    print("Best config:", summary["best_config"])
    print("Best metrics:")
    for key, value in summary["best_metrics"].items():
        print(f"  {key}: {value}")

    if recommendations.empty:
        print("No recommendations were generated.")
        return

    user_id = str(args.user_id or recommendations.iloc[0]["user_id"])
    selected = recommendations[recommendations["user_id"] == user_id].copy()
    selected = selected.sort_values("rank").head(max(args.top_n, 1))
    print(f"\nTop recommendations for user {user_id}:")
    if selected.empty:
        print("No personalized result for this user.")
        return

    columns = [
        "rank",
        "product_id",
        "product_name",
        "score",
        "neighbor_support_count",
    ]
    print(selected[columns].to_string(index=False))


if __name__ == "__main__":
    main()
