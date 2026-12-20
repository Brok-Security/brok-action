#!/usr/bin/env bash
# Generate the GitLab CI template that a pipeline includes.
#
#   build-gitlab-template.sh [output path]      default: dist/brok.gitlab-ci.yml
#
# GitLab's `include: remote:` fetches one file, so the template has to carry the push with it:
# there is no repository checked out to run it from. It therefore embeds bin/push.sh rather than
# restating it. Generated, so that the push a GitLab pipeline runs is the same push the tests run
# and the Action runs, down to the character — two copies of this logic would drift, and the one
# that drifted would be the one nobody tests.
set -euo pipefail

cd "$(dirname "$0")/.."
version=$(cat VERSION)
out=${1:-dist/brok.gitlab-ci.yml}
mkdir -p "$(dirname "$out")"

{
  cat <<HEADER
# Brok's GitLab CI template, version $version. Generated from bin/push.sh — do not edit.
#
# A pipeline includes this and extends the hidden job:
#
#   include:
#     - remote: "\$BROK_INGEST_URL/ci/gitlab/$version/brok.gitlab-ci.yml"
#
#   push-sbom:
#     extends: .brok-sbom
#     variables:
#       BROK_SBOM: bom.json
#       BROK_VERSION: \$CI_COMMIT_TAG
#
# BROK_INGEST_URL, BROK_CLIENT_ID and BROK_CLIENT_SECRET are the project's CI/CD variables; mask
# the secret. The job never fails the pipeline, and carries allow_failure as well, so that even a
# runner that cannot start it leaves the pipeline passing.

.brok-sbom:
  allow_failure: true
  variables:
    BROK_PLUGIN: "gitlab-ci/$version"
  script:
    - |
      # POSIX sh, because this is whatever shell the job's image has. The push itself needs bash.
      if ! command -v bash >/dev/null 2>&1; then
        echo "brok: this image has no bash, so nothing was pushed."
        echo "brok: The build is not affected: Brok reports, it does not gate."
        exit 0
      fi
      BROK_VERSION="\${BROK_VERSION:-\$CI_COMMIT_TAG}"
      BROK_VERSION="\${BROK_VERSION:-\$CI_COMMIT_REF_NAME}"
      BROK_COMMIT="\${BROK_COMMIT:-\$CI_COMMIT_SHA}"
      export BROK_VERSION BROK_COMMIT
      cat > "\$CI_PROJECT_DIR/.brok-push.sh" <<'BROK_PUSH_SCRIPT'
HEADER

  # The implementation, indented to sit inside the YAML block scalar. A quoted heredoc delimiter,
  # so the shell writes it out exactly as it is here.
  sed 's/^/      /; s/[[:space:]]*$//' bin/push.sh

  cat <<'FOOTER'
      BROK_PUSH_SCRIPT
      bash "$CI_PROJECT_DIR/.brok-push.sh"
      rm -f "$CI_PROJECT_DIR/.brok-push.sh"
FOOTER
} > "$out"

echo "wrote $out ($(wc -l < "$out") lines, version $version)"
