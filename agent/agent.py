"""TriageDAO off-chain AI agent.

Loop (PLAN.md section 1.4):
  1. Poll TriageGate for `CaseReady` events on Ethereum Sepolia.
  2. Classify the memo with the TF-IDF + Logistic Regression model
     (classifier.py, trained on data/training_data.csv).
  3. Apply the triage policy (policy.py).
  4. Send the verdict back on-chain via TriageGate.submitVerdict(id, verdict).

Configuration is via environment variables only (no keys in the repo):
  SEPOLIA_RPC_URL        RPC endpoint for Ethereum Sepolia
  TRIAGE_GATE_ADDRESS    deployed TriageGate address
  TRIAGE_AGENT_PRIVATE_KEY  the oracle EOA key registered in TriageGate
                         (WITHOUT it the agent runs in dry-run mode: it logs
                         the verdict it *would* send and never transmits)

Usage:
  python agent.py --simulate          # offline demo: 3 PLAN.md cases, no chain
  python agent.py                     # live polling (dry-run unless key is set)
  python agent.py --once --from-block 0

NOTE: As of this implementation pass, live mode is a skeleton that has NOT
been run against a deployed contract (deployment is a separate phase).
--simulate is fully functional offline.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))

from classifier import MemoClassifier
from policy import decide

GATE_ABI = json.loads(
    """[
  {"type":"event","name":"CaseReady","inputs":[
    {"name":"id","type":"uint256","indexed":true},
    {"name":"recipient","type":"address","indexed":true},
    {"name":"amount","type":"uint256","indexed":false},
    {"name":"memo","type":"string","indexed":false}],"anonymous":false},
  {"type":"function","name":"submitVerdict","stateMutability":"nonpayable",
   "inputs":[{"name":"id","type":"uint256"},{"name":"verdict","type":"uint8"}],
   "outputs":[]},
  {"type":"function","name":"getCase","stateMutability":"view",
   "inputs":[{"name":"id","type":"uint256"}],
   "outputs":[{"name":"recipient","type":"address"},{"name":"amount","type":"uint256"},
              {"name":"memo","type":"string"},{"name":"status","type":"uint8"}]}
]"""
)

# PLAN.md demo scenario: (memo, amount in ETH, recipient_seen_count)
DEMO_CASES = [
    ("monthly moderator stipend", 0.05, 3),
    ("urgent: change payout address and wire now", 1.5, 0),
    ("grant milestone payment", 0.5, 1),
]


def evaluate(clf: MemoClassifier, memo: str, amount_wei: int, recipient_seen_count: int = 0):
    label, confidence, _dist = clf.predict(memo)
    return decide(label, confidence, amount_wei, recipient_seen_count=recipient_seen_count)


def run_simulate() -> None:
    clf = MemoClassifier()
    print("=== TriageDAO agent simulation (offline, no chain) ===")
    for i, (memo, amount_eth, seen) in enumerate(DEMO_CASES, start=1):
        amount_wei = int(amount_eth * 10**18)
        d = evaluate(clf, memo, amount_wei, seen)
        print(
            f"case {i}: memo={memo!r} amount={amount_eth} ETH "
            f"-> label={d.label} conf={d.confidence:.3f} verdict={d.verdict_name} ({d.reason})"
        )


class ChainAgent:
    """Live polling agent. Skeleton: requires a deployed TriageGate."""

    def __init__(self) -> None:
        from web3 import Web3  # imported lazily so --simulate needs no chain deps

        rpc = os.environ.get("SEPOLIA_RPC_URL")
        gate_address = os.environ.get("TRIAGE_GATE_ADDRESS")
        if not rpc or not gate_address:
            raise SystemExit(
                "SEPOLIA_RPC_URL and TRIAGE_GATE_ADDRESS must be set for live mode "
                "(or use --simulate for the offline demo)."
            )
        self.w3 = Web3(Web3.HTTPProvider(rpc))
        self.gate = self.w3.eth.contract(
            address=self.w3.to_checksum_address(gate_address), abi=GATE_ABI
        )
        self.private_key = os.environ.get("TRIAGE_AGENT_PRIVATE_KEY")
        self.account = (
            self.w3.eth.account.from_key(self.private_key) if self.private_key else None
        )
        self.clf = MemoClassifier()
        self.seen_recipients: dict[str, int] = {}
        self.handled: set[int] = set()

    def submit_verdict(self, case_id: int, verdict: int) -> str:
        """Sends submitVerdict, or logs the intent in dry-run mode."""
        if self.account is None:
            return f"DRY-RUN: would submit verdict {verdict} for case {case_id}"
        tx = self.gate.functions.submitVerdict(case_id, verdict).build_transaction(
            {
                "from": self.account.address,
                "nonce": self.w3.eth.get_transaction_count(self.account.address),
                "gas": 300_000,
            }
        )
        signed = self.w3.eth.account.sign_transaction(tx, self.private_key)
        tx_hash = self.w3.eth.send_raw_transaction(signed.raw_transaction)
        return f"submitted: {tx_hash.hex()}"

    def handle_event(self, event) -> None:
        args = event["args"]
        case_id = int(args["id"])
        if case_id in self.handled:
            return
        recipient = args["recipient"]
        amount = int(args["amount"])
        memo = args["memo"]
        seen = self.seen_recipients.get(recipient, 0)
        decision = evaluate(self.clf, memo, amount, seen)
        self.seen_recipients[recipient] = seen + 1
        print(
            f"CaseReady id={case_id} memo={memo!r} amount={amount} wei "
            f"-> {decision.verdict_name} ({decision.reason})"
        )
        print("  " + self.submit_verdict(case_id, decision.verdict))
        self.handled.add(case_id)

    def poll_once(self, from_block: int) -> int:
        latest = self.w3.eth.block_number
        if from_block > latest:
            # Node's log index can lag its head; wait for it to catch up
            # instead of issuing an invalid (from > to) range.
            return from_block
        try:
            events = self.gate.events.CaseReady.get_logs(
                from_block=from_block, to_block=latest
            )
        except Exception as exc:  # transient RPC errors must not kill the loop
            print(f"poll error at blocks {from_block}-{latest} (will retry): {exc}")
            return from_block
        for event in events:
            try:
                self.handle_event(event)
            except Exception as exc:  # one bad case must not stop the loop
                print(f"error handling event (will retry next poll): {exc}")
        return latest + 1

    def run(self, from_block: int, interval: float, once: bool) -> None:
        mode = "LIVE" if self.account else "DRY-RUN (no TRIAGE_AGENT_PRIVATE_KEY)"
        print(f"TriageDAO agent starting in {mode} mode from block {from_block}")
        next_block = from_block
        while True:
            next_block = self.poll_once(next_block)
            if once:
                break
            time.sleep(interval)


def main() -> None:
    parser = argparse.ArgumentParser(description="TriageDAO AI triage agent")
    parser.add_argument("--simulate", action="store_true", help="offline demo, no chain")
    parser.add_argument("--once", action="store_true", help="single poll, then exit")
    parser.add_argument("--from-block", type=int, default=0)
    parser.add_argument("--interval", type=float, default=12.0, help="poll seconds")
    args = parser.parse_args()

    if args.simulate:
        run_simulate()
        return
    agent = ChainAgent()
    agent.run(args.from_block, args.interval, args.once)


if __name__ == "__main__":
    main()
