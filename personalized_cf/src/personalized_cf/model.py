from dataclasses import dataclass

import numpy as np
import pandas as pd
from scipy import sparse
from sklearn.neighbors import NearestNeighbors

from .config import ModelConfig


@dataclass(frozen=True)
class Recommendation:
    user_id: str
    product_id: str
    score: float
    rank: int
    neighbor_support_count: int


@dataclass(frozen=True)
class ProfileEvidence:
    user_id: str
    completed_orders: int
    unique_products: int
    valid_neighbor_count: int
    eligible: bool
    eligibility_reason: str


class UserKNNRecommender:
    def __init__(self, config: ModelConfig):
        self.config = config
        self.user_ids: tuple[str, ...] = ()
        self.product_ids: tuple[str, ...] = ()
        self.user_to_index: dict[str, int] = {}
        self.product_to_index: dict[str, int] = {}
        self.matrix: sparse.csr_matrix | None = None
        self.binary_matrix: sparse.csr_matrix | None = None
        self.neighbors: NearestNeighbors | None = None
        self.user_order_counts: dict[str, int] = {}
        self.user_product_counts: dict[str, int] = {}
        self.single_order_product_threshold = 5
        self._neighbor_cache: dict[int, tuple[np.ndarray, np.ndarray]] = {}

    def fit(self, transactions: pd.DataFrame) -> "UserKNNRecommender":
        interactions = self._build_interactions(transactions)
        if interactions.empty:
            raise ValueError("Cannot fit UserKNNRecommender on empty interactions")

        self.user_ids = tuple(sorted(interactions["customer_id"].astype(str).unique()))
        self.product_ids = tuple(sorted(interactions["product_id"].astype(str).unique()))
        self.user_to_index = {value: index for index, value in enumerate(self.user_ids)}
        self.product_to_index = {value: index for index, value in enumerate(self.product_ids)}

        rows = interactions["customer_id"].map(self.user_to_index).to_numpy()
        columns = interactions["product_id"].map(self.product_to_index).to_numpy()
        values = interactions["interaction_strength"].to_numpy(dtype=np.float64)
        shape = (len(self.user_ids), len(self.product_ids))
        self.matrix = sparse.csr_matrix((values, (rows, columns)), shape=shape)
        self.binary_matrix = self.matrix.copy()
        self.binary_matrix.data = np.ones_like(self.binary_matrix.data)

        self.neighbors = NearestNeighbors(metric="cosine", algorithm="brute", n_jobs=-1)
        self.neighbors.fit(self.matrix)
        self._neighbor_cache = {}
        self.user_order_counts = {
            str(user_id): int(count)
            for user_id, count in transactions.groupby("customer_id")["order_id"].nunique().items()
        }
        self.user_product_counts = {
            str(user_id): int(count)
            for user_id, count in transactions.groupby("customer_id")["product_id"].nunique().items()
        }
        basket_sizes = transactions.groupby("order_id")["product_id"].nunique()
        if not basket_sizes.empty:
            self.single_order_product_threshold = max(5, int(np.ceil(basket_sizes.quantile(0.75))))
        return self

    def recommend(self, user_id: str, top_n: int = 5) -> list[Recommendation]:
        self._assert_fitted()
        if top_n < 1 or user_id not in self.user_to_index:
            return []

        assert self.matrix is not None
        assert self.binary_matrix is not None
        assert self.neighbors is not None

        user_index = self.user_to_index[user_id]
        neighbor_indices, similarities = self._valid_neighbors(user_index)
        if neighbor_indices.size == 0:
            return []

        weighted_scores = sparse.csr_matrix(similarities.reshape(1, -1)) @ self.matrix[
            neighbor_indices
        ]
        scores = weighted_scores.toarray().ravel()
        support = np.asarray(
            (self.binary_matrix[neighbor_indices] > 0).sum(axis=0)
        ).ravel()

        seen_products = self.binary_matrix[user_index].indices
        scores[seen_products] = -np.inf
        candidate_indices = np.flatnonzero(np.isfinite(scores) & (scores > 0))
        ordered = sorted(
            candidate_indices,
            key=lambda index: (-scores[index], self.product_ids[index]),
        )[:top_n]

        return [
            Recommendation(
                user_id=user_id,
                product_id=self.product_ids[product_index],
                score=float(scores[product_index]),
                rank=rank,
                neighbor_support_count=int(support[product_index]),
            )
            for rank, product_index in enumerate(ordered, start=1)
        ]

    def recommend_all(
        self,
        top_n: int = 20,
        min_unique_products: int = 2,
        min_valid_neighbors: int = 5,
    ) -> list[Recommendation]:
        self._assert_fitted()
        assert self.binary_matrix is not None
        self._prime_neighbor_cache()
        output: list[Recommendation] = []
        for user_id in self.user_ids:
            evidence = self.profile_evidence(
                user_id,
                min_unique_products=min_unique_products,
                min_valid_neighbors=min_valid_neighbors,
            )
            if not evidence.eligible:
                continue
            output.extend(self.recommend(user_id, top_n=top_n))
        return output

    def profile_evidence(
        self,
        user_id: str,
        min_unique_products: int = 2,
        min_valid_neighbors: int = 5,
    ) -> ProfileEvidence:
        self._assert_fitted()
        if user_id not in self.user_to_index:
            return ProfileEvidence(user_id, 0, 0, 0, False, "unknown_user")
        user_index = self.user_to_index[user_id]
        neighbor_indices, _ = self._valid_neighbors(user_index)
        orders = self.user_order_counts.get(user_id, 0)
        products = self.user_product_counts.get(user_id, 0)
        neighbor_count = int(len(neighbor_indices))
        eligible = products >= min_unique_products and neighbor_count >= min_valid_neighbors
        if not eligible:
            reason = "insufficient_unique_products" if products < min_unique_products else "insufficient_valid_neighbors"
        elif orders >= 2 and products >= 3:
            reason = "high_confidence_repeat_profile"
        elif orders == 1 and products >= self.single_order_product_threshold:
            reason = "single_order_rich_profile"
        else:
            reason = "neighbor_supported_sparse_profile"
        return ProfileEvidence(user_id, orders, products, neighbor_count, eligible, reason)

    def seen_products(self, user_id: str) -> set[str]:
        self._assert_fitted()
        if user_id not in self.user_to_index:
            return set()
        assert self.binary_matrix is not None
        indices = self.binary_matrix[self.user_to_index[user_id]].indices
        return {self.product_ids[index] for index in indices}

    def _build_interactions(self, transactions: pd.DataFrame) -> pd.DataFrame:
        grouped = transactions.groupby(["customer_id", "product_id"], as_index=False).agg(
            order_count=("order_id", "nunique"),
            last_order_at=("created_date", "max"),
        )
        if self.config.interaction_mode == "binary":
            grouped["interaction_strength"] = 1.0
            return grouped

        reference_time = grouped["last_order_at"].max()
        age_days = (
            reference_time - grouped["last_order_at"]
        ).dt.total_seconds() / 86400.0
        recency_weight = np.power(
            0.5,
            age_days / self.config.recency_half_life_days,
        )
        grouped["interaction_strength"] = np.log1p(grouped["order_count"]) * recency_weight
        return grouped

    def _assert_fitted(self) -> None:
        if self.matrix is None or self.neighbors is None:
            raise RuntimeError("Model must be fitted before recommendation")

    def _valid_neighbors(self, user_index: int) -> tuple[np.ndarray, np.ndarray]:
        cached = self._neighbor_cache.get(user_index)
        if cached is not None:
            return cached
        assert self.matrix is not None
        assert self.binary_matrix is not None
        assert self.neighbors is not None
        query = self.matrix[user_index]
        requested_neighbors = min(self.config.n_neighbors + 1, len(self.user_ids))
        distances, indices = self.neighbors.kneighbors(
            query, n_neighbors=requested_neighbors, return_distance=True
        )
        neighbor_indices = indices[0]
        similarities = 1.0 - distances[0]
        not_self = neighbor_indices != user_index
        neighbor_indices = neighbor_indices[not_self]
        similarities = similarities[not_self]
        if neighbor_indices.size == 0:
            return neighbor_indices, similarities
        overlap = (
            self.binary_matrix[neighbor_indices] @ self.binary_matrix[user_index].T
        ).toarray().ravel()
        valid = (
            (similarities > self.config.min_similarity)
            & (overlap >= self.config.min_common_products)
        )
        result = (neighbor_indices[valid], similarities[valid])
        self._neighbor_cache[user_index] = result
        return result

    def _prime_neighbor_cache(self) -> None:
        if len(self._neighbor_cache) == len(self.user_ids):
            return
        assert self.matrix is not None
        assert self.binary_matrix is not None
        assert self.neighbors is not None
        requested = min(self.config.n_neighbors + 1, len(self.user_ids))
        distances, indices = self.neighbors.kneighbors(
            self.matrix, n_neighbors=requested, return_distance=True
        )
        for user_index in range(len(self.user_ids)):
            neighbor_indices = indices[user_index]
            similarities = 1.0 - distances[user_index]
            not_self = neighbor_indices != user_index
            neighbor_indices = neighbor_indices[not_self]
            similarities = similarities[not_self]
            overlap = (
                self.binary_matrix[neighbor_indices]
                @ self.binary_matrix[user_index].T
            ).toarray().ravel()
            valid = (
                (similarities > self.config.min_similarity)
                & (overlap >= self.config.min_common_products)
            )
            self._neighbor_cache[user_index] = (
                neighbor_indices[valid], similarities[valid]
            )
