#!/usr/bin/env bash
# SOPS + age round-trip for a generic (non-KMS) environment: docs/MIGRATION.md §9.7.
#
# Self-contained and offline: creates two throwaway age keys and a non-secret fixture in a private temp directory,
# encrypts/decrypts with the same creation-rule shape as k8s-cluster-infra/.sops.yaml (encrypted_regex data|stringData),
# runs the negative cases, then deletes the temp directory (keys included) on exit, even on failure.
# Never prints private keys, recipients or plaintext: output is one PASS/FAIL line per check plus a short error class.
# Does not read the caller's keys: HOME is redirected and SOPS_AGE_* / AWS_* are unset.
#
# Usage: bash tests/sops-age-roundtrip.sh        (needs sops >= 3.8, age-keygen, cmp, python3, yq v4)
# Exit:  0 = all checks passed, 1 = at least one FAIL, 2 = missing tool.
set -uo pipefail

for t in sops age-keygen cmp python3 yq; do
  command -v "$t" >/dev/null 2>&1 || { printf 'missing tool: %s\n' "$t" >&2; exit 2; }
done

W="$(mktemp -d "${TMPDIR:-/tmp}/sops-age-rt.XXXXXX")" || exit 2
chmod 700 "$W"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/repo/clusters/generic/infra/demo" "$W/repo/clusters/generic/other"
export HOME="$W/home"
unset SOPS_AGE_KEY SOPS_AGE_KEY_FILE SOPS_AGE_SSH_PRIVATE_KEY_FILE SOPS_KMS_ARN AWS_PROFILE AWS_ACCESS_KEY_ID \
  AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

age-keygen -o "$W/key-test.txt" >/dev/null 2>&1 || { echo "FAIL age-keygen (test key)"; exit 1; }
age-keygen -o "$W/key-wrong.txt" >/dev/null 2>&1 || { echo "FAIL age-keygen (wrong key)"; exit 1; }
chmod 600 "$W"/key-*.txt
RCPT="$(grep -o 'age1[0-9a-z]*' "$W/key-test.txt" | head -1)"

cd "$W/repo" || exit 1
cat >.sops.yaml <<EOF
creation_rules:
  - path_regex: (^|/)clusters/generic/infra/[^/]+/secrets\.generic\.enc\.yaml\$
    encrypted_regex: '^(data|stringData)\$'
    age: ${RCPT}
EOF
F=clusters/generic/infra/demo/secrets.generic.enc.yaml
printf 'stringData:\n  demo-key: not-a-real-secret-fixture-%s\nmeta:\n  owner: kp-test\n' "$(date +%s)" >"$W/plain.yaml"
cp "$W/plain.yaml" "$F"

fails=0
res() { printf '%-4s %-46s %s\n' "$1" "$2" "${3:-}"; [[ "$1" == PASS ]] || fails=$((fails + 1)); }
errclass() { grep -m1 -oiE "$1" "$W/err" | head -1 | grep . || echo "(see sops error class)"; }

if sops --encrypt --in-place "$F" 2>"$W/err"; then res PASS "encrypt with age recipient (rule match)"; else res FAIL "encrypt" "$(errclass 'no matching creation rules|error[^:]*')"; fi
if grep -q 'ENC\[AES256_GCM' "$F" && ! grep -q 'not-a-real-secret-fixture' "$F" && grep -q 'owner: kp-test' "$F"; then
  res PASS "ciphertext: data encrypted, other keys clear"
else res FAIL "ciphertext content"; fi

# sops re-serialises YAML (its own indentation), so compare semantically: both sides normalised by yq to sorted JSON.
if ! SOPS_AGE_KEY_FILE="$W/key-test.txt" sops --decrypt "$F" >"$W/dec.yaml" 2>"$W/err"; then
  res FAIL "decrypt with test key" "$(errclass 'failed to get the data key|MAC mismatch|could not decrypt|error[^:]*')"
elif yq -o=json -I0 'sort_keys(..)' "$W/plain.yaml" >"$W/plain.norm" && yq -o=json -I0 'sort_keys(..)' "$W/dec.yaml" >"$W/dec.norm" \
  && cmp -s "$W/plain.norm" "$W/dec.norm"; then
  res PASS "decrypt with test key == fixture (semantic)"
else res FAIL "decrypt ok but content differs from fixture"; fi
rm -f "$W/dec.yaml" "$W/dec.norm" "$W/plain.norm"

if SOPS_AGE_KEY_FILE="$W/key-wrong.txt" sops --decrypt "$F" >/dev/null 2>"$W/err"; then res FAIL "wrong key must fail"
else res PASS "wrong key fails" "$(errclass 'failed to get the data key|no identity matched|Error getting data key')"; fi

if sops --decrypt "$F" >/dev/null 2>"$W/err"; then res FAIL "missing key must fail"
else res PASS "missing key fails closed" "$(errclass 'failed to get the data key|Error getting data key')"; fi

cp "$F" "$W/corrupt.enc.yaml"
python3 -I - "$W/corrupt.enc.yaml" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
m = re.search(r'ENC\[AES256_GCM,data:([A-Za-z0-9+/=]+)', s)
i = m.start(1) + 2
s = s[:i] + ('A' if s[i] != 'A' else 'B') + s[i + 1:]
open(p, 'w').write(s)
PY
if SOPS_AGE_KEY_FILE="$W/key-test.txt" sops --decrypt --input-type yaml "$W/corrupt.enc.yaml" >/dev/null 2>"$W/err"; then
  res FAIL "corrupted ciphertext must fail"
else res PASS "corrupted ciphertext fails" "$(errclass 'MAC mismatch|could not decrypt|failed to decrypt')"; fi

sed 's/owner: kp-test/owner: tampered/' "$F" >"$W/tampered.enc.yaml"
if SOPS_AGE_KEY_FILE="$W/key-test.txt" sops --decrypt --input-type yaml "$W/tampered.enc.yaml" >/dev/null 2>"$W/err"; then
  res FAIL "tampered clear field must fail (MAC)"
else res PASS "tampered unencrypted field fails (MAC)" "$(errclass 'MAC mismatch')"; fi

if SOPS_AGE_KEY_FILE="$W/key-test.txt" sops --decrypt "$W/plain.yaml" >/dev/null 2>"$W/err"; then
  res FAIL "plaintext input must not be accepted"
else res PASS "plaintext file rejected (no fallback)" "$(errclass 'sops metadata not found')"; fi

cp "$W/plain.yaml" clusters/generic/other/secrets.yaml
if sops --encrypt --in-place clusters/generic/other/secrets.yaml >/dev/null 2>"$W/err"; then
  res FAIL "path outside rules must not encrypt"
else res PASS "no matching creation rule fails closed" "$(errclass 'no matching creation rules found')"; fi

rm -f "$W/plain.yaml" clusters/generic/other/secrets.yaml "$W/err"
printf 'RESULT: %s failure(s); temp dir (keys, ciphertext) removed on exit\n' "$fails"
[[ "$fails" -eq 0 ]]
