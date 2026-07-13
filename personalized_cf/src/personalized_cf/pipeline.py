from __future__ import annotations

import hashlib
import json
from dataclasses import asdict
from datetime import UTC, datetime
from pathlib import Path

import pandas as pd

from .config import ModelConfig
from .data import global_time_split, load_transactions, product_catalog
from .evaluation import evaluate_model, evaluate_popularity_baseline
from .model import UserKNNRecommender


DEFAULT_CONFIGS = tuple(
    ModelConfig(
        n_neighbors=n_neighbors,
        interaction_mode=interaction_mode,
        min_common_products=min_common_products,
    )
    for interaction_mode in ("binary", "weighted")
    for n_neighbors in (10, 20, 50, 100)
    for min_common_products in (1, 2)
)


def run_poc(
    input_path: str | Path,
    output_dir: str | Path,
    top_k: int = 5,
    output_top_n: int = 20,
    configs: tuple[ModelConfig, ...] = DEFAULT_CONFIGS,
) -> dict[str, object]:
    started_at = datetime.now(UTC)
    output = Path(output_dir)
    output.mkdir(parents=True, exist_ok=True)

    transactions = load_transactions(input_path)
    split = global_time_split(
        transactions,
        train_fraction=0.80,
        min_train_products=2,
    )
    baseline = evaluate_popularity_baseline(
        split.train,
        split.test,
        split.eligible_users,
        top_k=top_k,
    )

    experiment_rows: list[dict[str, object]] = []
    for config in configs:
        model = UserKNNRecommender(config).fit(split.train)
        metrics = evaluate_model(
            model,
            split.test,
            split.eligible_users,
            top_k=top_k,
        )
        row = config.to_dict()
        row.update(metrics.to_dict(prefix="model_"))
        row.update(baseline.to_dict(prefix="baseline_"))
        row["delta_ndcg"] = metrics.ndcg - baseline.ndcg
        row["delta_recall"] = metrics.recall - baseline.recall
        experiment_rows.append(row)

    experiments = pd.DataFrame(experiment_rows).sort_values(
        ["model_ndcg", "model_recall", "model_user_coverage", "n_neighbors"],
        ascending=[False, False, False, True],
    )
    experiments.to_csv(output / "evaluation_results.csv", index=False)

    best_row = experiments.iloc[0].to_dict()
    best_config = ModelConfig(
        n_neighbors=int(best_row["n_neighbors"]),
        interaction_mode=str(best_row["interaction_mode"]),
        min_common_products=int(best_row["min_common_products"]),
        min_similarity=float(best_row["min_similarity"]),
        recency_half_life_days=float(best_row["recency_half_life_days"]),
    )
    model_version = _model_version(best_config, started_at)

    full_model = UserKNNRecommender(best_config).fit(transactions)
    recommendations = full_model.recommend_all(
        top_n=output_top_n,
        min_unique_products=2,
    )
    recommendation_rows = [
        {
            **asdict(recommendation),
            **asdict(full_model.profile_evidence(recommendation.user_id)),
            "model_version": model_version,
            "generated_at": started_at.isoformat(),
        }
        for recommendation in recommendations
    ]
    catalog = product_catalog(transactions)
    recommendation_frame = pd.DataFrame(recommendation_rows)
    if not recommendation_frame.empty:
        recommendation_frame["product_name"] = (
            recommendation_frame["product_id"].map(catalog).fillna("")
        )
    recommendation_frame.to_csv(output / "recommendations.csv", index=False)

    sample = recommendation_frame.copy()
    if not sample.empty:
        sample = sample.sort_values(["user_id", "rank"]).groupby("user_id").head(5)
        sample = sample.head(50)
    sample.to_csv(output / "sample_recommendations.csv", index=False)

    dataset_stats = _dataset_stats(transactions)
    quality_gate_passed = bool(
        best_row["model_ndcg"] > best_row["baseline_ndcg"]
        and best_row["model_recall"] >= best_row["baseline_recall"]
        and best_row["model_user_coverage"] > 0
    )
    summary: dict[str, object] = {
        "poc_status": "passed" if quality_gate_passed else "not_passed",
        "quality_gate_passed": quality_gate_passed,
        "model_version": model_version,
        "input_path": str(Path(input_path)),
        "started_at": started_at.isoformat(),
        "finished_at": datetime.now(UTC).isoformat(),
        "top_k": top_k,
        "output_top_n": output_top_n,
        "dataset": dataset_stats,
        "split": {
            "train_rows": len(split.train),
            "test_rows": len(split.test),
            "eligible_users": len(split.eligible_users),
            "cutoff": split.cutoff.isoformat() if split.cutoff is not None else None,
        },
        "best_config": best_config.to_dict(),
        "best_metrics": {
            key: _json_value(value)
            for key, value in best_row.items()
            if key.startswith("model_")
            or key.startswith("baseline_")
            or key.startswith("delta_")
        },
        "generated_recommendations": len(recommendation_frame),
        "users_with_generated_recommendations": (
            int(recommendation_frame["user_id"].nunique())
            if not recommendation_frame.empty
            else 0
        ),
    }
    (output / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    return summary


def _dataset_stats(transactions: pd.DataFrame) -> dict[str, object]:
    users = int(transactions["customer_id"].nunique())
    products = int(transactions["product_id"].nunique())
    interactions = int(
        transactions[["customer_id", "product_id"]].drop_duplicates().shape[0]
    )
    possible = users * products
    return {
        "rows": len(transactions),
        "orders": int(transactions["order_id"].nunique()),
        "users": users,
        "products": products,
        "unique_user_product_interactions": interactions,
        "matrix_sparsity": 1.0 - (interactions / possible if possible else 0.0),
    }


def _model_version(config: ModelConfig, timestamp: datetime) -> str:
    payload = json.dumps(config.to_dict(), sort_keys=True).encode("utf-8")
    digest = hashlib.sha256(payload).hexdigest()[:8]
    return f"user-knn-{timestamp.strftime('%Y%m%dT%H%M%SZ')}-{digest}"


def _json_value(value: object) -> object:
    if hasattr(value, "item"):
        return value.item()
    return value
