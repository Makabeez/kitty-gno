package kittypolicy

import "testing"

const (
	vendorA  = "g1w3jhxap3ta047h6lta047h6lta047h6l4mfnm7"
	vendorB  = "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"
	stranger = "g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7"
)

func base() Policy {
	return Policy{
		PerSpendCap:  2_000_000,
		WindowCap:    6_000_000,
		WindowBlocks: 1020, // ~1 hour on Onyx
		Allowlist:    []string{vendorA, vendorB},
	}
}

func TestValidate(t *testing.T) {
	if err := Validate(base(), 100); err != nil {
		t.Fatalf("base policy should be valid: %v", err)
	}
	cases := []struct {
		name string
		edit func(*Policy)
		want error
	}{
		{"zero per-spend cap", func(p *Policy) { p.PerSpendCap = 0 }, ErrCaps},
		{"per-spend above window cap", func(p *Policy) { p.PerSpendCap = 7_000_000 }, ErrCaps},
		{"zero window", func(p *Policy) { p.WindowBlocks = 0 }, ErrWindow},
		{"window too long", func(p *Policy) { p.WindowBlocks = MaxWindowBlocks + 1 }, ErrWindow},
		{"expiry in the past", func(p *Policy) { p.ExpiryHeight = 100 }, ErrExpiryPast},
		{"empty allowlist", func(p *Policy) { p.Allowlist = nil }, ErrAllowlist},
		{"invalid address", func(p *Policy) { p.Allowlist = []string{"g1nope"} }, ErrAllowlist},
		{"duplicate address", func(p *Policy) { p.Allowlist = []string{vendorA, vendorA} }, ErrAllowlist},
	}
	for _, c := range cases {
		p := base()
		c.edit(&p)
		if got := Validate(p, 100); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

func TestParseAllowlist(t *testing.T) {
	got := ParseAllowlist(" " + vendorA + " ,, " + vendorB + ",")
	if len(got) != 2 || got[0] != vendorA || got[1] != vendorB {
		t.Fatalf("got %v", got)
	}
}

// Each rule fires with its own reason, in the documented order.
func TestCheck_Order(t *testing.T) {
	p := base()
	p.ExpiryHeight = 5000
	w := Window{StartHeight: 100}
	cases := []struct {
		name   string
		w      Window
		height int64
		to     string
		amount int64
		want   string
	}{
		{"allowed", w, 200, vendorA, 1_000_000, OK},
		{"expired beats everything", w, 5000, stranger, -1, Expired},
		{"not allowlisted beats bad amount", w, 200, stranger, -1, NotAllowlisted},
		{"bad amount", w, 200, vendorA, 0, BadAmount},
		{"over per-spend cap", w, 200, vendorA, 2_000_001, OverSpendCap},
		{"over window cap", Window{StartHeight: 100, Spent: 5_000_000}, 200, vendorA, 1_500_000, OverWindowCap},
		{"exactly fills window", Window{StartHeight: 100, Spent: 4_000_000}, 200, vendorA, 2_000_000, OK},
	}
	for _, c := range cases {
		if got := Check(p, c.w, c.height, c.to, c.amount); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
}

func TestRoll(t *testing.T) {
	p := base()
	fresh := Roll(p, Window{}, 500)
	if fresh.StartHeight != 500 || fresh.Spent != 0 {
		t.Fatalf("first roll: %+v", fresh)
	}
	open := Roll(p, Window{StartHeight: 500, Spent: 3}, 500+1019)
	if open.StartHeight != 500 || open.Spent != 3 {
		t.Fatalf("window should still be open: %+v", open)
	}
	reset := Roll(p, Window{StartHeight: 500, Spent: 3}, 500+1020)
	if reset.StartHeight != 1520 || reset.Spent != 0 {
		t.Fatalf("window should reset: %+v", reset)
	}
}

// Documents the known edge of a fixed window: spending can reach 2x WindowCap
// across a boundary. Kept as a test so the limit stays visible.
func TestRoll_BoundaryAllowsTwoWindowsBackToBack(t *testing.T) {
	p := base()
	w := Window{StartHeight: 1000, Spent: p.WindowCap} // full at the end of window 1
	h := int64(1000 + 1019)
	if Check(p, w, h, vendorA, 1) != OverWindowCap {
		t.Fatal("window 1 should be full")
	}
	w = Roll(p, w, h+1) // one block later: new window
	if Check(p, w, h+1, vendorA, p.PerSpendCap) != OK {
		t.Fatal("new window should accept spending right away")
	}
}

func TestRemainingAndResetsAt(t *testing.T) {
	p := base()
	w := Window{StartHeight: 100, Spent: 4_500_000}
	if r := Remaining(p, w, 200); r != 1_500_000 {
		t.Fatalf("remaining = %d", r)
	}
	if r := Remaining(p, w, 100+1020); r != p.WindowCap {
		t.Fatalf("remaining after reset = %d", r)
	}
	if ResetsAt(p, w) != 1120 || ResetsAt(p, Window{}) != 0 {
		t.Fatal("ResetsAt wrong")
	}
}
