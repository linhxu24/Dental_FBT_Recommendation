import argparse
import json
from pathlib import Path

from .pipeline import run_poc


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run the User-based collaborative filtering POC",
    )
    parser.add_argument(
        "--input",
        default="data/data_2026.csv",
        help="Transaction CSV path",
    )
    parser.add_argument(
        "--output",
        default="personalized_cf/artifacts/latest",
        help="Artifact output directory",
    )
    parser.add_argument("--top-k", type=int, default=5, help="Offline evaluation K")
    parser.add_argument(
        "--output-top-n",
        type=int,
        default=20,
        help="Recommendations generated per eligible user",
    )
    return parser


def main() -> None:
    args = build_parser().parse_args()
    if args.top_k < 1 or args.output_top_n < 1:
        raise SystemExit("--top-k and --output-top-n must be positive")
    summary = run_poc(
        input_path=Path(args.input),
        output_dir=Path(args.output),
        top_k=args.top_k,
        output_top_n=args.output_top_n,
    )
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
