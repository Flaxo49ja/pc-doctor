#!/usr/bin/env bash
# Regression harness for the claims table — the part that turns "RAM claimed
# 16GB, 8GB detected" into a FAIL.
#
# The functions under test are extracted from pc-doctor.sh rather than copied,
# so this cannot pass while the shipped script is broken. No hardware, no root,
# no network: claims_table only formats states it is given.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src="$here/../pc-doctor.sh"

# ---- stand-ins for the reporting layer --------------------------------
B=""; G=""; Y=""; R=""; C=""; X=""
declare -a SCORECARD=()
declare -A CLAIM_STATE=() CLAIMS=() DETECTED=()
WORSE_COUNT=0
BATT_HEALTH=""
tr() { echo "${1:-}"; }
pass_tag() { echo "[PASS]"; }
fail_tag() { echo "[FAIL]"; }
warn_tag() { echo "[WARN]"; }
info_tag() { echo "[INFO]"; }
record() { SCORECARD+=("$1|$2|$3|${4:-}"); }
json_add() { :; }
hr() { :; }
modelsdb_check() { :; }

for fn in cmp_num claim_row claims_table; do
  body=$(sed -n "/^$fn() {/,/^}/p" "$src")
  [ -n "$body" ] || { echo "could not extract $fn from $src" >&2; exit 2; }
  eval "$body"
done

# ---- tiny assertion helpers -----------------------------------------
fails=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok   $1"
  else
    echo "  FAIL $1: expected '$2', got '$3'" >&2
    fails=$((fails + 1))
  fi
}
present() { # present <name> <needle> <haystack...>
  local name="$1" needle="$2"; shift 2
  case "$*" in
    *"$needle"*) echo "  ok   $name" ;;
    *) echo "  FAIL $name: '$needle' not in '${*:-<empty>}'" >&2; fails=$((fails + 1)) ;;
  esac
}

# claims_table mutates CLAIM_STATE/WORSE_COUNT, so it must run in *this* shell;
# $(...) would throw that state away with the subshell.
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
out=""
run_claims() { claims_table >"$tmp" 2>&1; out=$(cat "$tmp"); }

reset_case() {
  SCORECARD=(); CLAIM_STATE=(); CLAIMS=(); DETECTED=()
  WORSE_COUNT=0; BATT_HEALTH=""
}

echo "== state tokens agree with claim_row =="
check "cmp_num 16 vs 8" "MISMATCH-WORSE" "$(cmp_num 16 8 0)"
check "cmp_num 8 vs 16" "MISMATCH-BETTER" "$(cmp_num 8 16 0)"
check "cmp_num 8 vs 8" "MATCH" "$(cmp_num 8 8 0)"
check "cmp_num unclaimed" "UNCLAIMED" "$(cmp_num "" 8 0)"
check "cmp_num unreadable disk" "UNCLAIMED" "$(cmp_num 8 "?" 0)"
check "cmp_num tolerance" "MATCH" "$(cmp_num 512 500 30)"
check "decimal claim" "MISMATCH-WORSE" "$(cmp_num 15.6 14 0)"
check "units in claim" "MISMATCH-WORSE" "$(cmp_num 16GB 8 0)"
check "garbage claim" "UNCLAIMED" "$(cmp_num "no idea" 8 0)"

echo "== a seller who inflates RAM is caught =="
reset_case
CLAIMS[ram]=16; DETECTED[ram]=8
run_claims
check "state" "MISMATCH-WORSE" "${CLAIM_STATE[RAM]}"
check "counted as worse" "1" "$WORSE_COUNT"
present "scored WARN" "WARN|claims-ram|" "${SCORECARD[@]}"
present "prints FAIL" "[FAIL]" "$out"

echo "== honest RAM claim passes =="
reset_case
CLAIMS[ram]=8; DETECTED[ram]=8
run_claims
check "state" "MATCH" "${CLAIM_STATE[RAM]}"
check "not counted as worse" "0" "$WORSE_COUNT"
present "scored PASS" "PASS|claims-ram|" "${SCORECARD[@]}"

echo "== a smaller SSD sold as a bigger one is caught =="
reset_case
CLAIMS[sto]=512; DETECTED[sto]=256
run_claims
check "storage size" "MISMATCH-WORSE" "${CLAIM_STATE[Storage size]}"

echo "== an HDD sold as an SSD is caught =="
reset_case
CLAIMS[type]=ssd; DETECTED[type]=hdd
run_claims
check "storage type" "MISMATCH-WORSE" "${CLAIM_STATE[Storage type]}"
check "counted as worse" "1" "$WORSE_COUNT"

echo "== an HDD sold as an SSD is the only downgrade =="
reset_case
CLAIMS[type]=hdd; DETECTED[type]=ssd
run_claims
check "storage type" "MISMATCH-BETTER" "${CLAIM_STATE[Storage type]}"
check "not a fraud signal" "0" "$WORSE_COUNT"

echo "== a smaller screen than claimed is caught =="
reset_case
CLAIMS[screen]=15.6; DETECTED[screen]=14
run_claims
check "screen" "MISMATCH-WORSE" "${CLAIM_STATE[Screen]}"
check "counted as worse" "1" "$WORSE_COUNT"

echo "== a typo in the claim is unverified, not a crash =="
reset_case
CLAIMS[ram]="dunno"; DETECTED[ram]=8
run_claims
check "RAM" "UNCLAIMED" "${CLAIM_STATE[RAM]}"
check "not counted as worse" "0" "$WORSE_COUNT"

echo "== no claims at all is not a fraud signal =="
reset_case
run_claims
check "nothing counted" "0" "$WORSE_COUNT"
check "RAM unclaimed" "UNCLAIMED" "${CLAIM_STATE[RAM]}"
present "no FAIL printed" "no worse-than-reality patterns" "$out"

echo
if [ "$fails" -eq 0 ]; then
  echo "claims table: all checks passed"
else
  echo "claims table: $fails check(s) failed" >&2
  exit 1
fi
