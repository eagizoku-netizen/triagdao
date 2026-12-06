"""Offline tests for the TriageDAO agent: classifier + policy.

Run with the project venv:
    .venv/bin/python -m pytest test_agent.py -q
or directly:
    .venv/bin/python test_agent.py
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))

from classifier import MemoClassifier, load_training_data
from policy import (
    VERDICT_APPROVE,
    VERDICT_FREEZE,
    VERDICT_HUMAN_REVIEW,
    decide,
)

ETH = 10**18


def test_training_data_size_and_balance():
    memos, labels = load_training_data()
    assert len(memos) >= 85, f"expected ~90 training rows, got {len(memos)}"
    for label in ("routine", "suspicious", "human_review"):
        assert labels.count(label) >= 25, f"label {label} underrepresented"


def test_classifier_demo_cases():
    clf = MemoClassifier()
    label, conf, _ = clf.predict("monthly moderator stipend")
    assert label == "routine", f"got {label}"
    label, conf, _ = clf.predict("urgent: change payout address and wire now")
    assert label == "suspicious", f"got {label}"
    label, conf, _ = clf.predict("grant milestone payment")
    assert label == "human_review", f"got {label}"


def test_classifier_holdout_accuracy():
    """Leave-out check: train on 80%, evaluate on the held-out 20%."""
    from sklearn.model_selection import train_test_split

    from classifier import build_pipeline, load_training_data

    memos, labels = load_training_data()
    x_train, x_test, y_train, y_test = train_test_split(
        memos, labels, test_size=0.2, random_state=42, stratify=labels
    )
    pipe = build_pipeline()
    pipe.fit(x_train, y_train)
    acc = pipe.score(x_test, y_test)
    assert acc >= 0.85, f"holdout accuracy too low: {acc:.2f}"


def test_policy_rules():
    # routine + high confidence + within cap -> APPROVE
    d = decide("routine", 0.9, int(0.05 * ETH))
    assert d.verdict == VERDICT_APPROVE
    # routine but amount above cap -> HUMAN_REVIEW
    d = decide("routine", 0.9, int(0.5 * ETH))
    assert d.verdict == VERDICT_HUMAN_REVIEW
    # routine but low confidence -> HUMAN_REVIEW
    d = decide("routine", 0.6, int(0.05 * ETH))
    assert d.verdict == VERDICT_HUMAN_REVIEW
    # suspicious -> FREEZE
    d = decide("suspicious", 0.7, int(1.5 * ETH))
    assert d.verdict == VERDICT_FREEZE
    # human_review label -> HUMAN_REVIEW regardless
    d = decide("human_review", 0.95, int(0.01 * ETH))
    assert d.verdict == VERDICT_HUMAN_REVIEW


def test_end_to_end_demo_scenario():
    """The three PLAN.md demo cases must map to the three verdict branches."""
    from agent import DEMO_CASES, evaluate

    clf = MemoClassifier()
    verdicts = []
    for memo, amount_eth, seen in DEMO_CASES:
        d = evaluate(clf, memo, int(amount_eth * ETH), seen)
        verdicts.append(d.verdict)
    assert verdicts == [VERDICT_APPROVE, VERDICT_FREEZE, VERDICT_HUMAN_REVIEW], verdicts


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"PASS {t.__name__}")
        except AssertionError as e:
            failed += 1
            print(f"FAIL {t.__name__}: {e}")
    print(f"{len(tests) - failed}/{len(tests)} passed")
    sys.exit(1 if failed else 0)
