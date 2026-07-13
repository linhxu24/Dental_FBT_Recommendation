#!/usr/bin/env python3
"""Build versioned item-similarity artifact for online session serving."""

import argparse
import hashlib
import json
from dataclasses import asdict
from datetime import UTC, datetime
from pathlib import Path

import pandas as pd

from multi_behaviour.model import WeightedBehaviourRecommender


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--events", required=True)
    parser.add_argument("--evaluation-summary", required=True)
    parser.add_argument("--output", default="multi_behaviour/artifacts/mvp")
    parser.add_argument("--top-n", type=int, default=50)
    parser.add_argument("--min-support-sessions", type=int, default=2)
    args = parser.parse_args()
    source = Path(args.events)
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    source_hash = hashlib.sha256(source.read_bytes()).hexdigest()
    generated_at = datetime.now(UTC)
    model_version = f"weighted-behaviour-mvp-{generated_at:%Y%m%dT%H%M%SZ}-{source_hash[:8]}"
    evaluation = json.loads(Path(args.evaluation_summary).read_text(encoding="utf-8"))
    if evaluation.get("offline_quality_gate") != "passed":
        raise SystemExit("Multi-behaviour publish blocked: offline quality gate not passed")
    approved = evaluation["best_config"]
    weights = {key: float(value) for key, value in approved["weights"].items()}
    half_life_hours = float(approved["half_life_hours"])
    events = pd.read_csv(source, dtype="string")
    model = WeightedBehaviourRecommender(weights, half_life_hours).fit(events)
    similarities = model.export_similarities(args.top_n, args.min_support_sessions)
    frame = pd.DataFrame([asdict(item) for item in similarities]).rename(columns={"rank": "recommendation_rank"})
    frame["model_version"] = model_version
    frame.to_csv(output / "item_similarities.csv", index=False)
    parsed_time = pd.to_datetime(events["event_at"], utc=True)
    manifest = {
        "algorithm": "multi_behaviour",
        "model_version": model_version,
        "generated_at": generated_at.isoformat(),
        "source_path": str(source),
        "source_sha256": source_hash,
        "source_watermark": parsed_time.max().isoformat(),
        "weights": weights,
        "half_life_hours": half_life_hours,
        "quality_summary": args.evaluation_summary,
        "quality_gate": "passed",
        "rows": len(frame),
        "products": int(frame["product_id"].nunique()) if not frame.empty else 0,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
