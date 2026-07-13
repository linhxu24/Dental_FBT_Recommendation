#!/usr/bin/env python3
"""Local serving latency benchmark for the locked synthetic configuration."""

import argparse
import json
from pathlib import Path
from time import perf_counter

import numpy as np
import pandas as pd

from multi_behaviour.model import WeightedBehaviourRecommender


LOCKED_WEIGHTS = {
    "search_result_click": 1.0, "product_click": 2.0, "product_view": 2.0,
    "add_to_wishlist": 5.0, "add_to_cart": 10.0, "begin_checkout": 12.0,
    "purchase": 14.0, "remove_from_cart": -5.0,
}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--events", default="data/multi-behaviour-data/events.csv")
    parser.add_argument("--output", default="output/evaluation/multi_behaviour/latency.json")
    parser.add_argument("--samples", type=int, default=500)
    args = parser.parse_args()
    events = pd.read_csv(args.events, dtype="string")
    events["event_at"] = pd.to_datetime(events["event_at"], utc=True)
    session_times = events.groupby("session_id")["event_at"].max().sort_values()
    train_ids = set(session_times.index[:int(len(session_times) * 0.85)])
    train = events[events["session_id"].isin(train_ids)]
    test = events[~events["session_id"].isin(train_ids)]
    fit_start = perf_counter()
    model = WeightedBehaviourRecommender(LOCKED_WEIGHTS, 24.0).fit(train)
    fit_seconds = perf_counter() - fit_start
    timings = []
    for _, session in list(test.groupby("session_id", sort=False))[:args.samples]:
        context = session[session["event_type"] != "purchase"]
        start = perf_counter()
        model.recommend(context, top_n=5)
        timings.append((perf_counter() - start) * 1000)
    result = {
        "environment": "local_single_process_poc",
        "samples": len(timings),
        "fit_seconds": fit_seconds,
        "p50_ms": float(np.percentile(timings, 50)),
        "p95_ms": float(np.percentile(timings, 95)),
        "p99_ms": float(np.percentile(timings, 99)),
        "max_ms": float(max(timings)),
        "sla_p95_ms": 100.0,
        "p95_passed": float(np.percentile(timings, 95)) <= 100.0,
        "note": "Does not include network, session-store or inventory-filter latency.",
    }
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, indent=2), encoding="utf-8")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
