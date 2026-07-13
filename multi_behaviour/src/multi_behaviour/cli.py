import argparse

import pandas as pd

from .model import WeightedBehaviourRecommender


def main() -> None:
    parser = argparse.ArgumentParser(description="Weighted Multi-behaviour POC")
    parser.add_argument("--events", default="multi_behaviour/data/sample_events.csv")
    parser.add_argument("--session-id", default="demo")
    parser.add_argument("--top-n", type=int, default=5)
    args = parser.parse_args()

    events = pd.read_csv(args.events, dtype="string")
    model = WeightedBehaviourRecommender().fit(events)
    session = events[events["session_id"] == str(args.session_id)]
    recommendations = model.recommend(session, top_n=args.top_n)
    print(f"Weighted recommendations for session {args.session_id}:")
    if not recommendations:
        print("No recommendation. Check session history and co-visitation data.")
    for item in recommendations:
        print(
            f"{item.rank}. product={item.product_id} score={item.score:.4f} "
            f"because={item.reason_product_id}"
        )


if __name__ == "__main__":
    main()
