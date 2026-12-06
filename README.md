# TriageDAO

DAO treasury payment proposals, triaged by Reactive Network event delivery and
an off-chain AI classifier: routine payments execute automatically, suspicious
ones are frozen, and everything else goes to a human reviewer.

Built for the **Reactive Omni Buildathon** (DoraHacks), track
*Reactive Meets AI*. All contracts are deployed and the full loop has been run
live on testnet (see "Live deployment" below).

## The problem

DAO and community treasuries process a steady stream of small payment
proposals (moderator stipends, bounties, operating costs). Every proposal
waiting on manual review stalls for days, while a missed fraudulent request —
a swapped payout address, a duplicate claim, a rushed "urgent" wire — can drain
funds. The practical answer is triage: let small, routine payments through
automatically, stop suspicious ones immediately, and route only the ambiguous
cases to a human. Until now that triage usually meant a centralized off-chain
bot watching the chain — a single point of failure. TriageDAO splits the job:
Reactive Network provides trustless event delivery and the execution trigger,
and an AI classifier interprets the unstructured part (the payment memo) that
on-chain code cannot judge.

## How it works

```
 Ethereum Sepolia                                   Lasna Testnet (Reactive)
┌────────────────────┐   PaymentRequested         ┌──────────────────────┐
│   TreasuryVault    │ ─────────────────────────▶ │   TriageReactive     │
│  holds funds,      │      (origin event)        │  subscribes to the   │
│  emits the event   │                            │  event; react() asks │
└────────────────────┘                            │  the system contract │
          ▲                                       │  for a callback      │
          │ executePayment                        └──────────┬───────────┘
          │                                                  │ requestCallbackV_1_0
          │                                                  ▼
┌────────────────────┐   submitVerdict (tx)       ┌──────────────────────┐
│     AI agent       │ ─────────────────────────▶ │     TriageGate       │
│  (off-chain,       │                            │  callback lands here │
│   Python)          │ ◀───────────────────────── │  (proxy + sender     │
└────────────────────┘        CaseReady           │   authenticated),    │
                                                  │  case = AWAITING_AI  │
                                                  └──────────────────────┘
```

1. **Origin — Ethereum Sepolia.** `TreasuryVault` holds testnet ETH and emits
   `PaymentRequested(id, recipient, amount, memo)` for each proposal.
2. **Reactive — Lasna Testnet.** `TriageReactive` (extends `AbstractReactive`
   from reactive-lib-omni) subscribes to that event in its constructor via the
   Omni system contract. When the event fires, `react()` requests a callback
   to Sepolia with `requestCallbackV_1_0` (gas limit 1,000,000, above the
   100,000 network minimum).
3. **Destination — Ethereum Sepolia.** `TriageGate` (extends
   `AbstractCallback`) accepts the callback only from the Sepolia callback
   proxy with the Reactive contract as sender, registers the case as
   `AWAITING_AI`, and emits `CaseReady`.
4. **AI verdict — off-chain.** A Python agent polls `CaseReady`, classifies the
   memo with TF-IDF + Logistic Regression (trained on data shipped in this
   repo — no external APIs, no paid services), applies the triage policy, and
   sends the verdict on-chain via `submitVerdict`:
   - routine + confidence ≥ 0.8 + amount ≤ 0.1 ETH → **APPROVE**: the vault
     executes the payment in the same transaction.
   - suspicious → **FREEZE**: funds do not move; an alert event is emitted and
     even the admin cannot execute the payment afterwards.
   - anything else → **HUMAN_REVIEW**: an admin approves or freezes manually.

The AI sits between the callback and the execution on purpose: an ML model
cannot run inside `react()`, so the classifier acts as a verdict oracle over
cases that Reactive delivered trustlessly.

## Live deployment (testnet)

| Contract | Chain | Address |
|---|---|---|
| TreasuryVault | Ethereum Sepolia | `0x167244939FC4871aa30c39b1441e75993E85864C` |
| TriageGate | Ethereum Sepolia | `0x209A8A34292f7719BeadAb336e608a84c0C96187` |
| TriageReactive | Lasna Testnet | `0x16705065F8aB90605f97978d45Ad3fAa9875aDed` |

### Live run — Case 1: auto-approve (full loop)

Memo: "monthly moderator stipend", 0.005 ETH. The AI classified it routine
(confidence 0.89) and the payment executed in the verdict transaction.
Callback arrived ~40 seconds after the origin transaction.

| Step | Chain | Transaction |
|---|---|---|
| Origin `requestPayment` (id=1) | Sepolia | [0x983306fb…](https://sepolia.etherscan.io/tx/0x983306fb811e6dcc2e3008fdd93ee35eebc72e26cbf328786da36abdc41afc83) |
| Reaction `react` (CaseForwarded) | Lasna | [0x08814b41…](https://lasna.reactscan.net/tx/0x08814b4169f4a64a5861e847f7f5de191132620f002698614916d198248001fd) |
| Callback `registerCase` (CaseReady) | Sepolia | [0x71c86f63…](https://sepolia.etherscan.io/tx/0x71c86f632e1668b543b9950a6bef237b8ec422663c28e14826ce77727887f5ec) |
| AI verdict `submitVerdict` (APPROVE) + execution | Sepolia | [0x43358c9e…](https://sepolia.etherscan.io/tx/0x43358c9e248cf421c60ea57f9378e9f42751f72231c811add908c0e3057020ad) |

### Live run — Case 3: human review → admin approval → execution

Memo: "grant milestone payment", 0.005 ETH. The AI routed it to human review;
an admin approval then executed the payment.

| Step | Chain | Transaction |
|---|---|---|
| Origin `requestPayment` (id=3) | Sepolia | [0xb97692b9…](https://sepolia.etherscan.io/tx/0xb97692b916123530ba5c99833c141946c3a548331c1f13e39a868c4cbb19cc23) |
| Reaction `react` (CaseForwarded) | Lasna | [0xff94b85c…](https://lasna.reactscan.net/tx/0xff94b85cc58e787de5a8957435a7637d236710435a5131120028bc7e368b0dac) |
| Callback `registerCase` (CaseReady) | Sepolia | [0x764fdda2…](https://sepolia.etherscan.io/tx/0x764fdda2d6c9bff2bf64f1c6187f5643015b14bbcd5b526f27ec7b5b888091a5) |
| AI verdict `submitVerdict` (HUMAN_REVIEW) | Sepolia | [0xbac07ef5…](https://sepolia.etherscan.io/tx/0xbac07ef587b00839c03c75645ed7f6e76fbcedec6d5d94ce4d76e57710e8eedd) |
| Admin approval + execution | Sepolia | [0x27c3b144…](https://sepolia.etherscan.io/tx/0x27c3b144d6233a02b26c58478a959a9b2cb53e9d48401ae9c4bb47f868e5662a) |

### Freeze branch — honest status

The freeze branch is fully verified in the local test suite (see below) and
the classifier labels the live freeze memos as suspicious → FREEZE. Three
freeze-scenario payments (ids 2, 4, 5) were submitted live; the Reactive
contract reacted on Lasna for all three, but as of 2026-12-01 the callbacks
have not been delivered to Sepolia — delivery is held on the host network's
relayer side. We verified our side is not the cause (no delivery transaction
exists on Sepolia, the callback handler succeeds in simulation, reserves and
debt are all sufficient/zero, and the reaction transactions are structurally
identical to the delivered cases). The AI agent is still running and will
submit the FREEZE verdicts automatically if the callbacks arrive. Details and
transaction hashes are in `TX_LOG.md`.

## Repository layout

- `src/TreasuryVault.sol` — origin vault (Sepolia)
- `src/TriageReactive.sol` — Reactive contract (Lasna, reactive-lib-omni)
- `src/TriageGate.sol` — callback destination + verdict entry point (Sepolia)
- `test/` — Foundry tests simulating the full origin → reaction → callback →
  verdict cycle locally, including all three triage branches
- `agent/` — Python AI agent (`agent.py`), classifier (`classifier.py`),
  policy (`policy.py`), training data (`data/training_data.csv`, 90 memos)
- `TX_LOG.md` — deployment record: addresses, reserves, every live
  transaction hash, and the freeze-callback investigation
- `IMPLEMENTATION_NOTES.md` — implementation notes and design decisions

## Build & test

```shell
forge build
forge test            # 13 tests: full-cycle simulation of all 3 branches,
                      # subscription, and authentication rejection cases
cd agent
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
.venv/bin/python agent.py --simulate   # offline demo of the 3 triage branches
.venv/bin/python test_agent.py         # classifier + policy tests (5 tests)
```

Test results: `forge test` 13/13 passing; agent tests 5/5 passing; the
classifier reaches ≥ 0.85 accuracy on a held-out split of the in-repo data.

## Running the agent live

The agent polls the deployed `TriageGate` for `CaseReady` events and submits
verdicts from its oracle account. It reads its key only from the
`TRIAGE_AGENT_PRIVATE_KEY` environment variable; without a key it runs in
dry-run mode and only logs verdicts.

```shell
cd agent
TRIAGE_AGENT_PRIVATE_KEY=<oracle key> .venv/bin/python agent.py
```
