# Kitty spec (v1)

This document describes what the code in `p/kittypolicy` (v0) and `r/kitty` (v1) does. If the two
ever disagree, the code wins; open an issue.

## Packages

| Path | Kind | Role |
| --- | --- | --- |
| `gno.land/p/<deployer>/kittypolicy/v0` | pure package | rule validation and payout checks, no state |
| `gno.land/r/<deployer>/kitty/v1` | realm | holds funds, kitties, ledgers, requests; renders gnoweb pages |

`<deployer>` is `g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7` on Onyx and on mainnet.

## Rules (`kittypolicy.Policy`)

| Field | Meaning | Validation |
| --- | --- | --- |
| `PerSpendCap` | max ugnot per payout | > 0 and ≤ `WindowCap` |
| `WindowCap` | max ugnot per window | > 0 |
| `WindowBlocks` | window length in blocks | 1 … 734 400 (~30 days at ~3.5 s) |
| `ExpiryHeight` | block after which the agent can't spend | 0 = never, else in the future |
| `Allowlist` | recipients | 1 … 32 valid, distinct addresses |

The window is a fixed window, not a sliding one: it starts at the agent's first spend attempt
(paid or refused) and restarts at the next attempt once `WindowBlocks` have passed (`Roll`). Two full windows can be spent back to back across a boundary;
this is tested and documented, not a bug.

## State (realm)

```go
type Kitty struct {
	ID           string
	Owner        address
	Agent        address // empty when fired
	AgentSession address // optional: only this session key may spend
	Policy       kittypolicy.Policy
	Window       kittypolicy.Window
	Balance      int64 // ugnot available
	Held         int64 // ugnot set aside for open requests
	Status       string // active | paused | fired
	Created      int64
	PaidOut      int64
	Denials      int64
	Seq          int64   // last ledger row number
	Ledger       []Entry // ring of the last 100 rows, by value
	Head         int
	Pending      []*Pending // ≤ 10 open requests
}
```

Kitties live in an `avl.Tree` keyed by zero-padded id. Running totals (`totalBalance`,
`totalHeld`, `totalPaid`, `totalDenials`) are updated by the same helpers that change a kitty,
so pages never iterate every kitty.

## API

| Function | Caller | Effect |
| --- | --- | --- |
| `Create(agent, perSpend, windowCap, windowBlocks, expiry, allowlist) string` | anyone (becomes owner) | new kitty, returns its id |
| `Deposit(id)` + `-send` ugnot | any direct user call | credits the kitty |
| `Spend(id, to, amount, memo) string` | the agent | pays, or returns a reason code and records the refusal |
| `Request(id, to, amount, memo) (int64, string)` | the agent | sets the amount aside for the owner; returns the request number |
| `Approve(id, seq)` / `Reject(id, seq)` | owner | pays / releases an open request |
| `SetPolicy(id, …)` | owner | replaces the rules; the current window's spending carries over |
| `SetAgent(id, agent, session)` | owner | hires (or re-hires) an agent, optionally bound to a session key |
| `Pause(id, bool)` | owner | refuses (and records) every payout while paused |
| `Fire(id)` | owner | removes the agent and its session binding at once |
| `Withdraw(id, amount)` | owner | returns available (not held) funds to the owner |
| `Remaining(id)`, `Available(id)`, `Totals()` | read-only | for `qeval` and other realms |
| `Render(path)` | gnoweb | `""`, `k/<id>`, `k/<id>/ledger` |

### Caller checks

- Every crossing function rejects a spoofed realm (`cur.IsCurrent()`).
- The **agent** is `cur.Previous().Address()`. When a session key is bound, the transaction must also be
  signed by that key: `runtime.GetSessionInfo()` must report `isSession` with
  `pubKeyAddr == AgentSession`. With gnokey this means
  `gnokey maketx call -master <agent> … <session key>`; with gnomcp, `identity="session"`.
- **Deposit** requires `runtime.AssertOriginCall()` and a direct user call, so the coins credited are
  exactly `OriginSend` and no realm in between can claim them.

### Payout checks (in order)

`paused` → `expired` → `not_allowlisted` → `bad_amount` → `over_spend_cap` → `over_window_cap` →
`insufficient_balance`. On a refusal nothing moves, the transaction succeeds, a `denied` ledger row
stores the reason and the agent's memo, and a `KittyDenied` event is emitted.

`Request` applies `paused`, `expired`, `not_allowlisted`, `bad_amount`, then `too_many_pending`
and `insufficient_balance`. It skips the caps on purpose: going over them is what requests are for.
`Approve` re-checks the allowlist (the owner may have changed it) but not the caps.

## Invariants (tested)

1. **Solvency.** For every test with money: coins the realm gained = `Balance + Held` of the kitty.
2. **Totals.** The running totals equal the sum over every kitty.
3. **Refusals move nothing.** A refused payout changes no balance.
4. **Ledger.** At most 100 rows per kitty, returned newest first, numbers contiguous.
5. **Rendering.** Agent text is one line, ≤ 80 characters, with markdown control characters escaped,
   so a memo can't inject links or buttons into the page.

## Threat model

| Threat | What stops it |
| --- | --- |
| Prompt-injected or confused agent | allowlist, caps, window, expiry, all on-chain; refusals are visible |
| Agent tries to pay itself | it isn't on the allowlist unless the owner put it there |
| Stolen agent main key, session bound | can't spend: the session key's signature is required |
| Stolen session key | the chain confines it to calls into this realm, within its expiry and spend limit (fees, storage and coins sent from the agent account); Kitty confines payouts to the rules |
| Agent locks funds with requests | ≤ 10 open requests, ~1 day expiry, owner can reject any |
| Malicious realm in the call chain | deposits must be direct user calls; crossing calls check `IsCurrent` |
| Ledger spam | only the agent can write agent rows; the ring caps storage |

Out of scope: a compromised owner key (the owner can withdraw everything by design), and
off-chain judgement about whether an allowlisted vendor's invoice is genuine.

## Limits

- One agent per kitty; GNOT only.
- Time is counted in blocks; pages show estimates using 3 531 ms per block (measured on Onyx).
- Request expiry is applied lazily, the next time any action touches that kitty.
- `kitty/v0` on Onyx is the first version (avl-tree ledger, `Request` returning only a reason).
  v1 replaces it; v0 stays deployed because packages can't be removed.
