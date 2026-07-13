#!/usr/bin/env python3
"""Operational runner for independently selectable recommendation jobs."""

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SUPPORTED = {"fbt", "top_seller", "user_cf", "multi_behaviour", "reorder"}


def run(command: list[str], env: dict[str, str] | None = None) -> None:
    subprocess.run(command, cwd=ROOT, env=env, check=True)


def psql_base(args: argparse.Namespace) -> list[str]:
    return [args.psql, "-h", args.host, "-p", str(args.port), "-d", args.database,
            "-v", "ON_ERROR_STOP=1"]


def require(value: str | None, flag: str, algorithm: str) -> str:
    if not value:
        raise SystemExit(f"{flag} is required when {algorithm} is selected")
    return value


def parse_algorithms(raw: str) -> set[str]:
    selected = {value.strip() for value in raw.split(",") if value.strip()}
    unknown = selected - SUPPORTED
    if unknown:
        raise SystemExit(f"Unsupported algorithms: {sorted(unknown)}")
    if not selected:
        raise SystemExit("At least one algorithm must be selected")
    return selected


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--port", type=int, default=5431)
    parser.add_argument("--database", required=True)
    parser.add_argument("--psql", default="psql")
    parser.add_argument(
        "--algorithms",
        default="fbt,top_seller,user_cf,multi_behaviour",
        help="Comma-separated independent jobs; reorder requires explicit approval",
    )
    parser.add_argument("--order-csv")
    parser.add_argument("--user-cf-evaluation")
    parser.add_argument("--events-csv")
    parser.add_argument("--multi-evaluation")
    parser.add_argument("--reorder-business-approved", action="store_true")
    parser.add_argument("--reorder-horizon-days", type=int, default=30)
    parser.add_argument("--install", action="store_true")
    args = parser.parse_args()
    selected = parse_algorithms(args.algorithms)
    env = os.environ.copy()

    if args.install:
        run(psql_base(args) + ["-f", "recommendation_platform/sql/install_mvp.sql"], env)

    if "fbt" in selected:
        run(psql_base(args) + [
            "-c", "CALL recommendation.refresh_fbt_mvp(18,5,0.15,interval '36 hours');"
        ], env)

    # Top Seller is a live view installed by install_mvp.sql; no refresh job.
    if "top_seller" in selected:
        run(psql_base(args) + [
            "-c", "SELECT COUNT(*) AS top_seller_rows FROM recommendation.v_top_selling_products;"
        ], env)

    if "user_cf" in selected:
        order_csv = require(args.order_csv, "--order-csv", "user_cf")
        evaluation = require(
            args.user_cf_evaluation, "--user-cf-evaluation", "user_cf"
        )
        user_env = {**env, "PYTHONPATH": str(ROOT / "personalized_cf" / "src")}
        run([
            sys.executable, "personalized_cf/scripts/build_mvp_artifact.py",
            "--input", order_csv,
            "--evaluation-summary", evaluation,
            "--output", "personalized_cf/artifacts/mvp",
        ], user_env)
        manifest = json.loads(
            (ROOT / "personalized_cf/artifacts/mvp/manifest.json").read_text()
        )
        run(psql_base(args) + [
            "-v", f"model_version={manifest['model_version']}",
            "-v", f"source_watermark={manifest['source_watermark']}",
            "-v", f"source_sha256={manifest['source_sha256']}",
            "-f", "personalized_cf/sql/publish_mvp.sql",
        ], env)

    if "multi_behaviour" in selected:
        events_csv = require(args.events_csv, "--events-csv", "multi_behaviour")
        evaluation = require(
            args.multi_evaluation, "--multi-evaluation", "multi_behaviour"
        )
        multi_env = {**env, "PYTHONPATH": str(ROOT / "multi_behaviour" / "src")}
        run([
            sys.executable, "multi_behaviour/tools/build_mvp_artifact.py",
            "--events", events_csv,
            "--evaluation-summary", evaluation,
            "--output", "multi_behaviour/artifacts/mvp",
        ], multi_env)
        manifest = json.loads(
            (ROOT / "multi_behaviour/artifacts/mvp/manifest.json").read_text()
        )
        run(psql_base(args) + [
            "-v", f"model_version={manifest['model_version']}",
            "-v", f"source_watermark={manifest['source_watermark']}",
            "-v", f"source_sha256={manifest['source_sha256']}",
            "-v", f"weights_json={json.dumps(manifest['weights'], separators=(',', ':'))}",
            "-v", f"half_life_hours={manifest['half_life_hours']}",
            "-f", "multi_behaviour/sql/publish_mvp.sql",
        ], env)

    if "reorder" in selected:
        if not args.reorder_business_approved:
            raise SystemExit(
                "Reorder selected but --reorder-business-approved was not provided"
            )
        order_csv = require(args.order_csv, "--order-csv", "reorder")
        reorder_env = {**env, "PYTHONPATH": str(ROOT / "reorder" / "src")}
        run([
            sys.executable, "reorder/scripts/build_mvp_artifact.py",
            "--input", order_csv,
            "--output", "reorder/artifacts/mvp",
            "--horizon-days", str(args.reorder_horizon_days),
            "--business-approved",
        ], reorder_env)
        manifest = json.loads((ROOT / "reorder/artifacts/mvp/manifest.json").read_text())
        run(psql_base(args) + [
            "-v", f"model_version={manifest['model_version']}",
            "-v", f"source_watermark={manifest['source_watermark']}",
            "-v", f"source_sha256={manifest['source_sha256']}",
            "-v", f"horizon_days={manifest['horizon_days']}",
            "-v", "business_approved=1",
            "-f", "reorder/sql/publish_mvp.sql",
        ], env)

    run(psql_base(args) + [
        "-c", "SELECT * FROM recommendation.validate_mvp_state(); "
              "SELECT * FROM recommendation.v_mvp_health ORDER BY algorithm; "
              "SELECT * FROM recommendation.v_mvp_serving_counts ORDER BY algorithm;",
    ], env)


if __name__ == "__main__":
    main()
