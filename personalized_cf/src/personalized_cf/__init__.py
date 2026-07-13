"""User-based collaborative filtering POC."""

from .config import ModelConfig
from .model import UserKNNRecommender

__all__ = ["ModelConfig", "UserKNNRecommender"]
