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
# KEY defaults to mandate-owner. gnokey asks for that key's password itself.
# Network defaults to Onyx; prefix any command with NET=mainnet for gnoland-1.
# Amounts are in GNOT (decimals allowed, e.g. 0.5). ALLOWLIST is comma-separated.
set -euo pipefail

CMD="${1:-}"
case "${NET:-onyx}" in   # NET=mainnet ./scripts/kitty.sh ... for gnoland-1
  onyx)    REMOTE="https://rpc.onyx.testnets.gno.land:443"; CHAIN="onyx-1";    WEB="https://onyx.testnets.gno.land" ;;
  mainnet) REMOTE="https://rpc.gno.land:443";               CHAIN="gnoland-1"; WEB="https://gno.land" ;;
  *) echo "NET must be onyx or mainnet" >&2; exit 1 ;;
esac
SRC_ADDR="g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7"     # deployer address written in the sources
OWNER_ADDR="${KITTY_ADDR:-$SRC_ADDR}"                   # namespace the live realm sits under
RPATH="gno.land/r/$OWNER_ADDR/kitty/v0"
DEPLOY_GAS=(-gas-fee 100000ugnot -gas-wanted 50000000)  # realm needs ~32M; fee floor 0.001 ugnot/gas
CALL_GAS=(-gas-fee 15000ugnot -gas-wanted 15000000)     # fee floor is 0.001 ugnot per gas wanted
HERE="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$HERE/kitty-log-${NET:-onyx}.txt"

need() { command -v "$1" >/dev/null || { echo "missing '$1' (see README)"; exit 1; }; }
stamp() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
ugnot() { awk -v g="$1" 'BEGIN { if (g !~ /^[0-9]+(\.[0-9]+)?$/) exit 1; printf "%d", g * 1000000 + 0.5 }' \
  || { echo "amount must be a number of GNOT, got '$1'" >&2; exit 1; }; }

addr_of() {
  local a
  a=$(gnokey list | grep -E "^[0-9]+\. $1 " | grep -oE 'addr: g1[0-9a-z]+' | cut -d' ' -f2 || true)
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
  out=$(gnokey maketx addpkg -pkgpath "$path" -pkgdir "$dir" "${DEPLOY_GAS[@]}" \
        -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "$KEY") || {
    echo "$out"; stamp "addpkg FAILED $path"; return 1; }
  echo "$out"
  stamp "addpkg OK $path height=$(echo "$out" | awk '/^HEIGHT:/{print $2}') tx=$(echo "$out" | awk '/^TX HASH:/{print $3}')"
}

call() {
  # call FUNC [SEND] -- ARGS...   (stdout only, so gnokey's password prompt stays visible)
  local fn="$1" send="$2"; shift 3
  local args=() a
  for a in "$@"; do args+=(-args "$a"); done
  local sendflag=()
  [ -n "$send" ] && sendflag=(-send "$send")
  echo "--- $fn as $KEY"
  gnokey maketx call -pkgpath "$RPATH" -func "$fn" "${args[@]}" "${sendflag[@]}" "${CALL_GAS[@]}" \
    -broadcast=true -chainid "$CHAIN" -remote "$REMOTE" "$KEY"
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
    addpkg "gno.land/r/$ADDR/kitty/v0" "$BUILD/r" || {
      echo
      echo "Realm refused. If the error mentions the kittypolicy import, the package is"
      echo "still inert: wait until 'status' shows it enabled, then run deploy-realm."
      exit 1; }
    [ "$ADDR" = "$SRC_ADDR" ] || echo "Note: deployed under $ADDR; export KITTY_ADDR=$ADDR for the other commands."
    echo
    echo "Submitted on $CHAIN. Check it with: NET=${NET:-onyx} ./scripts/kitty.sh status $KEY"
    [ "$CHAIN" = onyx-1 ] && echo "  GPAS:   https://gpas.onyx.testnets.gno.land/?path=gno.land/r/$ADDR/kitty/v0"
    echo "  gnoweb: $WEB/r/$ADDR/kitty/v0"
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
    echo "The new id is the last number in the output above. Page: $WEB/r/$OWNER_ADDR/kitty/v0:k/<id>"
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
    echo "Empty result (\"\") means it went through; anything else is the refusal reason, now on the ledger."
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
  page)
    [ $# -eq 2 ] || { sed -n '15p' "$0"; exit 1; }
    need gnokey
    gnokey query vm/qrender --data "$RPATH:k/$2" -remote "$REMOTE" 2>&1 | sed 's/^data: //'
    echo; echo "$WEB/r/$OWNER_ADDR/kitty/v0:k/$2"
    ;;
  *)
    sed -n '2,19p' "$0"; exit 1
    ;;
esac
