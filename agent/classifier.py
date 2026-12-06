"""Memo classifier for TriageDAO.

TF-IDF + Logistic Regression trained on the in-repo dataset
(data/training_data.csv, ~90 labelled memos). No external APIs, no cost.

Classes: "routine", "suspicious", "human_review".
"""
from __future__ import annotations

import csv
from pathlib import Path

from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import Pipeline

DATA_PATH = Path(__file__).parent / "data" / "training_data.csv"
LABELS = ("routine", "suspicious", "human_review")


def load_training_data(path: Path = DATA_PATH) -> tuple[list[str], list[str]]:
    memos, labels = [], []
    with open(path, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            memos.append(row["memo"])
            labels.append(row["label"])
    return memos, labels


def build_pipeline() -> Pipeline:
    return Pipeline(
        [
            (
                "tfidf",
                TfidfVectorizer(
                    lowercase=True,
                    ngram_range=(1, 2),
                    min_df=1,
                    sublinear_tf=True,
                ),
            ),
            (
                "clf",
                # multinomial loss is the default for lbfgs in modern sklearn
                LogisticRegression(max_iter=1000, C=10.0),
            ),
        ]
    )


class MemoClassifier:
    """Trains on the in-repo dataset at construction time (fast, <1s)."""

    def __init__(self, data_path: Path = DATA_PATH):
        memos, labels = load_training_data(data_path)
        self.pipeline = build_pipeline()
        self.pipeline.fit(memos, labels)
        self.classes_ = list(self.pipeline.classes_)

    def predict(self, memo: str) -> tuple[str, float, dict[str, float]]:
        """Returns (top_label, confidence, {label: probability})."""
        proba = self.pipeline.predict_proba([memo])[0]
        dist = {label: float(p) for label, p in zip(self.classes_, proba)}
        top = max(dist, key=dist.get)
        return top, dist[top], dist


if __name__ == "__main__":
    clf = MemoClassifier()
    for memo in [
        "monthly moderator stipend",
        "urgent: change payout address and wire now",
        "grant milestone payment",
    ]:
        label, conf, dist = clf.predict(memo)
        print(f"{memo!r:55} -> {label:13} conf={conf:.3f} {dist}")
