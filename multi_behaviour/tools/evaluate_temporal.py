#!/usr/bin/env python3
"""Temporal offline evaluation for weighted session-intent recommendation."""

from __future__ import annotations

import argparse
import json
from dataclasses import asdict
from itertools import product
from math import log2
from pathlib import Path

import pandas as pd

from multi_behaviour.model import DEFAULT_EVENT_WEIGHTS, WeightedBehaviourRecommender


WEIGHT_PROFILES = {
    "flat": {key: (1.0 if value > 0 else -1.0) for key, value in DEFAULT_EVENT_WEIGHTS.items()},
    "default": DEFAULT_EVENT_WEIGHTS,
    "intent_heavy": {
        "search_result_click": 1.0, "product_click": 2.0, "product_view": 2.0,
        "add_to_wishlist": 5.0, "add_to_cart": 10.0, "begin_checkout": 12.0,
        "purchase": 14.0, "remove_from_cart": -5.0,
    },
}

MODEL_WEIGHT_PROFILES = ("default", "intent_heavy")


def split_sessions(events: pd.DataFrame) -> tuple[pd.DataFrame, pd.DataFrame, pd.DataFrame]:
    parsed = events.copy()
    parsed["event_at"] = pd.to_datetime(parsed["event_at"], utc=True)
    session_time = parsed.groupby("session_id")["event_at"].max().sort_values()
    train_end, val_end = int(len(session_time) * 0.70), int(len(session_time) * 0.85)
    train_ids = set(session_time.index[:train_end])
    val_ids = set(session_time.index[train_end:val_end])
    return (
        parsed[parsed["session_id"].isin(train_ids)].copy(),
        parsed[parsed["session_id"].isin(val_ids)].copy(),
        parsed[~parsed["session_id"].isin(train_ids | val_ids)].copy(),
    )


def target_and_context(
    session: pd.DataFrame,
    target_event_type: str,
    novel_target_only: bool,
) -> tuple[str, pd.DataFrame] | None:
    target_rows = session[session["event_type"] == target_event_type].sort_values("event_at")
    if target_rows.empty:
        return None
    target_row = target_rows.iloc[-1]
    context = session[session["event_at"] < target_row["event_at"]]
    if context.empty:
        return None
    target = str(target_row["product_id"])
    if novel_target_only and target in set(context["product_id"].astype(str)):
        return None
    return target, context


def evaluate_model(
    model: WeightedBehaviourRecommender,
    events: pd.DataFrame,
    top_k: int,
    target_event_type: str = "purchase",
    novel_target_only: bool = False,
) -> dict[str, float]:
    hits, recalls, ndcgs, reciprocal_ranks = [], [], [], []
    recommended: set[str] = set()
    covered = 0
    for _, session in events.groupby("session_id", sort=False):
        target_context = target_and_context(
            session, target_event_type, novel_target_only
        )
        if target_context is None:
            continue
        target, context = target_context
        ranked = [item.product_id for item in model.recommend(context, top_n=top_k)]
        if ranked:
            covered += 1
            recommended.update(ranked)
        rank = ranked.index(target) + 1 if target in ranked else 0
        hit = float(rank > 0)
        hits.append(hit)
        recalls.append(hit)
        ndcgs.append(1.0 / log2(rank + 1) if rank else 0.0)
        reciprocal_ranks.append(1.0 / rank if rank else 0.0)
    count = len(hits)
    return {
        "hit_rate": sum(hits) / count if count else 0.0,
        "recall": sum(recalls) / count if count else 0.0,
        "ndcg": sum(ndcgs) / count if count else 0.0,
        "mrr": sum(reciprocal_ranks) / count if count else 0.0,
        "session_coverage": covered / count if count else 0.0,
        "catalog_coverage": len(recommended) / len(model.product_ids) if model.product_ids else 0.0,
        "evaluated_sessions": count,
    }


def evaluate_popularity(
    train: pd.DataFrame,
    test: pd.DataFrame,
    top_k: int,
    target_event_type: str = "purchase",
    novel_target_only: bool = False,
) -> dict[str, float]:
    popular = list(
        train[train["event_type"] == target_event_type].groupby("product_id")["session_id"]
        .nunique().sort_values(ascending=False, kind="stable").index.astype(str)
    )
    hits, ndcgs, reciprocal_ranks = [], [], []
    recommended: set[str] = set()
    for _, session in test.groupby("session_id", sort=False):
        target_context = target_and_context(
            session, target_event_type, novel_target_only
        )
        if target_context is None:
            continue
        target, context = target_context
        seen = set(context["product_id"].astype(str))
        ranked = [item for item in popular if item not in seen][:top_k]
        recommended.update(ranked)
        rank = ranked.index(target) + 1 if target in ranked else 0
        hits.append(float(rank > 0))
        ndcgs.append(1.0 / log2(rank + 1) if rank else 0.0)
        reciprocal_ranks.append(1.0 / rank if rank else 0.0)
    count = len(hits)
    return {
        "hit_rate": sum(hits) / count if count else 0.0,
        "recall": sum(hits) / count if count else 0.0,
        "ndcg": sum(ndcgs) / count if count else 0.0,
        "mrr": sum(reciprocal_ranks) / count if count else 0.0,
        "session_coverage": 1.0 if count else 0.0,
        "catalog_coverage": len(recommended) / train["product_id"].nunique(),
        "evaluated_sessions": count,
    }


def gate(
    model: dict[str, float],
    baseline: dict[str, float],
    flat_baseline: dict[str, float],
) -> dict[str, bool]:
    return {
        "hit_rate_gt_baseline": model["hit_rate"] > baseline["hit_rate"],
        "recall_gt_baseline": model["recall"] > baseline["recall"],
        "ndcg_gt_baseline": model["ndcg"] > baseline["ndcg"],
        "session_coverage_ge_90pct": model["session_coverage"] >= 0.90,
        "catalog_coverage_gt_baseline": model["catalog_coverage"] > baseline["catalog_coverage"],
        "ndcg_gt_flat_co_visitation": model["ndcg"] > flat_baseline["ndcg"],
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--events", default="data/multi-behaviour-data/events.csv")
    parser.add_argument("--output", default="output/evaluation/multi_behaviour")
    parser.add_argument("--top-k", type=int, default=5)
    parser.add_argument("--target-event-type", default="purchase")
    parser.add_argument("--novel-target-only", action="store_true")
    parser.add_argument("--evidence-scope", default="synthetic_offline_only")
    args = parser.parse_args()
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    events = pd.read_csv(args.events, dtype="string")
    train, validation, test = split_sessions(events)
    validation_baseline = evaluate_popularity(
        train,
        validation,
        args.top_k,
        args.target_event_type,
        args.novel_target_only,
    )

    rows: list[dict[str, object]] = []
    for profile_name, half_life in product(WEIGHT_PROFILES, [1.0, 6.0, 24.0]):
        model = WeightedBehaviourRecommender(WEIGHT_PROFILES[profile_name], half_life).fit(train)
        metrics = evaluate_model(
            model,
            validation,
            args.top_k,
            args.target_event_type,
            args.novel_target_only,
        )
        rows.append({
            "weight_profile": profile_name,
            "candidate_role": "model" if profile_name in MODEL_WEIGHT_PROFILES else "baseline",
            "half_life_hours": half_life,
            **metrics,
        })
    sweep = pd.DataFrame(rows).sort_values(["ndcg", "recall", "hit_rate"], ascending=False)
    sweep.to_csv(output / "validation_sweep.csv", index=False)
    best = sweep[sweep["candidate_role"] == "model"].iloc[0]

    train_validation = pd.concat([train, validation], ignore_index=True)
    final_model = WeightedBehaviourRecommender(
        WEIGHT_PROFILES[str(best["weight_profile"])], float(best["half_life_hours"])
    ).fit(train_validation)
    model_metrics = evaluate_model(
        final_model,
        test,
        args.top_k,
        args.target_event_type,
        args.novel_target_only,
    )
    flat_model = WeightedBehaviourRecommender(WEIGHT_PROFILES["flat"], 24.0).fit(train_validation)
    flat_metrics = evaluate_model(
        flat_model,
        test,
        args.top_k,
        args.target_event_type,
        args.novel_target_only,
    )
    baseline_metrics = evaluate_popularity(
        train_validation,
        test,
        args.top_k,
        args.target_event_type,
        args.novel_target_only,
    )
    checks = gate(model_metrics, baseline_metrics, flat_metrics)
    offline_passed = all(checks.values())
    summary = {
        "evidence_scope": args.evidence_scope,
        "evaluation_target": args.target_event_type,
        "novel_target_only": args.novel_target_only,
        "offline_quality_gate": "passed" if offline_passed else "not_passed",
        "mvp_status": (
            "conditionally_ready_pending_online_ab_test"
            if offline_passed and args.evidence_scope != "synthetic_offline_only"
            else "conditionally_ready_pending_real_events_and_online_ab_test"
            if offline_passed
            else "not_passed"
        ),
        "split": {
            "train_sessions": int(train["session_id"].nunique()),
            "validation_sessions": int(validation["session_id"].nunique()),
            "test_sessions": int(test["session_id"].nunique()),
        },
        "best_config": {
            "weight_profile": str(best["weight_profile"]),
            "half_life_hours": float(best["half_life_hours"]),
            "weights": WEIGHT_PROFILES[str(best["weight_profile"])],
        },
        "model": model_metrics,
        "top_seller_baseline": baseline_metrics,
        "flat_co_visitation_baseline": flat_metrics,
        "checks": checks,
        "limitations": [
            "The target event must have a product ID and occur after its context.",
            "Offline quality does not prove CTR, add-to-cart or conversion lift.",
            "Latency, inventory filtering and exposure attribution require application integration.",
        ],
    }
    (output / "evaluation_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    pd.DataFrame([{**{f"model_{k}": v for k, v in model_metrics.items()},
                       **{f"baseline_{k}": v for k, v in baseline_metrics.items()}}]).to_csv(
        output / "test_results.csv", index=False
    )
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
