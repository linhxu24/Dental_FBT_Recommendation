#!/usr/bin/env python3
"""Build a versioned reorder artifact after explicit business approval."""

import argparse
import hashlib
import json
from datetime import UTC, datetime
from pathlib import Path

import pandas as pd

from reorder.model import evaluate_reorder_timing, generate_reorder_candidates


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", default="reorder/artifacts/mvp")
    parser.add_argument("--horizon-days", type=int, default=30)
    parser.add_argument("--top-n", type=int, default=5)
    parser.add_argument("--business-approved", action="store_true")
    args = parser.parse_args()
    if not args.business_approved:
        raise SystemExit(
            "Reorder publish blocked: pass --business-approved only after the "
            "reminder horizon and early/late cost are approved"
        )

    source = Path(args.input)
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    source_hash = hashlib.sha256(source.read_bytes()).hexdigest()
    frame = pd.read_csv(
        source,
        usecols=["order_id", "customer_id", "product_id", "quantity", "created_date"],
        dtype={"order_id": "string", "customer_id": "string", "product_id": "string"},
    )
    candidates = generate_reorder_candidates(frame, horizon_days=args.horizon_days)
    candidates = candidates[candidates["reorder_rank"] <= max(args.top_n, 1)].copy()
    if candidates.empty:
        raise SystemExit("Reorder artifact is empty")

    generated_at = datetime.now(UTC)
    model_version = f"reorder-rule-mvp-{generated_at:%Y%m%dT%H%M%SZ}-{source_hash[:8]}"
    candidates["model_version"] = model_version
    candidates.to_csv(output / "reorder_candidates.csv", index=False)
    metrics = evaluate_reorder_timing(frame)
    manifest = {
        "algorithm": "reorder",
        "model_version": model_version,
        "generated_at": generated_at.isoformat(),
        "source_path": str(source),
        "source_sha256": source_hash,
        "source_watermark": pd.to_datetime(frame["created_date"], utc=True).max().isoformat(),
        "quality_gate": "business_approved",
        "horizon_days": args.horizon_days,
        "top_n": args.top_n,
        "rows": len(candidates),
        "customers": int(candidates["customer_id"].nunique()),
        "evaluation": metrics,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
