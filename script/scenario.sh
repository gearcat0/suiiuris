#!/usr/bin/env bash
# End-to-end scenario against a live deployment (deployments/suiiuris-<chainid>.json), with three
# throwaway members whose keys are in .scenario/keys.env. Every vote is a real Souspli letter,
# built and checked by Souspli's own format library (souspli/make-letter.ts) and relayed on chain.
#
#   RPC=<url> FUNDER="--account dorami --password-file ~/.castw" script/scenario.sh
#
# FUNDER is the cast wallet option that pays the members' gas money.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${RPC:?set RPC}" "${FUNDER:?set FUNDER}"
set -a; . .scenario/keys.env; set +a

CHAIN=$(cast chain-id --rpc-url "$RPC")
J=deployments/suiiuris-$CHAIN.json
jget() { python3 -c "import json;print(json.load(open('$J'))['$1'])"; }
SOCIETY=$(jget society); ASSEMBLY=$(jget assembly); USDT=$(jget usdt); ATOKEN=$(jget aToken)
FAUCET=0xC959483DBa39aa9E78757139af0e9a2EDEb3f42D
TSX=../souspli/node_modules/.bin/tsx
ZERO=0x0000000000000000000000000000000000000000000000000000000000000000
SALT_BASE=$(date +%s)
N=0

say() { printf '\n== %s\n' "$*"; }
# Public RPC endpoints drop a request now and then: try a few times before giving up.
retry() {
  local i
  for i in 1 2 3 4 5; do
    if "$@"; then return 0; fi
    echo "   (attempt $i failed; retrying)" >&2; sleep 8
  done
  echo "giving up after 5 attempts" >&2; return 1
}
send_once() {
  local key=$1 out; shift
  out=$(cast send --rpc-url "$RPC" --private-key "$key" "$@" --json) || return 1
  echo "$out" | python3 -c "import json,sys;r=json.load(sys.stdin);assert r['status'] in ('0x1',1),r;print('   tx',r['transactionHash'],'gas',int(r['gasUsed'],16))"
}
send() { retry send_once "$@"; } # send <key> <to> <sig> [args...]
call() { retry cast call --rpc-url "$RPC" "$@"; }
usd() { python3 -c "print(f'{int(\"$1\".split()[0])/1e6:.2f}')"; }

# propose <kind> <abi-encoded payload>  -> decision id
propose() {
  N=$((N + 1))
  local salt; salt=$(cast to-uint256 $((SALT_BASE + N)))
  local id; id=$(call "$ASSEMBLY" "decisionId(uint8,bytes,bytes32)(bytes32)" "$1" "$2" "$salt")
  send "$ALICE_KEY" "$ASSEMBLY" "propose(uint8,bytes,bytes32)" "$1" "$2" "$salt" >&2
  echo "$id"
}
# voice <relayer key> <decision id> <signer key> <for|veto>: write a Souspli letter, relay it
voice() {
  local letter env prog stance
  letter=$($TSX souspli/make-letter.ts --key "$3" --chain "$CHAIN" --society "$SOCIETY" --subject "$2" --stance "$4" --enc)
  env=$(echo "$letter" | python3 -c "import json,sys;print(json.load(sys.stdin)['envelope'])")
  prog=$(echo "$letter" | python3 -c "import json,sys;print(json.load(sys.stdin)['prog'])")
  echo "   letter $(echo "$letter" | python3 -c "import json,sys;d=json.load(sys.stdin);print(d['id'],'by',d['author'],'says',d['stance'])")"
  [ "$4" = for ] && stance=0 || stance=1
  send "$1" "$ASSEMBLY" "submitLetters(bytes32,(bytes,bytes32,uint8)[])" "$2" "[($env,$prog,$stance)]"
}
state() { call "$ASSEMBLY" "decision(bytes32)((uint8,uint8,uint48,uint32,uint32,uint32,uint48,bytes))" "$1" | python3 -c "
import sys,re; f=sys.stdin.read().strip('()\n').split(', ')
print('   decision state:', ['None','Open','Passed','Vetoed','Executed'][int(f[1])], '| committee for', f[3], '| members for', f[4], '| vetoes', f[5])"; }
wait_window() { # wait out the veto window
  local secs; secs=$(call "$ASSEMBLY" "config()(address,address,address,uint32,uint16,uint16)" | sed -n 4p | cut -d' ' -f1)
  if [[ "$RPC" == *127.0.0.1* || "$RPC" == *localhost* ]]; then
    cast rpc --rpc-url "$RPC" evm_increaseTime "$secs" >/dev/null; cast rpc --rpc-url "$RPC" evm_mine >/dev/null
  else
    echo "   waiting $secs s for the veto window"; sleep $((secs + 30))
  fi
}
admit() { # admit <name> <addr>: committee admits; returns once executed
  local payload id
  payload=$(cast abi-encode "f(address,bytes32,bytes32)" "$2" "$(cast keccak "passport:$2")" "$(cast keccak "passport-proof letter of $1")")
  id=$(propose 2 "$payload")
  voice "$BOB_KEY" "$id" "$ALICE_KEY" for
  if ! state "$id" | grep -q Executed; then voice "$BOB_KEY" "$id" "$BOB_KEY" for; fi
  if ! state "$id" | grep -q Executed; then wait_window; send "$BOB_KEY" "$ASSEMBLY" "execute(bytes32)" "$id"; fi
  state "$id"
}
join() { # join <key>
  send "$1" "$USDT" "approve(address,uint256)" "$SOCIETY" 0
  send "$1" "$USDT" "approve(address,uint256)" "$SOCIETY" "$(cast max-uint)"
  send "$1" "$SOCIETY" "join(bytes)" 0x
}
# new_request <key> <amount> <pledgers> <letter text>: sets R to the new request's id
new_request() {
  local before; before=$(call "$SOCIETY" "requestCount()(uint256)")
  send "$1" "$SOCIETY" "request(uint128,address[],bytes32)" "$2" "$3" "$(cast keccak "$4")"
  R=$before
  while [ "$R" = "$before" ]; do sleep 3; R=$(call "$SOCIETY" "requestCount()(uint256)"); done
}
# Stages run in order; FROM=<stage> resumes a run that stopped part-way.
STAGES="fund admit rebalance cover dispute veto"
FROM=${FROM:-fund}
stage() { [[ " ${STAGES#*"$FROM"} $FROM " == *" $1 "* ]]; }
request_state() { call "$SOCIETY" "getRequest(uint256)((address,uint8,uint48,address,uint48,uint48,address,uint128,uint128,uint128,uint128,bytes32,bytes32,address[],uint128[],uint128))" "$1" | python3 -c "
import sys; f=sys.stdin.read().strip('()\n').split(', ')
print('   request $1:', ['None','Open','Taken','Receipted','Confirmed','Repaid','Seized','Settled','Cancelled'][int(f[1])])"; }
summary() {
  for who in ALICE BOB CAROL; do
    local a=${who}_ADDR
    local m; m=$(call "$SOCIETY" "member(address)((uint8,bool,uint48,uint32,uint32,uint32,uint128,uint128,bytes32))" "${!a}" | tr -d '()' )
    echo "   $who collateral $(echo "$m" | cut -d, -f7 | xargs | cut -d' ' -f1 | python3 -c 'print(int(input())/1e6)') locked $(echo "$m" | cut -d, -f8 | xargs | cut -d' ' -f1 | python3 -c 'print(int(input())/1e6)') credit $(usd "$(call "$SOCIETY" "creditOf(address)(uint256)" "${!a}")") wallet $(usd "$(call "$USDT" "balanceOf(address)(uint256)" "${!a}")")"
  done
  echo "   society idle $(usd "$(call "$USDT" "balanceOf(address)(uint256)" "$SOCIETY")") in Aave $(usd "$(call "$ATOKEN" "balanceOf(address)(uint256)" "$SOCIETY")") reserve $(usd "$(call "$SOCIETY" "reserve()(uint256)")")"
}

if stage fund; then
say "Funding three members with gas money and 2000 test USDT each (Aave faucet)"
for who in ALICE BOB CAROL; do
  a=${who}_ADDR
  if [ "$(cast balance --rpc-url "$RPC" "${!a}")" = 0 ]; then
    # shellcheck disable=SC2086
    retry cast send --rpc-url "$RPC" $FUNDER "${!a}" --value 0.01ether --json >/dev/null
  fi
  if [ "$(call "$USDT" "balanceOf(address)(uint256)" "${!a}" | cut -d' ' -f1)" = 0 ]; then
    # shellcheck disable=SC2086
    retry cast send --rpc-url "$RPC" $FUNDER "$FAUCET" "mint(address,address,uint256)" "$USDT" "${!a}" 2000000000 --json >/dev/null
  fi
  echo "   $who ${!a}"
done

fi
if stage admit; then
say "Admission: the committee admits Alice by letter (nobody is a member yet, so the veto window runs)"
admit alice "$ALICE_ADDR"; join "$ALICE_KEY"
say "Admission of Bob and Carol"
admit bob "$BOB_ADDR"; join "$BOB_KEY"
admit carol "$CAROL_ADDR"; join "$CAROL_KEY"
echo "   active members: $(call "$SOCIETY" "activeCount()(uint256)")"

fi
if stage rebalance; then
say "Rebalance: half of the pool to Aave"
send "$ALICE_KEY" "$SOCIETY" "rebalance()"
summary

fi
if stage cover; then
say "Carol pledges 250 of her collateral to Alice; Alice asks for 600 (500 own + 100 of Carol's)"
send "$CAROL_KEY" "$SOCIETY" "setPledge(address,uint128)" "$ALICE_ADDR" 250000000
new_request "$ALICE_KEY" 600000000 "[$CAROL_ADDR]" "alice's request letter"; R1=$R
say "Bob volunteers, pays by PromptPay (off chain), submits his receipt; Alice acknowledges"
send "$BOB_KEY" "$SOCIETY" "claim(uint256)" "$R1"
send "$BOB_KEY" "$SOCIETY" "submitReceipt(uint256,bytes32)" "$R1" "$(cast keccak "bob's receipt letter")"
send "$ALICE_KEY" "$SOCIETY" "acknowledge(uint256)" "$R1"
request_state "$R1"
say "Bob collects 600; Alice repays 612; Bob collects his 12 reward"
send "$BOB_KEY" "$SOCIETY" "collect()"
send "$ALICE_KEY" "$SOCIETY" "repay(uint256)" "$R1"
send "$BOB_KEY" "$SOCIETY" "collect()"
request_state "$R1"
summary

fi
if stage dispute; then
say "Disputed payment: Bob asks for 100, Carol pays, Bob stays silent. Letters settle it."
new_request "$BOB_KEY" 100000000 "[]" "bob's request letter"; R2=$R
send "$CAROL_KEY" "$SOCIETY" "claim(uint256)" "$R2"
send "$CAROL_KEY" "$SOCIETY" "submitReceipt(uint256,bytes32)" "$R2" "$(cast keccak "carol's receipt letter")"
D2=$(propose 0 "$(cast abi-encode "f(uint256,bytes32)" "$R2" "$(cast keccak "carol's receipt letter")")")
voice "$CAROL_KEY" "$D2" "$ALICE_KEY" for; state "$D2"
voice "$CAROL_KEY" "$D2" "$CAROL_KEY" for; state "$D2"
request_state "$R2"
send "$BOB_KEY" "$SOCIETY" "repay(uint256)" "$R2"

fi
if stage veto; then
say "Veto: Alice asks for 50, Bob pays. Alice moves to reject his receipt; Bob and Carol veto."
new_request "$ALICE_KEY" 50000000 "[]" "alice's second request letter"; R3=$R
send "$BOB_KEY" "$SOCIETY" "claim(uint256)" "$R3"
send "$BOB_KEY" "$SOCIETY" "submitReceipt(uint256,bytes32)" "$R3" "$(cast keccak "bob's second receipt letter")"
D3=$(propose 1 "$(cast abi-encode "f(uint256,bytes32)" "$R3" "$(cast keccak "bob's second receipt letter")")")
voice "$ALICE_KEY" "$D3" "$ALICE_KEY" for; state "$D3"
voice "$ALICE_KEY" "$D3" "$BOB_KEY" veto; state "$D3"
voice "$ALICE_KEY" "$D3" "$CAROL_KEY" veto; state "$D3"
request_state "$R3"
say "The members then confirm the payment by majority letters; Alice repays"
D4=$(propose 0 "$(cast abi-encode "f(uint256,bytes32)" "$R3" "$(cast keccak "bob's second receipt letter")")")
voice "$CAROL_KEY" "$D4" "$BOB_KEY" for
voice "$CAROL_KEY" "$D4" "$CAROL_KEY" for; state "$D4"
send "$ALICE_KEY" "$SOCIETY" "repay(uint256)" "$R3"
send "$BOB_KEY" "$SOCIETY" "collect()"
send "$CAROL_KEY" "$SOCIETY" "collect()"

fi
say "Final state"
for i in $(seq 1 "$(call "$SOCIETY" "requestCount()(uint256)")"); do request_state "$i"; done
summary
echo "$ZERO" >/dev/null
