#!/usr/bin/env bash
# What the plugin does, and above all what it does when things go wrong.
#
# Every case asserts two things: what the pipeline is told, and that the build survived. The
# second is the one that matters — a plugin that reddens a pipeline is a plugin that gets deleted,
# and "never fails the build" is a promise this repository makes in writing (AG-3, section 7.2,
# brok-management#156). It is tested here, not assumed.
set -uo pipefail

cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"; [ -n "${stub_pid:-}" ] && kill "$stub_pid" 2>/dev/null' EXIT

passed=0; failed=0
ok()   { printf '  ok   %s\n' "$1"; passed=$((passed + 1)); }
bad()  { printf '  FAIL %s\n' "$1"; failed=$((failed + 1)); }

# A real CycloneDX document, small but shaped like one.
cat > "$work/bom.json" <<'JSON'
{"bomFormat":"CycloneDX","specVersion":"1.5","version":1,
 "components":[{"type":"library","name":"left-pad","version":"1.3.0"}]}
JSON
printf 'this is a test report, not an SBOM\n' > "$work/not-a-bom.txt"

start_stub() {
  rm -f "$work/requests.log"; touch "$work/requests.log"
  env STUB_LOG="$work/requests.log" STUB_SECRET=s3cret "$@" \
    python3 -I tests/stub-ingest.py > "$work/port" &
  stub_pid=$!
  for _ in $(seq 1 50); do
    port=$(cat "$work/port" 2>/dev/null) && [ -n "$port" ] && break
    sleep 0.1
  done
  [ -n "${port:-}" ] || { echo "the stub did not start"; exit 1; }
}
stop_stub() { kill "$stub_pid" 2>/dev/null; wait "$stub_pid" 2>/dev/null; stub_pid=; }

# run <name> -- runs push.sh with the given environment, never letting its exit code end this
# script, and leaves the output in $out and the exit code in $code.
run() {
  out=$(env "$@" "$root/bin/push.sh" 2>&1); code=$?
}

expect_green() {
  if [ "$code" -eq 0 ]; then ok "$1 — the build survives"; else bad "$1 — exit $code, which fails the build"; fi
}
expect_says() {
  if printf '%s' "$out" | grep -qi -- "$2"; then ok "$1 — says \"$2\""
  else bad "$1 — does not say \"$2\". It said: $(printf '%s' "$out" | tr '\n' ' ')"; fi
}
expect_pushed() {
  if grep -q '^POST /ingest/sboms' "$work/requests.log"; then ok "$1 — pushed"
  else bad "$1 — nothing was pushed"; fi
}
expect_not_pushed() {
  if grep -q '^POST /ingest/sboms' "$work/requests.log"; then
    bad "$1 — pushed something, and nothing should have been recorded"
  else ok "$1 — recorded nothing"; fi
}

base_env() {
  printf '%s\n' \
    "BROK_INGEST_URL=http://127.0.0.1:$port" \
    "BROK_CLIENT_ID=pipeline-1" \
    "BROK_CLIENT_SECRET=s3cret" \
    "BROK_SBOM=$work/bom.json" \
    "BROK_VERSION=1.4.0" \
    "BROK_COMMIT=0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c" \
    "BROK_PLUGIN=github-action/1.0.0"
}

echo "A push that works"
start_stub
run $(base_env)
expect_green "a good push"
expect_says "a good push" "Pushed release 1.4.0"
expect_says "a good push" "3 components"
expect_says "a good push" "pushed with github-action/1.0.0"
expect_pushed "a good push"
if grep -q 'plugin=github-action%2F1.0.0' "$work/requests.log"; then
  ok "a good push — names the plugin and its version in the query"
else
  bad "a good push — the query carried no plugin: $(cat "$work/requests.log")"
fi
stop_stub

echo "The same release pushed twice"
start_stub STUB_DUPLICATE=true
run $(base_env)
expect_green "a repeat push"
expect_says "a repeat push" "already recorded"
expect_says "a repeat push" "kept what the first push said"
stop_stub

echo "A wrong secret"
start_stub
run $(base_env | sed 's/^BROK_CLIENT_SECRET=.*/BROK_CLIENT_SECRET=wrong/')
expect_green "a wrong secret"
expect_says "a wrong secret" "refused the pipeline credential"
expect_says "a wrong secret" "not affected"
expect_not_pushed "a wrong secret"
stop_stub

echo "Brok refuses the push itself"
start_stub STUB_PUSH_STATUS=400
run $(base_env)
expect_green "a refused push"
expect_says "a refused push" "refused the push (400)"
expect_says "a refused push" "refused by the stub"
stop_stub

echo "A file that is not CycloneDX"
start_stub
run $(base_env | sed "s|^BROK_SBOM=.*|BROK_SBOM=$work/not-a-bom.txt|")
expect_green "not an SBOM"
expect_says "not an SBOM" "does not look like CycloneDX"
expect_not_pushed "not an SBOM"
stop_stub

echo "No such file"
start_stub
run $(base_env | sed "s|^BROK_SBOM=.*|BROK_SBOM=$work/absent.json|")
expect_green "a missing file"
expect_says "a missing file" "There is no file at"
expect_not_pushed "a missing file"
stop_stub

echo "An empty file"
start_stub
: > "$work/empty.json"
run $(base_env | sed "s|^BROK_SBOM=.*|BROK_SBOM=$work/empty.json|")
expect_green "an empty file"
expect_says "an empty file" "is empty"
expect_not_pushed "an empty file"
stop_stub

echo "Brok cannot be reached"
start_stub
dead=$((port + 20000)); [ "$dead" -gt 65000 ] && dead=$((port - 20000))
run $(base_env | sed "s|^BROK_INGEST_URL=.*|BROK_INGEST_URL=http://127.0.0.1:$dead|")
expect_green "an unreachable Brok"
expect_says "an unreachable Brok" "could not be reached"
expect_not_pushed "an unreachable Brok"
stop_stub

echo "The wrong address altogether"
start_stub
run $(base_env | sed "s|^BROK_INGEST_URL=.*|BROK_INGEST_URL=http://127.0.0.1:$port/somewhere|")
expect_green "the wrong address"
expect_says "the wrong address" "no token endpoint"
stop_stub

echo "Things the pipeline forgot"
start_stub
run $(base_env | sed 's/^BROK_CLIENT_ID=.*/BROK_CLIENT_ID=/')
expect_green "no client id"
expect_says "no client id" "BROK_CLIENT_ID is not set"

run $(base_env | sed 's/^BROK_INGEST_URL=.*/BROK_INGEST_URL=/')
expect_green "no ingest url"
expect_says "no ingest url" "nowhere to push to"

run $(base_env | sed 's/^BROK_VERSION=.*/BROK_VERSION=/')
expect_green "no version"
expect_says "no version" "No version was given"

run $(base_env | sed 's/^BROK_COMMIT=.*/BROK_COMMIT=not-a-hash/')
expect_green "a commit that is not one"
expect_says "a commit that is not one" "is not a commit hash"
expect_not_pushed "anything the pipeline forgot"
stop_stub

echo "A version that needs encoding"
# Not through run(), because this value has a space in it and the point of the case is that such a
# value survives the journey. A version like "1.4.0+build 7" sent raw would reach Brok as
# something else, and a release filed under the wrong version is worse than no release.
start_stub
out=$(env $(base_env | grep -v '^BROK_VERSION=') BROK_VERSION='1.4.0+build 7' \
        "$root/bin/push.sh" 2>&1); code=$?
expect_green "an awkward version"
if grep -q 'version=1.4.0%2Bbuild%207&' "$work/requests.log"; then
  ok "an awkward version — encoded in the query"
else
  bad "an awkward version — query was $(cat "$work/requests.log")"
fi
stop_stub

echo "An answer that tries to inject curl configuration"
# The token comes back from whatever BROK_INGEST_URL points at. Written into curl's configuration
# unchecked, a newline in it would start a second directive, and curl has directives that write
# files on the runner. A hostile or hijacked ingest host does not get to do that.
start_stub STUB_TOKEN='good
output = /tmp/brok-should-not-exist'
run $(base_env)
expect_green "an escaped newline in the token"
# Conforming JSON escapes a newline, so this arrives as the two characters \ and n. curl's
# configuration would turn that back into a newline inside a quoted value, which is why cfg()
# escapes the backslash: the value is sent as it was written and Brok refuses it.
expect_says "an escaped newline in the token" "refused the push"
if [ -e /tmp/brok-should-not-exist ]; then
  bad "an escaped newline in the token — curl was made to write a file"
  rm -f /tmp/brok-should-not-exist
else
  ok "an escaped newline in the token — nothing was written"
fi
stop_stub

# And answers that do not bother to be valid JSON, so the control character is real. A newline
# leaves nothing for the line-based reader to find; a character that is not a line break gets
# through it and is stopped by the check.
start_stub STUB_TOKEN_BODY='{"access_token":"good
output = /tmp/brok-should-not-exist","token_type":"Bearer"}'
run $(base_env)
expect_green "a newline in the token"
expect_says "a newline in the token" "carried no access token"
expect_not_pushed "a newline in the token"
stop_stub

start_stub STUB_TOKEN_BODY="$(printf '{"access_token":"good\033output","token_type":"Bearer"}')"
run $(base_env)
expect_green "a real control character in the token"
expect_says "a real control character in the token" "control character"
expect_not_pushed "a real control character in the token"
if [ -e /tmp/brok-should-not-exist ]; then
  bad "a real control character in the token — curl was made to write a file"
  rm -f /tmp/brok-should-not-exist
else
  ok "a real control character in the token — nothing was written"
fi
stop_stub

echo "The credential never reaches the command line"
# argv is readable through /proc by anything else on the machine, and this runs on the customer's
# runner. The behaviour cases above already prove the credential still authenticates; this one
# proves it does not travel where it could be read while it does.
if grep -qE -- '-u[[:space:]]+"|--user|-H[[:space:]]+"Authorization' bin/push.sh; then
  bad "credentials in argv — push.sh passes a credential or token as a curl argument"
else
  ok "credentials in argv — none: both go in through curl's configuration on stdin"
fi

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
