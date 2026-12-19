# brok-action

The packaged way a build pipeline reaches Brok: a GitHub Action, and a GitLab CI template
served from the ingest host. Both wrap the one-command push that Brok's **Pipelines** page has
always offered, and both report their own version with the push, so it is visible which
pipelines run which version of the plugin.

**This repository is public, on purpose.** It is the one exception to "all Brok repositories are
private" (`brok-management/architecture/repo-map.md`, decided 2026-12-19): a GitHub Action can
only be used by `uses:` if the repository it lives in can be read without signing in. It holds
the Action wrapper and the GitLab template, and **no product code** — nothing here knows
anything about Brok that a customer's pipeline does not already know.

## What a pipeline adds

GitHub Actions:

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

GitLab CI:

```yaml
include:
  - remote: "$BROK_INGEST_URL/ci/gitlab/1.0.0/brok.gitlab-ci.yml"
```

> Not built yet. The repository exists so the work can be filed; `Brok-Security/brok-management#151`
> holds the outcome and its acceptance criteria, and the step above is what criterion 1 asks the
> README to show once it is.

## The one rule

**The plugin never fails a build.** Every command it runs is guarded; a refused push, an
unreachable Brok, or a file that is not CycloneDX prints why and leaves the step green. Brok
reports, it does not gate (AG-3 and §7.2 of the requirements, settled outright under
`brok-management#156`).

## Releases

A release tags `v<x.y.z>` and moves `v<x>`, so a pipeline can pin either. The GitLab template is
attached to the release with a `SHA256SUMS`; `brok-infra` fetches **every** `v*` release and
serves each version under `/ci/gitlab/<version>/`, because a pipeline that pinned an old one must
keep working.
