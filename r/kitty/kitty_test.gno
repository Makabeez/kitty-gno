package kitty

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// NOTE: testing.SetRealm applies to the frame that calls it, so every test
// sets the caller directly in its own body, never in a helper.

var (
	owner     = address("g1w3jhxap3ta047h6lta047h6lta047h6l4mfnm7") // test1
	agent     = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj") // test2
	vendorA   = address("g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7")
	vendorB   = address("g1gsta8r60wk8czq99dttykfcl9pencqywe8ckfa")
	stranger  = testutils.TestAddress("stranger")
	sessKey   = testutils.TestAddress("sessionkey")
	realmAddr = chain.PackageAddress("gno.land/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1")
	allow     = vendorA.String() + "," + vendorB.String()
)

const (
	perSpend  = int64(2_000_000) // 2 GNOT
	windowCap = int64(6_000_000) // 6 GNOT
	window    = int64(1020)      // ~1 hour
)

func coins(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

// assertSolvent checks the books for one test: the coins that entered the realm
// during the test equal what the kitty still claims (available + held).
func assertSolvent(t *testing.T, k *Kitty, realmAtStart int64) {
	got := bal(realmAddr) - realmAtStart
	uassert.Equal(t, k.Balance+k.Held, got, "kitty claims "+itoa(k.Balance+k.Held)+", realm gained "+itoa(got))
	uassert.True(t, k.Balance >= 0 && k.Held >= 0, "negative balance")
}

func last(k *Kitty) Entry {
	var out Entry
	eachEntry(k, func(e Entry) bool { out = e; return true })
	return out
}

func lastKind(k *Kitty) string { return last(k).Kind }

func lastNote(k *Kitty) string { return last(k).Note }

func TestCreate_ValidatesPolicy(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	uassert.AbortsWithMessage(t, cur, "kittypolicy: caps must be positive and per-spend cap <= window cap", func() {
		Create(cross(cur), agent, 7_000_000, windowCap, window, 0, allow)
	})
	uassert.AbortsWithMessage(t, cur, "kittypolicy: allowlist needs 1 to 32 valid, distinct addresses", func() {
		Create(cross(cur), agent, perSpend, windowCap, window, 0, "g1nope")
	})
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	k := mustGet(id)
	uassert.Equal(t, owner, k.Owner)
	uassert.Equal(t, agent, k.Agent)
	uassert.Equal(t, statusActive, k.Status)
	uassert.Equal(t, "create", lastKind(k))
}

func TestSpendFlow_AllowDenyAndLedger(cur realm, t *testing.T) {
	// Owner creates and funds with 10 GNOT.
	start := bal(realmAddr)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetOriginSend(coins(10_000_000))
	testing.IssueCoins(realmAddr, coins(10_000_000))
	Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	k := mustGet(id)
	uassert.Equal(t, int64(10_000_000), k.Balance)

	// Agent pays three invoices: allowed, coins move.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	before := bal(vendorA)
	for i := 0; i < 3; i++ {
		uassert.Equal(t, "", Spend(cross(cur), id, vendorA, perSpend, "invoice"))
	}
	uassert.Equal(t, before+3*perSpend, bal(vendorA))
	uassert.Equal(t, int64(4_000_000), k.Balance)
	uassert.Equal(t, windowCap, k.Window.Spent)

	// 4th payment: window is full. Refused, recorded, nothing moves.
	uassert.Equal(t, "over_window_cap", Spend(cross(cur), id, vendorA, 1_000_000, "one more"))
	uassert.Equal(t, "denied", lastKind(k))
	uassert.Equal(t, before+3*perSpend, bal(vendorA))
	uassert.Equal(t, int64(4_000_000), k.Balance)

	// Not on the allowlist: refused even with room in a fresh window.
	testing.SkipHeights(window)
	uassert.Equal(t, "not_allowlisted", Spend(cross(cur), id, stranger, 1, ""))
	// Over the per-payout cap.
	uassert.Equal(t, "over_spend_cap", Spend(cross(cur), id, vendorB, perSpend+1, ""))
	uassert.Equal(t, int64(3), k.Denials)

	// New window: spending works again.
	uassert.Equal(t, "", Spend(cross(cur), id, vendorB, perSpend, ""))
	uassert.Equal(t, int64(2_000_000), k.Balance)

	// Exactly the remaining balance is fine; one more ugnot is not.
	uassert.Equal(t, "", Spend(cross(cur), id, vendorB, perSpend, ""))
	uassert.Equal(t, int64(0), k.Balance)
	uassert.Equal(t, "insufficient_balance", Spend(cross(cur), id, vendorB, 1, ""))
	uassert.Equal(t, int64(4), k.Denials)
	assertSolvent(t, mustGet(id), start)
}

func TestSpend_StrangerAndOwnerCannotSpend(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	uassert.AbortsWithMessage(t, cur, "not this kitty's agent", func() {
		Spend(cross(cur), id, vendorA, 1, "")
	})
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginCaller(stranger)
	uassert.AbortsWithMessage(t, cur, "not this kitty's agent", func() {
		Spend(cross(cur), id, vendorA, 1, "")
	})
	uassert.AbortsWithMessage(t, cur, "owner only", func() {
		Fire(cross(cur), id)
	})
}

func TestFire_StopsAgentAtOnce_SetAgentRehires(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	Fire(cross(cur), id)
	k := mustGet(id)
	uassert.Equal(t, statusFired, k.Status)
	uassert.Equal(t, "fire", lastKind(k))

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	uassert.AbortsWithMessage(t, cur, "not this kitty's agent", func() {
		Spend(cross(cur), id, vendorA, 1, "")
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	SetAgent(cross(cur), id, agent, "")
	uassert.Equal(t, statusActive, k.Status)
	uassert.Equal(t, agent, k.Agent)
}

func TestPause_RefusesAndRecords(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	Pause(cross(cur), id, true)

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	uassert.Equal(t, "paused", Spend(cross(cur), id, vendorA, 1, ""))
	uassert.Equal(t, "denied", lastKind(mustGet(id)))
}

// With a session key bound, the agent's master key alone can no longer spend.
func TestSessionBinding_RequiresSessionKey(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	SetAgent(cross(cur), id, agent, sessKey)
	uassert.True(t, strings.Contains(lastNote(mustGet(id)), "session key"))

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	uassert.AbortsWithMessage(t, cur, "must be signed by the bound session key", func() {
		Spend(cross(cur), id, vendorA, 1, "")
	})
}

func TestRequest_ApproveRejectExpire(cur realm, t *testing.T) {
	start := bal(realmAddr)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetOriginSend(coins(20_000_000))
	testing.IssueCoins(realmAddr, coins(20_000_000))
	Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	k := mustGet(id)

	// Agent asks for 5 GNOT (over the 2 GNOT cap) three times.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	seqApprove, reason := Request(cross(cur), id, vendorA, 5_000_000, "big invoice")
	uassert.Equal(t, "", reason)
	uassert.Equal(t, k.Seq, seqApprove)
	seqReject, reason := Request(cross(cur), id, vendorB, 5_000_000, "second")
	uassert.Equal(t, "", reason)
	_, reason = Request(cross(cur), id, vendorA, 5_000_000, "third")
	uassert.Equal(t, "", reason)
	uassert.Equal(t, int64(15_000_000), k.Held)
	uassert.Equal(t, int64(5_000_000), k.Balance)
	seq, reason := Request(cross(cur), id, stranger, 1, "")
	uassert.Equal(t, int64(0), seq)
	uassert.Equal(t, "not_allowlisted", reason)

	// Owner approves one, rejects one.
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	before := bal(vendorA)
	Approve(cross(cur), id, seqApprove)
	uassert.Equal(t, before+5_000_000, bal(vendorA))
	Reject(cross(cur), id, seqReject)
	uassert.Equal(t, int64(5_000_000), k.Held)
	uassert.Equal(t, int64(10_000_000), k.Balance)
	uassert.AbortsWithMessage(t, cur, "no open request with that number", func() {
		Approve(cross(cur), id, seqReject)
	})

	// The third one times out and its amount returns to the pot.
	testing.SkipHeights(pendingBlocks + 1)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	Spend(cross(cur), id, vendorB, 1_000_000, "")
	uassert.Equal(t, int64(0), k.Held)
	uassert.Equal(t, 0, len(k.Pending))
	uassert.Equal(t, int64(14_000_000), k.Balance)
	assertSolvent(t, mustGet(id), start)
}

func TestWithdraw_OwnerOnlyAndBounded(cur realm, t *testing.T) {
	start := bal(realmAddr)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetOriginSend(coins(3_000_000))
	testing.IssueCoins(realmAddr, coins(3_000_000))
	Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "amount must be between 1 and the available balance", func() {
		Withdraw(cross(cur), id, 3_000_001)
	})
	before := bal(owner)
	Withdraw(cross(cur), id, 3_000_000)
	uassert.Equal(t, before+3_000_000, bal(owner))
	assertSolvent(t, mustGet(id), start)

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	uassert.AbortsWithMessage(t, cur, "owner only", func() {
		Withdraw(cross(cur), id, 1)
	})
}

// A deposit that does not come straight from a user's MsgCall is refused.
func TestDeposit_ThroughIntermediaryAborts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	testing.SetOriginSend(coins(1_000_000))
	uassert.AbortsContains(t, cur, "", func() {
		Deposit(cross(cur), id)
	})
	testing.SetOriginSend(nil)
}

func TestLedger_CappedAt100Rows(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	for i := 0; i < 120; i++ {
		Spend(cross(cur), id, stranger, 1, "spam")
	}
	k := mustGet(id)
	uassert.Equal(t, int64(121), k.Seq)
	uassert.Equal(t, maxLedger, len(k.Ledger))
	// Newest first: row 121 on top, row 22 the oldest kept.
	var seqs []int64
	eachEntry(k, func(e Entry) bool { seqs = append(seqs, e.Seq); return false })
	uassert.Equal(t, maxLedger, len(seqs))
	uassert.Equal(t, int64(121), seqs[0])
	uassert.Equal(t, int64(22), seqs[maxLedger-1])
	for i := 1; i < len(seqs); i++ {
		uassert.Equal(t, seqs[i-1]-1, seqs[i])
	}
	// Master-key actions carry no session marker.
	uassert.Equal(t, address(""), last(k).Session)
	uassert.False(t, strings.Contains(Render("k/"+id), "🔑"), "no session marker expected")
	uassert.Equal(t, int64(120), k.Denials)
}

func TestRender_PagesAndEscaping(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	id := Create(cross(cur), agent, perSpend, windowCap, window, 0, allow)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	Spend(cross(cur), id, stranger, 1, "[click me](https://evil.example)")

	page := Render("k/" + id)
	uassert.True(t, strings.Contains(page, "🐱 Kitty #"+id), page)
	uassert.True(t, strings.Contains(page, "⛔ denied"), page)
	uassert.True(t, strings.Contains(page, `\[click me\]\(https://evil.example\)`), page)
	uassert.False(t, strings.Contains(page, "[click me](https"), page)
	uassert.True(t, strings.Contains(page, "func=Fire"), page)

	home := Render("")
	uassert.True(t, strings.Contains(home, "A shared pot an AI agent can spend only by the rules"), home)
	uassert.True(t, strings.Contains(Render("k/"+id+"/ledger"), "ledger"), "ledger page")
}

// Runs last: the running totals must equal the sum over every kitty created
// by the tests above.
func TestZZ_TotalsMatchKitties(t *testing.T) {
	var b, h, p, d int64
	kitties.Iterate("", "", func(_ string, v any) bool {
		k := v.(*Kitty)
		b, h, p, d = b+k.Balance, h+k.Held, p+k.PaidOut, d+k.Denials
		return false
	})
	tb, th, tp, td := Totals()
	uassert.Equal(t, b, tb)
	uassert.Equal(t, h, th)
	uassert.Equal(t, p, tp)
	uassert.Equal(t, d, td)
	uassert.True(t, kitties.Size() > 5, "expected kitties from earlier tests")
}

func TestRender_UnknownKittyIsNotFound(t *testing.T) {
	for _, path := range []string{"k/999", "k/abc", "k/0", "k/1/nope", "x"} {
		uassert.True(t, strings.HasPrefix(Render(path), "# Not found"), path)
	}
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "1.50 GNOT", gnot(1_500_000))
	uassert.Equal(t, "0.05 GNOT", gnot(50_000))
	uassert.Equal(t, "≈ 1h 0m", duration(1020))
	uassert.Equal(t, "███░░░░░░░", gauge(3, 10))
}
