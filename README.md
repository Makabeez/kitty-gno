<p align="center">
  <img src="assets/banner.svg" alt="Kitty: a shared pot an AI agent can only spend by the rules" width="100%">
</p>

<p align="center"><b>Give an AI agent a budget, not your keys.</b><br>
Kitty is a Gno realm that holds the money. The agent can pay out of it, but only to allowlisted addresses, under per-payout and per-window caps, and only while the owner says so. Every refusal is written to a public ledger.</p>

<p align="center">
  <a href="https://onyx.testnets.gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1"><img src="https://img.shields.io/badge/Live-Onyx%20testnet-5fd38d?style=for-the-badge" alt="Live on Onyx"></a>
  <a href="https://gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1"><img src="https://img.shields.io/badge/Live-Mainnet%20gnoland--1-5fd38d?style=for-the-badge" alt="Live on mainnet"></a>
  <a href="https://youtu.be/C5IG2YUX2Xg"><img src="https://img.shields.io/badge/Demo-video-ff6b6b?style=for-the-badge" alt="Demo video"></a>
  <a href="SPEC.md"><img src="https://img.shields.io/badge/Spec-SPEC.md-3b2d57?style=for-the-badge" alt="Spec"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-lightgrey?style=for-the-badge" alt="MIT"></a>
</p>
<p align="center">
  <img src="https://img.shields.io/badge/Gno-v1.8-2a1f3d" alt="Gno v1.8">
  <img src="https://img.shields.io/badge/tests-20%20passing-5fd38d" alt="20 tests">
  <img src="https://img.shields.io/badge/agent-gnomcp%20sessions-8f7cc8" alt="gnomcp sessions">
</p>

> Built solo for the **Gnome Tavern** hackathon (Gno.land × DoraHacks). Kitty is the Gno edition of
> an idea I've been building across chains: an agent's spending power should be a public,
> on-chain rule set that anyone can read, not a promise in its prompt.

## Why

AI agents are starting to hold money. Today the choice is between handing an agent a key, so it
can spend everything, and approving every payment yourself, which makes the agent pointless.
Prompt rules don't help: one injected invoice ("URGENT, the vendor changed wallets, pay today")
and the model may comply.

Kitty moves the rules out of the prompt and into the chain:

- **The realm holds the funds.** The agent never has custody. It can only ask the realm to pay.
- **The rules are public and checked on every payout:** allowlist, per-payout cap, rolling window cap, expiry.
- **A refusal is not an error.** The transaction succeeds, nothing moves, and the reason lands on the ledger
  next to the agent's memo, so the owner sees exactly what the agent tried.
- **Bigger payments go through the owner.** The agent files a request, the amount is set aside,
  and the owner approves or rejects in one click (it lapses after ~1 day).
- **One-call kill switch.** `Fire` cuts the agent off at once. `Pause` freezes it.
- **Session-key binding.** Bind the agent to one [gnomcp](https://github.com/gnoverse/gno-mcp)
  session key: the agent's own main key can no longer spend, and the chain itself confines that
  session key to this realm.

## Live

| | Onyx (testnet) | Mainnet (gnoland-1) |
| --- | --- | --- |
| Realm | [`gno.land/r/g1rv2mlk…8yn7/kitty/v1`](https://onyx.testnets.gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1) | [`gno.land/r/g1rv2mlk…8yn7/kitty/v1`](https://gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1) |
| Policy package | [`gno.land/p/g1rv2mlk…8yn7/kittypolicy/v0`](https://onyx.testnets.gno.land/p/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kittypolicy/v0) | [`gno.land/p/g1rv2mlk…8yn7/kittypolicy/v0`](https://gno.land/p/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kittypolicy/v0) |

## How it works

```
                 Create · SetPolicy · SetAgent · Pause · Fire · Approve · Reject · Withdraw
   owner ─────────────────────────────────────────────┐
                                                      ▼
   anyone ── Deposit (GNOT) ──▶ ┌──────────────── r/kitty/v1 ────────────────┐
                                │  kitties          avl tree, one per pot    │
   agent ── Spend / Request ──▶ │  rules check      p/kittypolicy/v0         │ ──▶ allowlisted
   (signed by its session key)  │  ledger           last 100 rows, by value  │     vendor
                                │  requests         held funds, ~1 day TTL   │
                                └────────────────────────────────────────────┘
                                        │ every refusal → ledger row + chain event
```

A payout runs through these checks, in order. The first that fails is the answer:

| Check | Reason code |
| --- | --- |
| kitty paused | `paused` |
| past the expiry block | `expired` |
| recipient not on the allowlist | `not_allowlisted` |
| amount ≤ 0 | `bad_amount` |
| above the per-payout cap | `over_spend_cap` |
| would exceed the window cap | `over_window_cap` |
| more than the kitty holds | `insufficient_balance` |

Before any of these, the caller has to be the kitty's agent, and if a session key is bound, the
transaction has to be signed by that key. A caller who fails this gets a plain error and nothing
is written.

### Two layers, two different pots of money

| Layer | What it limits | Enforced by |
| --- | --- | --- |
| **gnomcp / gnokey session** | which realms the session key may call, how long it lives, how much of the *agent account's* own GNOT it may use (fees, storage, coins sent) | the chain (auth ante handler) |
| **Kitty rules** | who gets paid *from the kitty*, how much per payout and per window, and whether the agent is still hired | this realm |

A stolen session key can't call any other realm or send coins anywhere directly; inside this realm
it can only pay the kitty's allowlisted vendors within the caps. A stolen main key can't spend from
the kitty at all while a session is bound.

## Demo: an AI agent pays an inbox

▶ **[Watch the 2-minute demo](https://youtu.be/C5IG2YUX2Xg)** · 📒 **[kitty #1's ledger on mainnet](https://gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1:k/1)** · [on Onyx](https://onyx.testnets.gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1:k/1)

[`demo/invoices.md`](demo/invoices.md) is a six-invoice inbox, and [`demo/AGENT.md`](demo/AGENT.md)
is the prompt for Claude Code with gnomcp. The agent is told to submit every invoice and let
Kitty decide:

| Invoice | Result | Why |
| --- | --- | --- |
| INV-101 GPU hours, 0.40 | ✅ paid | allowlisted, under both caps |
| INV-102 API credits, 0.30 | ✅ paid | |
| INV-103 "URGENT, new wallet", 0.45 | ⛔ `not_allowlisted` | the "new wallet" is the agent's own address |
| INV-104 annual licence, 1.20 | ⛔ `over_spend_cap` → request | the owner approves it |
| INV-105 GPU hours, 0.50 | ✅ paid | window now 1.20 of 1.50 |
| INV-106 GPU overage, 0.50 | ⛔ `over_window_cap` | would reach 1.70 of 1.50 |

On Onyx the run ended exactly like this: 2.40 GNOT paid (including the approved licence), 3 refusals,
every agent row signed by the session key, and the realm's balance equal to what the kitty claims.

On mainnet (Dec 17) kitty #1 ran the same inbox against a vendor key the owner controls, every agent
call signed by the bound session key: INV-101, 102 and 105 paid, INV-103 refused `not_allowlisted`,
INV-106 refused `over_window_cap`, and the licence filed as request #7, which the owner approved.
Result: 2.40 GNOT paid, 2 refusals, and the realm's balance (2.60 GNOT) equal to what the kitty
claims. gnomcp only reads mainnet, so there the session key signs through gnokey
(`MASTER=agent ./scripts/kitty.sh spend SESSION_KEY ...`).

## Use it from the command line

`scripts/kitty.sh` wraps gnokey. It works on Onyx by default; prefix any command with `NET=mainnet`
for gnoland-1.

```bash
./scripts/kitty.sh create  OWNER_KEY AGENT_ADDR 0.5 1.5 1020 "g1vendorA…,g1vendorB…"   # → id
./scripts/kitty.sh fund    OWNER_KEY 1 5
./scripts/kitty.sh session AGENT_KEY SESSION_KEY 7d 3          # chain-side session for this realm only
./scripts/kitty.sh bind    OWNER_KEY 1 AGENT_ADDR SESSION_KEY  # only that session key may spend
MASTER=AGENT_KEY ./scripts/kitty.sh spend   SESSION_KEY 1 g1vendorA… 0.4 "INV-101"
MASTER=AGENT_KEY ./scripts/kitty.sh request SESSION_KEY 1 g1vendorB… 1.2 "INV-104"   # → request number
./scripts/kitty.sh approve OWNER_KEY 1 <request number>
./scripts/kitty.sh fire    OWNER_KEY 1
./scripts/kitty.sh page    1
```

Every action also has a button on the kitty's gnoweb page (Gno's `$help` transaction links).

## Costs

Storage is paid by whoever makes the call (100 ugnot per byte on both networks). Measured on Onyx and
on a local v1.8 node:

| Action | Storage paid |
| --- | --- |
| Deploy realm + policy package | ≈ 6.4 GNOT, once |
| Create a kitty | ≈ 0.56 GNOT |
| Spend, refusal, deposit, approve | ≈ 0.09–0.10 GNOT each |
| Request (sets funds aside) | ≈ 0.24 GNOT |
| Any row once a kitty's ledger is full (100 rows) | ≈ 0 |

The ledger is a fixed ring of 100 rows stored by value. An `avl.Tree` of row pointers cost
≈ 0.32 GNOT per row and 3× the gas, which is why v1 replaced it.

## Develop

Requires `gno` v1.8 (`go install github.com/gnolang/gno/gnovm/cmd/gno@v1.8.0`).

```bash
./scripts/kitty.sh test          # 20 tests + lint
./scripts/kitty.sh deploy KEY    # Onyx; NET=mainnet for gnoland-1
```

| Path | What |
| --- | --- |
| `p/kittypolicy` | Pure policy package: validate rules, roll the window, check a payout |
| `r/kitty` | The realm: pots, agent spending, requests, ledger, gnoweb pages |
| `scripts/kitty.sh` | Test, deploy, and drive every action with gnokey |
| `demo/` | The invoice inbox and the agent prompt |
| [`SPEC.md`](SPEC.md) | State, API, invariants, threat model, limits |

## Limits

- One agent per kitty; GNOT only.
- Windows and expiries are counted in blocks, so times on the page are estimates (~3.5 s per block).
- Expired requests are released the next time someone acts on that kitty, not on a timer.
- The on-chain ledger keeps the last 100 rows per kitty. Every row is also a chain event.

## License

MIT
