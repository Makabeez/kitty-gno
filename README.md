# 🐱 Kitty

A shared pot on Gno.land that an AI agent can spend **only by the rules**.

The owner sets public, on-chain rules: a per-payout cap, a rolling window cap,
a recipient allowlist, an expiry, and optionally a single session key the agent
must sign with. The agent pays out of the pot itself. A payout that breaks a rule
moves nothing and is **written to the ledger** with its reason. The owner can
approve over-cap requests, pause, or fire the agent in one call.

> Work in progress for the Gnome Tavern hackathon (onyx-1). Full README, live
> link and demo video land before Dec 17.

## Layout

| Path | What |
| --- | --- |
| `p/kittypolicy` | Pure policy package: validate rules, roll windows, check a payout |
| `r/kitty` | The realm: pots, agent spending, requests, ledger, gnoweb pages |
| `scripts/kitty.sh` | Test, deploy to Onyx, and drive the demo with `gnokey` |

## Run the tests

```bash
./scripts/kitty.sh test
```

Requires `gno` v1.8.0 (the version Onyx runs).
