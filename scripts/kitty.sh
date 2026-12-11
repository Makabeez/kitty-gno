#!/usr/bin/env bash
# Kitty on Gno.land: test, deploy, and drive the demo from the command line.
#
#   ./scripts/kitty.sh test                          offline tests + lint
#   ./scripts/kitty.sh deploy [KEY]                  test, then addpkg kittypolicy + kitty
#   ./scripts/kitty.sh deploy-realm [KEY]            addpkg the realm only (package was inert)
#   ./scripts/kitty.sh status [KEY]                  balance + approval status of both paths
#
#   ./scripts/kitty.sh create  KEY AGENT_ADDR PER_GNOT WINDOW_GNOT WINDOW_BLOCKS ALLOWLIST
#   ./scripts/kitty.sh fund    KEY ID GNOT
#   ./scripts/kitty.sh spend   KEY ID TO_ADDR GNOT "memo"      (KEY = the agent)
#   ./scripts/kitty.sh request KEY ID TO_ADDR GNOT "memo"      (KEY = the agent)
#   ./scripts/kitty.sh approve KEY ID SEQ | reject KEY ID SEQ  (KEY = the owner)
#   ./scripts/kitty.sh fire    KEY ID                          (KEY = the owner)
#   ./scripts/kitty.sh page    ID                              print the kitty page
#
#   ./scripts/kitty.sh topup   FROM_KEY TO_ADDR GNOT              send GNOT for fees and storage
#   ./scripts/kitty.sh session MASTER_KEY SESSION_KEY [EXPIRY] [LIMIT_GNOT]
#                              MASTER_KEY lets SESSION_KEY sign calls to this realm only
#   ./scripts/kitty.sh bind    KEY ID AGENT_ADDR [SESSION_KEY|SESSION_ADDR]  (KEY = owner)
#                              set the agent, optionally bound to one session key
#   MASTER=agent-key ./scripts/kitty.sh spend SESSION_KEY ...  spend/request signed by the
#                              session key on behalf of the agent
#
# KEY defaults to mandate-owner. gnokey asks for that key's password itself.
# Network defaults to Onyx; prefix any command with NET=mainnet for gnoland-1.
# Amounts are in GNOT (decimals allowed, e.g. 0.5). ALLOWLIST is comma-separated.
set -euo pipefail

CMD="${1:-}"
case "${NET:-onyx}" in   # NET=mainnet ./scripts/kitty.sh ... for gnoland-1
  onyx)    REMOTE="https://rpc.onyx.testnets.gno.land:443"; CHAIN="onyx-1";    WEB="https://onyx.testnets.gno.land" ;;
  mainnet) REMOTE="https://rpc.gno.land:443";               CHAIN="gnoland-1"; WEB="https://gno.land" ;;
  local)   REMOTE="http://127.0.0.1:26657";                 CHAIN="dev";       WEB="http://127.0.0.1:8888" ;;
  *) echo "NET must be onyx, mainnet or local" >&2; exit 1 ;;
esac
SRC_ADDR="g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7"     # deployer address written in the sources
OWNER_ADDR="${KITTY_ADDR:-$SRC_ADDR}"                   # namespace the live realm sits under
RPATH="gno.land/r/$OWNER_ADDR/kitty/v1"
DEPLOY_GAS=(-gas-fee 100000ugnot -gas-wanted 50000000)  # realm needs ~32M; fee floor 0.001 ugnot/gas
CALL_GAS=(-gas-fee 15000ugnot -gas-wanted 15000000)     # fee floor is 0.001 ugnot per gas wanted
HERE="$(cd "$(dirname "$0")/.." && pwd)"
# Extra gnokey flags, e.g. GNOKEY_EXTRA="-home /tmp/keys" for a separate keybase.
read -r -a GKX <<< "${GNOKEY_EXTRA:-}"
LOG="$HERE/kitty-log-${NET:-onyx}.txt"

need() { command -v "$1" >/dev/null || { echo "missing '$1' (see README)"; exit 1; }; }

# gk runs gnokey with its stderr passed through line by line, so the password
# prompt stays visible, but a chain error is cut down to one readable line.
errfilter() {
  awk '/^--= Error =--/ { err = 1; next }
       err && /^Data: / && !shown { print "✗ refused: " substr($0, 7); shown = 1; fflush(); next }
       err { next }
       { print; fflush() }'
}
gk() {
  # stdout goes straight to fd 3 (the terminal); only stderr runs through the filter.
  { gnokey "$@" 2>&1 1>&3 3>&- | errfilter >&2; } 3>&1
  return "${PIPESTATUS[0]}"
}
stamp() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
ugnot() { awk -v g="$1" 'BEGIN { if (g !~ /^[0-9]+(\.[0-9]+)?$/) exit 1; printf "%d", g * 1000000 + 0.5 }' \
  || { echo "amount must be a number of GNOT, got '$1'" >&2; exit 1; }; }

addr_of() {
  local a
  a=$(gnokey list "${GKX[@]}" | grep -E "^[0-9]+\. $1 " | grep -oE 'addr: g1[0-9a-z]+' | cut -d' ' -f2 || true)
  [ -n "$a" ] || { echo "key '$1' not found in gnokey list" >&2; exit 1; }
  echo "$a"
}

build_copy() {
  # Sources without tests, with the deployer's address swapped in if it differs.
  local addr="$1" out
  out="$(mktemp -d)"
  mkdir -p "$out/p" "$out/r"
  cp "$HERE"/p/kittypolicy/*.gno "$HERE"/p/kittypolicy/gnomod.toml "$out/p/"
  cp "$HERE"/r/kitty/*.gno "$HERE"/r/kitty/gnomod.toml "$out/r/"
  rm -f "$out"/p/*_test.gno "$out"/r/*_test.gno
  sed -i "s/$SRC_ADDR/$addr/g" "$out"/p/* "$out"/r/*
  echo "$out"
}

addpkg() {
  local path="$1" dir="$2" out
  echo "--- addpkg $path"
  out=$(gk maketx addpkg -pkgpath "$path" -pkgdir "$dir" "${DEPLOY_GAS[@]}" \
        -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "${GKX[@]}" "$KEY") || {
    echo "$out"; stamp "addpkg FAILED $path"; return 1; }
  echo "$out"
  stamp "addpkg OK $path height=$(echo "$out" | awk '/^HEIGHT:/{print $2}') tx=$(echo "$out" | awk '/^TX HASH:/{print $3}')"
}

call() {
  # call FUNC [SEND] -- ARGS...   (stdout only, so gnokey's password prompt stays visible)
  local fn="$1" send="$2"; shift 3
  local args=() a
  for a in "$@"; do args+=(-args "$a"); done
  local sendflag=() masterflag=()
  [ -n "$send" ] && sendflag=(-send "$send")
  if [ -n "${MASTER:-}" ]; then
    masterflag=(-master "$MASTER")
    echo "--- $fn signed by session key $KEY on behalf of $MASTER (password: $KEY)"
  else
    echo "--- $fn as $KEY (password: $KEY)"
  fi
  gk maketx call "${masterflag[@]}" -pkgpath "$RPATH" -func "$fn" "${args[@]}" "${sendflag[@]}" "${CALL_GAS[@]}" \
    -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "${GKX[@]}" "$KEY"
  stamp "$fn $*"
}

meta() {
  echo "  $1"
  gnokey query vm/qpkgmeta_json --data "$1" -remote "$REMOTE" 2>&1 | sed -n 's/^data: /    /p'
}

case "$CMD" in
  test)
    need gno
    cd "$HERE" && gno test ./p/... ./r/... && gno lint ./p/... ./r/... && echo "tests + lint OK"
    ;;
  deploy|deploy-realm)
    need gno; need gnokey
    KEY="${2:-mandate-owner}"
    ADDR="$(addr_of "$KEY")"
    echo "Deployer: $ADDR"
    (cd "$HERE" && gno test ./p/... ./r/... && gno lint ./p/... ./r/...)
    BUILD="$(build_copy "$ADDR")"
    if [ "$CMD" = deploy ]; then
      addpkg "gno.land/p/$ADDR/kittypolicy/v0" "$BUILD/p"
    fi
    addpkg "gno.land/r/$ADDR/kitty/v1" "$BUILD/r" || {
      echo
      echo "Realm refused. If the error mentions the kittypolicy import, the package is"
      echo "still inert: wait until 'status' shows it enabled, then run deploy-realm."
      exit 1; }
    [ "$ADDR" = "$SRC_ADDR" ] || echo "Note: deployed under $ADDR; export KITTY_ADDR=$ADDR for the other commands."
    echo
    echo "Submitted on $CHAIN. Check it with: NET=${NET:-onyx} ./scripts/kitty.sh status $KEY"
    [ "$CHAIN" = onyx-1 ] && echo "  GPAS:   https://gpas.onyx.testnets.gno.land/?path=gno.land/r/$ADDR/kitty/v1"
    echo "  gnoweb: $WEB/r/$ADDR/kitty/v1"
    ;;
  status)
    need gnokey
    KEY="${2:-mandate-owner}"
    ADDR="$(addr_of "$KEY")"
    echo "Network: $CHAIN"
    echo "Balance of $KEY ($ADDR):"
    gnokey query "bank/balances/$ADDR" -remote "$REMOTE" 2>&1 | sed -n 's/^data: /  /p'
    echo "Approval status:"
    meta "gno.land/p/$OWNER_ADDR/kittypolicy/v0"
    meta "$RPATH"
    ;;
  create)
    [ $# -eq 7 ] || { sed -n '9p' "$0"; exit 1; }
    need gnokey; KEY="$2"
    PER="$(ugnot "$4")"; CAP="$(ugnot "$5")"
    call Create "" -- "$3" "$PER" "$CAP" "$6" 0 "$7"
    echo "The new id is the last number in the output above. Page: $WEB/r/$OWNER_ADDR/kitty/v1:k/<id>"
    ;;
  fund)
    [ $# -eq 4 ] || { sed -n '10p' "$0"; exit 1; }
    need gnokey; KEY="$2"
    AMT="$(ugnot "$4")"
    call Deposit "${AMT}ugnot" -- "$3"
    ;;
  spend|request)
    [ $# -eq 6 ] || { sed -n '11,12p' "$0"; exit 1; }
    need gnokey; KEY="$2"
    FN=Spend; [ "$CMD" = request ] && FN=Request
    AMT="$(ugnot "$5")"
    call "$FN" "" -- "$3" "$4" "$AMT" "$6"
    if [ "$FN" = Spend ]; then
      echo "(\"\" string) = paid. Any other word is the refusal reason, now on the ledger."
    else
      echo "(N int64) (\"\" string) = queued as request N; the owner runs: approve OWNER $3 N (or reject)."
      echo "(0 int64) plus a word = refused, reason on the ledger."
    fi
    ;;
  approve|reject)
    [ $# -eq 4 ] || { sed -n '13p' "$0"; exit 1; }
    need gnokey; KEY="$2"
    FN=Approve; [ "$CMD" = reject ] && FN=Reject
    call "$FN" "" -- "$3" "$4"
    ;;
  fire)
    [ $# -eq 3 ] || { sed -n '14p' "$0"; exit 1; }
    need gnokey; KEY="$2"
    call Fire "" -- "$3"
    ;;
  topup)
    [ $# -eq 4 ] || { sed -n '17p' "$0"; exit 1; }
    need gnokey; KEY="$2"; AMT="$(ugnot "$4")"
    echo "--- send $4 GNOT from $KEY to $3 (password: $KEY)"
    gk maketx send -send "${AMT}ugnot" -to "$3" "${CALL_GAS[@]}" \
      -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "${GKX[@]}" "$KEY"
    stamp "topup $3 $AMT"
    ;;
  session)
    [ $# -ge 3 ] && [ $# -le 5 ] || { sed -n '18,19p' "$0"; exit 1; }
    need gnokey; KEY="$2"; SKEY="$3"; EXP="${4:-7d}"; LIM="$(ugnot "${5:-3}")"
    SPUB=$(gnokey list "${GKX[@]}" | grep -E "^[0-9]+\. $SKEY " | grep -oE 'pub: gpub1[0-9a-z]+' | cut -d' ' -f2 || true)
    [ -n "$SPUB" ] || { echo "key '$SKEY' not found in gnokey list (create it: gnokey add $SKEY)" >&2; exit 1; }
    echo "--- $KEY authorizes session key $SKEY: calls to $RPATH only, $EXP, up to ${5:-3} GNOT incl. fees+storage (password: $KEY)"
    gk maketx session create -pubkey "$SPUB" -expires-at "$EXP" -allow-paths "vm/exec:$RPATH" \
      -spend-limit "${LIM}ugnot" "${CALL_GAS[@]}" -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "${GKX[@]}" "$KEY"
    stamp "session $KEY -> $SKEY ($(addr_of "$SKEY"))"
    echo "Session key address: $(addr_of "$SKEY")  (bind it with: ./scripts/kitty.sh bind OWNER ID $(addr_of "$KEY") $SKEY)"
    ;;
  bind)
    [ $# -eq 4 ] || [ $# -eq 5 ] || { sed -n '20,21p' "$0"; exit 1; }
    need gnokey; KEY="$2"; SADDR=""
    if [ $# -eq 5 ]; then
      case "$5" in
        g1*) SADDR="$5" ;;              # a session address, e.g. from gnomcp's gno_auth_status
        *)   SADDR="$(addr_of "$5")" ;; # a session key in your gnokey keybase
      esac
    fi
    call SetAgent "" -- "$3" "$4" "$SADDR"
    ;;
  page)
    [ $# -eq 2 ] || { sed -n '15p' "$0"; exit 1; }
    need gnokey
    gnokey query vm/qrender --data "$RPATH:k/$2" -remote "$REMOTE" 2>&1 | sed 's/^data: //'
    echo; echo "$WEB/r/$OWNER_ADDR/kitty/v1:k/$2"
    ;;
  *)
    sed -n '2,28p' "$0"; exit 1
    ;;
esac
