"""Triage policy for TriageDAO (PLAN.md section 1.4).

Maps a classification result + payment features to an on-chain verdict:
  APPROVE      (0) -> TriageGate.submitVerdict(id, 0), vault executes payment
  FREEZE       (1) -> TriageGate.submitVerdict(id, 1), funds stay frozen
  HUMAN_REVIEW (2) -> TriageGate.submitVerdict(id, 2), admin decides manually

Rules:
  - suspicious classification (confidence >= SUSPICIOUS_CONFIDENCE) -> FREEZE
  - routine AND confidence >= ROUTINE_CONFIDENCE AND amount <= AUTO_APPROVE_CAP_WEI
    -> APPROVE
  - everything else -> HUMAN_REVIEW
"""
from __future__ import annotations

from dataclasses import dataclass

VERDICT_APPROVE = 0
VERDICT_FREEZE = 1
VERDICT_HUMAN_REVIEW = 2

VERDICT_NAMES = {
    VERDICT_APPROVE: "APPROVE",
    VERDICT_FREEZE: "FREEZE",
    VERDICT_HUMAN_REVIEW: "HUMAN_REVIEW",
}

# Policy thresholds (configurable via agent CLI / env).
ROUTINE_CONFIDENCE = 0.80
SUSPICIOUS_CONFIDENCE = 0.50
AUTO_APPROVE_CAP_WEI = 100_000_000_000_000_000  # 0.1 ETH


@dataclass
class Decision:
    verdict: int
    label: str
    confidence: float
    reason: str

    @property
    def verdict_name(self) -> str:
        return VERDICT_NAMES[self.verdict]


def decide(
    label: str,
    confidence: float,
    amount_wei: int,
    *,
    routine_confidence: float = ROUTINE_CONFIDENCE,
    suspicious_confidence: float = SUSPICIOUS_CONFIDENCE,
    auto_approve_cap_wei: int = AUTO_APPROVE_CAP_WEI,
    recipient_seen_count: int = 0,
) -> Decision:
    """Pure policy function (no I/O), unit-tested in test_agent.py.

    Implements exactly the PLAN.md policy. recipient_seen_count is accepted
    as an additional recorded feature for future policy revisions; it does not
    change the verdict in this version.
    """
    if label == "suspicious" and confidence >= suspicious_confidence:
        return Decision(
            VERDICT_FREEZE,
            label,
            confidence,
            f"suspicious memo (confidence {confidence:.2f} >= {suspicious_confidence})",
        )
    if (
        label == "routine"
        and confidence >= routine_confidence
        and amount_wei <= auto_approve_cap_wei
    ):
        return Decision(
            VERDICT_APPROVE,
            label,
            confidence,
            f"routine memo (confidence {confidence:.2f} >= {routine_confidence}), amount within cap",
        )
    reasons = []
    if label != "routine":
        reasons.append(f"label={label}")
    if confidence < routine_confidence:
        reasons.append(f"confidence {confidence:.2f} < {routine_confidence}")
    if amount_wei > auto_approve_cap_wei:
        reasons.append("amount above auto-approve cap")
    return Decision(
        VERDICT_HUMAN_REVIEW,
        label,
        confidence,
        "needs human review: " + "; ".join(reasons),
    )
