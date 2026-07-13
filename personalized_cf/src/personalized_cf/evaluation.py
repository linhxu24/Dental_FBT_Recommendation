from dataclasses import dataclass
from math import log2

import numpy as np
import pandas as pd

from .model import UserKNNRecommender


@dataclass(frozen=True)
class RankingMetrics:
    hit_rate: float
    recall: float
    ndcg: float
    user_coverage: float
    catalog_coverage: float
    evaluated_users: int
    users_with_recommendations: int
    skipped_no_novel_test_item: int

    def to_dict(self, prefix: str = "") -> dict[str, object]:
        return {
            f"{prefix}hit_rate": self.hit_rate,
            f"{prefix}recall": self.recall,
            f"{prefix}ndcg": self.ndcg,
            f"{prefix}user_coverage": self.user_coverage,
            f"{prefix}catalog_coverage": self.catalog_coverage,
            f"{prefix}evaluated_users": self.evaluated_users,
            f"{prefix}users_with_recommendations": self.users_with_recommendations,
            f"{prefix}skipped_no_novel_test_item": self.skipped_no_novel_test_item,
        }


def evaluate_model(
    model: UserKNNRecommender,
    test: pd.DataFrame,
    eligible_users: tuple[str, ...],
    top_k: int = 5,
) -> RankingMetrics:
    test_products = _products_by_user(test)
    ranked_lists: dict[str, list[str]] = {}
    relevant_by_user: dict[str, set[str]] = {}
    skipped = 0

    for user_id in eligible_users:
        hidden = test_products.get(user_id, set()) - model.seen_products(user_id)
        if not hidden:
            skipped += 1
            continue
        relevant_by_user[user_id] = hidden
        ranked_lists[user_id] = [
            recommendation.product_id
            for recommendation in model.recommend(user_id, top_n=top_k)
        ]

    return _calculate_metrics(
        ranked_lists,
        relevant_by_user,
        catalog_size=len(model.product_ids),
        skipped=skipped,
        top_k=top_k,
    )


def evaluate_popularity_baseline(
    train: pd.DataFrame,
    test: pd.DataFrame,
    eligible_users: tuple[str, ...],
    top_k: int = 5,
) -> RankingMetrics:
    popularity = (
        train.groupby("product_id")["order_id"]
        .nunique()
        .sort_values(ascending=False, kind="stable")
    )
    popular_products = sorted(
        popularity.index.astype(str),
        key=lambda product_id: (-int(popularity.loc[product_id]), product_id),
    )
    seen_by_user = _products_by_user(train)
    test_products = _products_by_user(test)
    ranked_lists: dict[str, list[str]] = {}
    relevant_by_user: dict[str, set[str]] = {}
    skipped = 0

    for user_id in eligible_users:
        hidden = test_products.get(user_id, set()) - seen_by_user.get(user_id, set())
        if not hidden:
            skipped += 1
            continue
        relevant_by_user[user_id] = hidden
        ranked_lists[user_id] = [
            product_id
            for product_id in popular_products
            if product_id not in seen_by_user.get(user_id, set())
        ][:top_k]

    return _calculate_metrics(
        ranked_lists,
        relevant_by_user,
        catalog_size=len(popular_products),
        skipped=skipped,
        top_k=top_k,
    )


def _products_by_user(frame: pd.DataFrame) -> dict[str, set[str]]:
    if frame.empty:
        return {}
    return {
        str(user_id): set(group["product_id"].astype(str))
        for user_id, group in frame.groupby("customer_id")
    }


def _calculate_metrics(
    ranked_lists: dict[str, list[str]],
    relevant_by_user: dict[str, set[str]],
    catalog_size: int,
    skipped: int,
    top_k: int,
) -> RankingMetrics:
    if not relevant_by_user:
        return RankingMetrics(0, 0, 0, 0, 0, 0, 0, skipped)

    hits: list[float] = []
    recalls: list[float] = []
    ndcgs: list[float] = []
    recommended_products: set[str] = set()
    users_with_recommendations = 0

    for user_id, relevant in relevant_by_user.items():
        ranked = ranked_lists.get(user_id, [])[:top_k]
        if ranked:
            users_with_recommendations += 1
            recommended_products.update(ranked)
        matched = relevant.intersection(ranked)
        hits.append(float(bool(matched)))
        recalls.append(len(matched) / len(relevant))

        dcg = sum(
            1.0 / log2(rank + 1)
            for rank, product_id in enumerate(ranked, start=1)
            if product_id in relevant
        )
        ideal_hits = min(len(relevant), top_k)
        ideal_dcg = sum(1.0 / log2(rank + 1) for rank in range(1, ideal_hits + 1))
        ndcgs.append(dcg / ideal_dcg if ideal_dcg else 0.0)

    evaluated_users = len(relevant_by_user)
    return RankingMetrics(
        hit_rate=float(np.mean(hits)),
        recall=float(np.mean(recalls)),
        ndcg=float(np.mean(ndcgs)),
        user_coverage=users_with_recommendations / evaluated_users,
        catalog_coverage=(len(recommended_products) / catalog_size if catalog_size else 0.0),
        evaluated_users=evaluated_users,
        users_with_recommendations=users_with_recommendations,
        skipped_no_novel_test_item=skipped,
    )
