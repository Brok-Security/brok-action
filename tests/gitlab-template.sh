#!/usr/bin/env bash
# The GitLab template is generated, so what is tested is the generator and what it produces —
# including running the embedded push against the same stub the Action's push is tested against.
# A template that parses but cannot run is a template that fails in somebody else's pipeline.
set -uo pipefail

cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"; [ -n "${stub_pid:-}" ] && kill "$stub_pid" 2>/dev/null' EXIT

passed=0; failed=0
ok()  { printf '  ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf '  FAIL %s\n' "$1"; failed=$((failed + 1)); }

version=$(cat VERSION)
bash bin/build-gitlab-template.sh "$work/brok.gitlab-ci.yml" > /dev/null \
  && ok "the generator runs" || bad "the generator failed"

python3 -I - "$work/brok.gitlab-ci.yml" "$version" <<'PY' && ok "the template is what a pipeline can include" || bad "the template is not usable"
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1])); version = sys.argv[2]
job = doc[".brok-sbom"]
assert list(doc) == [".brok-sbom"], doc.keys()
assert job["allow_failure"] is True
assert job["variables"]["BROK_PLUGIN"] == "gitlab-ci/" + version
assert len(job["script"]) == 1
assert "give_up" in job["script"][0], "the push is not embedded"
PY

# It carries this repository's push, not a copy of it that has drifted.
python3 -I - "$work/brok.gitlab-ci.yml" <<'PY' && ok "the embedded push is bin/push.sh, character for character" || bad "the embedded push has drifted from bin/push.sh"
import sys, yaml
script = yaml.safe_load(open(sys.argv[1]))[".brok-sbom"]["script"][0]
opening = "<<'BROK_PUSH_SCRIPT'\n"
start = script.index(opening) + len(opening)
end = script.index("\nBROK_PUSH_SCRIPT\n", start)
embedded = script[start:end]
source = open("bin/push.sh").read()
# The generator strips trailing whitespace to keep the YAML clean; compare on that footing.
norm = lambda t: "\n".join(line.rstrip() for line in t.rstrip("\n").split("\n"))
assert norm(embedded) == norm(source), "embedded push differs from bin/push.sh"
PY

# And it runs. The job's script is POSIX sh in whatever image the pipeline uses, so it is run with
# sh here, against the same stub.
cat > "$work/bom.json" <<'JSON'
{"bomFormat":"CycloneDX","specVersion":"1.6","version":1,"components":[]}
JSON
rm -f "$work/requests.log"; touch "$work/requests.log"
env STUB_LOG="$work/requests.log" STUB_SECRET=s3cret python3 -I tests/stub-ingest.py > "$work/port" &
stub_pid=$!
for _ in $(seq 1 50); do port=$(cat "$work/port" 2>/dev/null) && [ -n "$port" ] && break; sleep 0.1; done
[ -n "${port:-}" ] || { echo "the stub did not start"; exit 1; }

python3 -I -c '
import sys, yaml
open(sys.argv[2], "w").write(yaml.safe_load(open(sys.argv[1]))[".brok-sbom"]["script"][0])
' "$work/brok.gitlab-ci.yml" "$work/job.sh"

out=$(cd "$work" && env -i PATH="$PATH" HOME="$work" \
        CI_PROJECT_DIR="$work" CI_COMMIT_SHA=0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c \
        CI_COMMIT_TAG=2.0.0 CI_COMMIT_REF_NAME=main \
        BROK_INGEST_URL="http://127.0.0.1:$port" BROK_CLIENT_ID=pipeline-1 \
        BROK_CLIENT_SECRET=s3cret BROK_SBOM="$work/bom.json" \
        BROK_PLUGIN="gitlab-ci/$version" \
        sh "$work/job.sh" 2>&1); code=$?
kill "$stub_pid" 2>/dev/null; wait "$stub_pid" 2>/dev/null; stub_pid=

[ "$code" -eq 0 ] && ok "the job leaves the pipeline passing" || bad "the job exited $code: $out"
printf '%s' "$out" | grep -q "Pushed release 2.0.0" \
  && ok "the job pushes the tag it is building" \
  || bad "the job did not push: $(printf '%s' "$out" | tr '\n' ' ')"
grep -q "plugin=gitlab-ci%2F$version" "$work/requests.log" \
  && ok "the job names itself gitlab-ci/$version" \
  || bad "the job did not name the plugin: $(cat "$work/requests.log")"
[ -e "$work/.brok-push.sh" ] \
  && bad "the job left its script behind in the project directory" \
  || ok "the job cleans up after itself"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
