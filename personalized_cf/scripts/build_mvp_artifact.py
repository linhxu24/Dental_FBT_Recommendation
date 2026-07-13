#!/usr/bin/env python3
"""Build a versioned User-CF serving artifact after offline approval."""

import argparse
import hashlib
import json
from datetime import UTC, datetime
from pathlib import Path

import pandas as pd

from personalized_cf.config import ModelConfig
from personalized_cf.data import load_transactions
from personalized_cf.model import UserKNNRecommender


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--evaluation-summary", required=True)
    parser.add_argument("--output", default="personalized_cf/artifacts/mvp")
    parser.add_argument("--top-n", type=int, default=20)
    parser.add_argument("--min-valid-neighbors", type=int, default=5)
    args = parser.parse_args()
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    source = Path(args.input)
    source_hash = hashlib.sha256(source.read_bytes()).hexdigest()
    evaluation = json.loads(Path(args.evaluation_summary).read_text(encoding="utf-8"))
    if evaluation.get("quality_gate") != "passed":
        raise SystemExit("User-CF artifact publish blocked: offline quality gate not passed")
    approved = evaluation["best_config"]
    config = ModelConfig(
        n_neighbors=int(approved["n_neighbors"]),
        interaction_mode=str(approved["interaction_mode"]),
        min_common_products=int(approved["min_common_products"]),
        min_similarity=float(approved.get("min_similarity", 0.0)),
        recency_half_life_days=float(approved["recency_half_life_days"]),
    )
    generated_at = datetime.now(UTC)
    model_version = f"user-knn-mvp-{generated_at:%Y%m%dT%H%M%SZ}-{source_hash[:8]}"
    transactions = load_transactions(source)
    model = UserKNNRecommender(config).fit(transactions)
    recommendations = model.recommend_all(
        top_n=args.top_n,
        min_unique_products=2,
        min_valid_neighbors=args.min_valid_neighbors,
    )
    rows = []
    for recommendation in recommendations:
        evidence = model.profile_evidence(
            recommendation.user_id,
            min_unique_products=2,
            min_valid_neighbors=args.min_valid_neighbors,
        )
        rows.append({
            "customer_id": recommendation.user_id,
            "recommended_product_id": recommendation.product_id,
            "recommendation_score": recommendation.score,
            "recommendation_rank": recommendation.rank,
            "neighbor_support_count": recommendation.neighbor_support_count,
            "eligibility_reason": evidence.eligibility_reason,
            "model_version": model_version,
        })
    frame = pd.DataFrame(rows, columns=[
        "customer_id", "recommended_product_id", "recommendation_score",
        "recommendation_rank", "neighbor_support_count", "eligibility_reason",
        "model_version",
    ])
    frame.to_csv(output / "customer_recommendations.csv", index=False)
    manifest = {
        "algorithm": "user_cf",
        "model_version": model_version,
        "generated_at": generated_at.isoformat(),
        "source_path": str(source),
        "source_sha256": source_hash,
        "source_watermark": transactions["created_date"].max().isoformat(),
        "config": config.to_dict(),
        "quality_summary": args.evaluation_summary,
        "quality_gate": "passed",
        "min_valid_neighbors": args.min_valid_neighbors,
        "rows": len(frame),
        "customers": int(frame["customer_id"].nunique()) if not frame.empty else 0,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
