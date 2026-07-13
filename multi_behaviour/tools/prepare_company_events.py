#!/usr/bin/env python3
"""Normalize the company analytics export for Multi-behaviour replay."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import pandas as pd

from multi_behaviour.company_events import normalize_company_events


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--summary", required=True)
    parser.add_argument("--session-gap-minutes", type=int, default=30)
    args = parser.parse_args()

    raw = pd.read_csv(args.input, dtype="string")
    events, summary = normalize_company_events(raw, args.session_gap_minutes)
    output = Path(args.output)
    summary_path = Path(args.summary)
    output.parent.mkdir(parents=True, exist_ok=True)
    summary_path.parent.mkdir(parents=True, exist_ok=True)
    events.to_csv(output, index=False)
    summary_path.write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
