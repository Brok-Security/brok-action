# brok-action

The packaged way a build pipeline reaches Brok: a GitHub Action, and a GitLab CI template served
from the ingest host. Both wrap the one-command push that Brok's **Pipelines** page has always
offered, and both report their own version with the push, so it is visible which pipelines run
which version of the plugin.

**This repository is public, on purpose.** It is the one exception to "all Brok repositories are
private" (`brok-management/architecture/repo-map.md`, decided 2026-12-19): a GitHub Action can only
be used by `uses:` if the repository it lives in can be read without signing in. It holds the
plugin and **no product code** — nothing here knows anything about Brok that a customer's pipeline
does not already pass it.

## GitHub Actions

One step:

```yaml
- uses: Brok-Security/brok-action@v1
  with:
    sbom: target/bom.json
    version: ${{ github.ref_name }}
  env:
    BROK_INGEST_URL: ${{ secrets.BROK_INGEST_URL }}
    BROK_CLIENT_ID: ${{ secrets.BROK_CLIENT_ID }}
    BROK_CLIENT_SECRET: ${{ secrets.BROK_CLIENT_SECRET }}
```

The commit defaults to the one the workflow is running on. The three secrets may be passed as
inputs (`ingest-url`, `client-id`, `client-secret`) instead, if a workflow would rather not set
them in the environment.

| Input | Required | Default |
|---|---|---|
| `sbom` | yes | — |
| `version` | yes | — |
| `commit` | no | the workflow's own commit |
| `built-at` | no | now |
| `ingest-url`, `client-id`, `client-secret` | no | `BROK_INGEST_URL`, `BROK_CLIENT_ID`, `BROK_CLIENT_SECRET` |

## GitLab CI

The template is served by the Brok you push to, one address per version:

```yaml
include:
  - remote: "$BROK_INGEST_URL/ci/gitlab/1.0.0/brok.gitlab-ci.yml"

push-sbom:
  extends: .brok-sbom
  variables:
    BROK_SBOM: bom.json
    BROK_VERSION: $CI_COMMIT_TAG
```

`BROK_INGEST_URL`, `BROK_CLIENT_ID` and `BROK_CLIENT_SECRET` are the project's CI/CD variables;
mask the secret. The commit defaults to `$CI_COMMIT_SHA` and the version to the tag being built.

## The one rule

**The plugin never fails a build.** Every command it runs is guarded, and the exit code is always
0: a refused push, an unreachable Brok, a missing file or one that is not CycloneDX all print why
and leave the step green. Brok reports, it does not gate (AG-3 and §7.2 of the requirements,
settled outright under `brok-management#156`).

That is the behaviour `tests/push.sh` spends most of its cases on. Each one asserts both what the
pipeline is told and that the build survived, against a stub ingest the test starts itself — these
tests never touch a real Brok.

## What is in here

| | |
|---|---|
| `bin/push.sh` | the whole plugin: get a token with scope `sbom`, post the document, report. One implementation, no second copy |
| `action.yml` | the GitHub Action, a composite wrapper around that script |
| `bin/build-gitlab-template.sh` | generates the GitLab template, with `push.sh` embedded — `include: remote:` fetches one file, so the template has to carry the push with it |
| `tests/` | the stub ingest and the cases, run by `ci` on every pull request |
| `VERSION` | what the plugin reports itself as. The release checks the tag agrees with it |

## Releases

Tagging `v<x.y.z>` runs the tests, generates the template, publishes the release with
`brok.gitlab-ci.yml` and a `SHA256SUMS`, and moves `v<x>`. `brok-infra` fetches **every** `v*`
release and serves each version under `/ci/gitlab/<version>/`, because a pipeline that pinned an
old one must keep working — so a release is never deleted or re-tagged.

## Not built by the delivery loop

Every other Brok repository is built by agents through the caller workflows in
`Brok-Security/.github`. This one cannot be: GitHub does not let a **public** repository use
reusable workflows from a **private** one, and `.github` is private. So `brok-action` is not in the
loop's repository list, has no agent or board workflows, and is written by hand. Its `ci` and
`release` are self-contained and run on GitHub-hosted runners.
