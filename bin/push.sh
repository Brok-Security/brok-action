#!/usr/bin/env bash
# Push one release's SBOM to Brok, and never fail the build doing it.
#
# This is the whole plugin. The GitHub Action runs this file; the GitLab template carries a copy
# of it; the tests run it directly. There is one implementation of the push and this is it.
#
# It reads its work from the environment, so that the two CI systems can set it the way each of
# them does:
#
#   BROK_INGEST_URL     where Brok's ingest host answers, e.g. https://ingest.example.com
#   BROK_CLIENT_ID      the pipeline credential, made on Brok's Pipelines page
#   BROK_CLIENT_SECRET  its secret
#   BROK_SBOM           path to the CycloneDX JSON document to push
#   BROK_VERSION        the version being released
#   BROK_COMMIT         the commit it was built from (7 to 64 hex characters)
#   BROK_BUILT_AT       optional ISO-8601 instant; now, if unset
#   BROK_PLUGIN         <name>/<version>, e.g. github-action/1.0.0
#
# **Everything here is guarded and the exit code is always 0.** Brok reports, it does not gate: a
# refused push, an unreachable Brok or a file that is not an SBOM all leave the build passing and
# say so on stdout. A plugin that can redden somebody's pipeline is a plugin they will remove.
# This is settled, not a preference: AG-3 and section 7.2 of the requirements, and
# Brok-Security/brok-management#156.

set -u

say() { printf 'brok: %s\n' "$*"; }

# Everything that is not a push leaves through here, so that there is one place where the exit
# code is decided and it says 0.
give_up() {
  say "$*"
  say "The build is not affected: Brok reports, it does not gate."
  exit 0
}

main() {
  local url=${BROK_INGEST_URL:-} id=${BROK_CLIENT_ID:-} secret=${BROK_CLIENT_SECRET:-}
  local sbom=${BROK_SBOM:-} version=${BROK_VERSION:-} commit=${BROK_COMMIT:-}
  local built_at=${BROK_BUILT_AT:-} plugin=${BROK_PLUGIN:-}

  command -v curl >/dev/null 2>&1 || give_up "curl is not on this runner, so nothing can be pushed."

  # Anything that goes into curl's configuration must be one line. A newline there would not be
  # part of the value: it would start another configuration directive, and curl has directives
  # that write files.
  plain "$id"     || give_up "BROK_CLIENT_ID holds a control character. It is not a credential Brok issued."
  plain "$secret" || give_up "BROK_CLIENT_SECRET holds a control character. It is not a credential Brok issued."

  [ -n "$url" ]     || give_up "BROK_INGEST_URL is not set, so there is nowhere to push to."
  [ -n "$id" ]      || give_up "BROK_CLIENT_ID is not set. Make a pipeline credential on Brok's Pipelines page."
  [ -n "$secret" ]  || give_up "BROK_CLIENT_SECRET is not set. Make a pipeline credential on Brok's Pipelines page."
  [ -n "$sbom" ]    || give_up "No SBOM was named."
  [ -n "$version" ] || give_up "No version was given, and Brok files a release under its version."
  [ -n "$commit" ]  || give_up "No commit was given, and this CI system did not say which one it built."

  url=${url%/}

  [ -e "$sbom" ] || give_up "There is no file at '$sbom'. Generate the SBOM before this step runs."
  [ -r "$sbom" ] || give_up "The file at '$sbom' cannot be read."
  [ -s "$sbom" ] || give_up "The file at '$sbom' is empty."

  # The obvious wrong file, caught here rather than sent: a pipeline that points this at its test
  # report should be told what it pointed at, and Brok should not be asked to parse it.
  if ! head -c 4096 "$sbom" | grep -q '"bomFormat"'; then
    give_up "'$sbom' does not look like CycloneDX JSON: it has no \"bomFormat\". Nothing was pushed."
  fi

  case $commit in
    *[!0-9a-fA-F]* | "") give_up "'$commit' is not a commit hash, and Brok files a release under one." ;;
  esac
  if [ "${#commit}" -lt 7 ] || [ "${#commit}" -gt 64 ]; then
    give_up "'$commit' is not a commit hash: 7 to 64 hexadecimal characters."
  fi

  [ -n "$built_at" ] || built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  # --- the token -------------------------------------------------------------------------------
  # A pipeline credential buys exactly one scope. Asking for none is granted none, so `sbom` is
  # named here and nowhere else.
  local token_body token_status token_out
  # The credential goes in on stdin, never in the command line: argv is readable by anything else
  # on the machine through /proc, and this runs on the customer's runner, which is often shared.
  token_out=$(printf 'user = "%s:%s"\n' "$(cfg "$id")" "$(cfg "$secret")" \
              | curl -sS --max-time 60 -w '\n%{http_code}' -K - \
                -d grant_type=client_credentials -d scope=sbom \
                "$url/oauth2/token" 2>&1) || {
    give_up "Brok could not be reached at $url: ${token_out:-no answer}."
  }
  token_status=${token_out##*$'\n'}
  token_body=${token_out%$'\n'*}

  case $token_status in
    200) ;;
    401 | 403)
      give_up "Brok refused the pipeline credential ($token_status). Check BROK_CLIENT_ID and BROK_CLIENT_SECRET." ;;
    404)
      give_up "There is no token endpoint at $url/oauth2/token ($token_status). Check BROK_INGEST_URL: it is the ingest host, not the application." ;;
    *)
      give_up "Brok answered $token_status when asked for a token: $(printf '%s' "$token_body" | tr '\n' ' ' | cut -c1-400)" ;;
  esac

  local token
  token=$(printf '%s' "$token_body" \
            | sed -n 's/.*"access_token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
  [ -n "$token" ] || give_up "Brok's answer carried no access token. Nothing was pushed."
  # The token is whatever answered at BROK_INGEST_URL, so it is not trusted to be well formed:
  # the same one-line rule, checked on the way back as well as on the way out.
  plain "$token" || give_up "The answer's access token holds a control character. Nothing was pushed."

  # --- the push --------------------------------------------------------------------------------
  local query="version=$(enc "$version")&commit=$(enc "$commit")&builtAt=$(enc "$built_at")"
  [ -n "$plugin" ] && query="$query&plugin=$(enc "$plugin")"

  local push_out push_status push_body
  # The token the same way, and for the same reason: a bearer token in argv is a bearer token
  # anyone on the runner can read and use until it expires.
  push_out=$(printf 'header = "Authorization: Bearer %s"\n' "$(cfg "$token")" \
             | curl -sS --max-time 300 -w '\n%{http_code}' -K - \
               -X POST "$url/ingest/sboms?$query" \
               -H 'Content-Type: application/vnd.cyclonedx+json' \
               --data-binary "@$sbom" 2>&1) || {
    give_up "The push to $url did not complete: ${push_out:-no answer}."
  }
  push_status=${push_out##*$'\n'}
  push_body=${push_out%$'\n'*}

  case $push_status in
    2*)
      local release components duplicate
      release=$(field "$push_body" releaseId)
      components=$(field "$push_body" components)
      duplicate=$(field "$push_body" duplicate)
      if [ "$duplicate" = "true" ]; then
        say "Release $version ($commit) was already recorded as release ${release:-?}; Brok kept what the first push said."
      else
        say "Pushed release $version ($commit) to Brok: release ${release:-?}, ${components:-?} components."
      fi
      [ -n "$plugin" ] && say "Recorded as pushed with $plugin."
      exit 0 ;;
    *)
      give_up "Brok refused the push ($push_status): $(printf '%s' "$push_body" | tr '\n' ' ' | cut -c1-400)" ;;
  esac
}

# Percent-encode what goes in the query string. A version may hold a `+` or a space, and a `+` sent
# raw arrives as a space.
enc() {
  local s=$1 out= c i
  for (( i = 0; i < ${#s}; i++ )); do
    c=${s:i:1}
    case $c in
      [a-zA-Z0-9.~_-]) out="$out$c" ;;
      *) out="$out$(printf '%%%02X' "'$c")" ;;
    esac
  done
  printf '%s' "$out"
}

# One line, and nothing that is not printable. The check is separate from cfg() because it has to
# be able to stop the push, and a check inside a $(...) could only stop itself.
plain() {
  case $1 in
    *[[:cntrl:]]*) return 1 ;;
    *) return 0 ;;
  esac
}

# A value as curl's configuration file spells it: inside double quotes, with backslashes and
# quotes escaped, so that a secret holding either is still the secret curl sends.
cfg() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# One field out of Brok's small, flat answer. sed rather than jq: a plugin that needs a tool the
# pipeline did not install is a plugin that fails on somebody's runner.
field() {
  printf '%s' "$1" | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\{0,1\}\([^,\"}]*\)\"\{0,1\}.*/\1/p" | head -n 1
}

main "$@"
