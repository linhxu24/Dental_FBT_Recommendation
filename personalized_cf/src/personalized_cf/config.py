from dataclasses import asdict, dataclass


@dataclass(frozen=True)
class ModelConfig:
    n_neighbors: int = 20
    interaction_mode: str = "binary"
    min_common_products: int = 1
    min_similarity: float = 0.0
    recency_half_life_days: float = 90.0

    def __post_init__(self) -> None:
        if self.n_neighbors < 1:
            raise ValueError("n_neighbors must be positive")
        if self.interaction_mode not in {"binary", "weighted"}:
            raise ValueError("interaction_mode must be binary or weighted")
        if self.min_common_products < 1:
            raise ValueError("min_common_products must be positive")
        if not 0 <= self.min_similarity <= 1:
            raise ValueError("min_similarity must be between 0 and 1")
        if self.recency_half_life_days <= 0:
            raise ValueError("recency_half_life_days must be positive")

    def to_dict(self) -> dict[str, object]:
        return asdict(self)
