# CLAUDE.md — brok-action

The plugin a customer's pipeline runs: a composite GitHub Action and a GitLab CI template, both
wrapping the existing one-command SBOM push. Read `README.md` before anything else.

**This repository is public.** Everything committed here is readable by anyone, for ever. No
hostnames, no customer names, no tenant identifiers, no credentials, no internal URLs, and no
product code — the only Brok address this repository knows is the one the pipeline passes it in
`BROK_INGEST_URL`. Examples use placeholders.

## This repository is not built by the delivery loop

GitHub does not let a public repository use reusable workflows from a private one, and
`Brok-Security/.github` is private — so the caller workflows every other repository has cannot
work here, and this repository is not in the loop's `CODE_REPOS`. It is written by hand. Do not
add `agent-developer.yml`, `agent-reviewer.yml` or `board.yml`: they would fail before running a
single step, which is exactly what happened on 2026-12-20.

## Build

There is nothing to compile. `bash -n` over the scripts, a YAML parse over `action.yml` and the
GitLab template, and the tests under `tests/` against a stub ingest are the whole of it. `ci.yml`
runs exactly that, on a GitHub-hosted runner.

## Before anything else

1. Read `README.md` in full. It overrides habit.
2. Read the decisions in `Brok-Security/brok-management/architecture/decisions/`. They are
   settled; a change that contradicts one is wrong even if it works.
3. Read a few commits (`git log`) before writing your own. Subjects are a plain sentence saying
   what becomes true ("A refused push leaves the step green and says why"), not a component name
   or a conventional-commit prefix. Bodies explain why.

## How work is done here

- **The plugin never fails a build.** Every command is guarded and every failure is reported on
  stdout, not through the exit code. A test that only proves the happy path does not cover this
  repository's single most important behaviour: test the refusals.
- **Tests never reach a real Brok.** They run against a stub the test itself started. A test that
  pushes to the running stack is a test that writes to production.
- Test first: write the failing test, watch it fail, make it pass.
- Comments explain why, in full sentences. Do not narrate what the next line does.
- One task, one pull request, whose body starts `Closes #<task>`. Do not do more than the task
  asked; file what you noticed instead.
- Never make the plugin do more than push. No gate, no exit code, no build failure, whatever a
  task seems to ask: if a task asks for one, stop and say so on the issue.
