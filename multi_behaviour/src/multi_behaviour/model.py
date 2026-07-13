from dataclasses import dataclass

import numpy as np
import pandas as pd
from scipy import sparse


DEFAULT_EVENT_WEIGHTS: dict[str, float] = {
    "search_result_click": 1.0,
    "product_click": 2.0,
    "product_view": 3.0,
    "add_to_wishlist": 5.0,
    "add_to_cart": 8.0,
    "begin_checkout": 10.0,
    "purchase": 12.0,
    "remove_from_cart": -5.0,
}


@dataclass(frozen=True)
class BehaviourRecommendation:
    product_id: str
    score: float
    rank: int
    reason_product_id: str


@dataclass(frozen=True)
class ItemSimilarity:
    product_id: str
    related_product_id: str
    similarity_score: float
    support_session_count: int
    rank: int


class WeightedBehaviourRecommender:
    """Weighted session intent plus item co-visitation; no FBT dependency."""

    def __init__(
        self,
        event_weights: dict[str, float] | None = None,
        half_life_hours: float = 24.0,
    ) -> None:
        if half_life_hours <= 0:
            raise ValueError("half_life_hours must be positive")
        self.event_weights = event_weights or DEFAULT_EVENT_WEIGHTS.copy()
        self.half_life_hours = half_life_hours
        self.product_ids: tuple[str, ...] = ()
        self.product_to_index: dict[str, int] = {}
        self.similarity: sparse.csr_matrix | None = None
        self.session_support: sparse.csr_matrix | None = None

    def fit(self, events: pd.DataFrame) -> "WeightedBehaviourRecommender":
        clean = validate_events(events)
        positive = clean[clean["event_type"].map(self.event_weights).fillna(0) > 0].copy()
        if positive.empty:
            raise ValueError("No positive behaviour events available for fitting")
        positive["weight"] = positive["event_type"].map(self.event_weights)
        session_items = positive.groupby(
            ["session_id", "product_id"], as_index=False
        )["weight"].sum()

        sessions = tuple(sorted(session_items["session_id"].unique()))
        self.product_ids = tuple(sorted(session_items["product_id"].unique()))
        session_to_index = {value: index for index, value in enumerate(sessions)}
        self.product_to_index = {
            value: index for index, value in enumerate(self.product_ids)
        }
        matrix = sparse.csr_matrix(
            (
                session_items["weight"].to_numpy(dtype=float),
                (
                    session_items["session_id"].map(session_to_index).to_numpy(),
                    session_items["product_id"].map(self.product_to_index).to_numpy(),
                ),
            ),
            shape=(len(sessions), len(self.product_ids)),
        )
        binary = matrix.copy()
        binary.data = np.ones_like(binary.data)
        self.session_support = (binary.T @ binary).tocsr()
        self.session_support.setdiag(0)
        self.session_support.eliminate_zeros()
        gram = (matrix.T @ matrix).tocsr()
        gram.setdiag(0)
        gram.eliminate_zeros()
        norms = np.sqrt(np.asarray(matrix.power(2).sum(axis=0)).ravel())
        denominator = norms[:, None] * norms[None, :]
        rows, columns = gram.nonzero()
        values = gram.data / denominator[rows, columns]
        self.similarity = sparse.csr_matrix(
            (values, (rows, columns)), shape=gram.shape
        )
        return self

    def recommend(
        self,
        session_events: pd.DataFrame,
        top_n: int = 5,
    ) -> list[BehaviourRecommendation]:
        if self.similarity is None:
            raise RuntimeError("Model must be fitted before recommendation")
        if top_n < 1:
            return []
        events = validate_events(session_events)
        if events.empty:
            return []

        reference = events["event_at"].max()
        age_hours = (reference - events["event_at"]).dt.total_seconds() / 3600.0
        events = events.copy()
        events["base_weight"] = events["event_type"].map(self.event_weights).fillna(0.0)
        events["intent_weight"] = events["base_weight"] * np.power(
            0.5, age_hours / self.half_life_hours
        )
        intent = events.groupby("product_id")["intent_weight"].sum()

        vector = np.zeros(len(self.product_ids), dtype=float)
        for product_id, weight in intent.items():
            index = self.product_to_index.get(str(product_id))
            if index is not None and weight > 0:
                vector[index] = float(weight)
        if not np.any(vector > 0):
            return []

        scores = (sparse.csr_matrix(vector) @ self.similarity).toarray().ravel()
        seen = set(events["product_id"].astype(str))
        for product_id in seen:
            index = self.product_to_index.get(product_id)
            if index is not None:
                scores[index] = 0.0

        candidates = np.flatnonzero(scores > 0)
        ordered = sorted(
            candidates,
            key=lambda index: (-scores[index], self.product_ids[index]),
        )[:top_n]
        recommendations: list[BehaviourRecommendation] = []
        for rank, index in enumerate(ordered, start=1):
            candidate_relations = self.similarity[:, index].toarray().ravel()
            contribution = vector * candidate_relations
            reason_index = int(np.argmax(contribution))
            recommendations.append(
                BehaviourRecommendation(
                    product_id=self.product_ids[index],
                    score=float(scores[index]),
                    rank=rank,
                    reason_product_id=self.product_ids[reason_index],
                )
            )
        return recommendations

    def export_similarities(
        self,
        top_n_per_product: int = 50,
        min_support_sessions: int = 2,
    ) -> list[ItemSimilarity]:
        if self.similarity is None or self.session_support is None:
            raise RuntimeError("Model must be fitted before export")
        output: list[ItemSimilarity] = []
        for source_index, product_id in enumerate(self.product_ids):
            row = self.similarity.getrow(source_index)
            candidates = []
            for related_index, score in zip(row.indices, row.data, strict=True):
                support = int(self.session_support[source_index, related_index])
                if score > 0 and support >= min_support_sessions:
                    candidates.append((int(related_index), float(score), support))
            candidates.sort(key=lambda item: (-item[1], -item[2], self.product_ids[item[0]]))
            for rank, (related_index, score, support) in enumerate(
                candidates[:top_n_per_product], start=1
            ):
                output.append(ItemSimilarity(
                    product_id=product_id,
                    related_product_id=self.product_ids[related_index],
                    similarity_score=score,
                    support_session_count=support,
                    rank=rank,
                ))
        return output


def validate_events(events: pd.DataFrame) -> pd.DataFrame:
    required = {"event_id", "session_id", "product_id", "event_type", "event_at"}
    missing = required.difference(events.columns)
    if missing:
        raise ValueError(f"Missing behaviour columns: {sorted(missing)}")
    clean = events.copy()
    clean["event_at"] = pd.to_datetime(clean["event_at"], errors="coerce", utc=True)
    clean = clean.dropna(subset=list(required))
    for column in ("event_id", "session_id", "product_id", "event_type"):
        clean[column] = clean[column].astype(str).str.strip()
    return clean.drop_duplicates("event_id").sort_values("event_at")
