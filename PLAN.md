# PZ Unified Development Plan

This file routes execution. Linear owns task bodies, dependencies, acceptance
criteria, assignment, and status. GitHub owns code review and immutable CI
evidence. Jujutsu owns local changes and workspaces. Tana records chronology and
lessons but does not override Linear.

## Canonical control plane

- Project: [PZ Unified Development][linear-project]  
  Fallback: Linear project ID `96925f70-103f-4667-8880-83970dc4c98e`.
- Coordinator: [CEL-682][cel-682]  
  Fallback: Linear issue `CEL-682`.
- Inherited protocol: [CEL-668][cel-668]  
  Fallback: Linear issue `CEL-668` and its attached Three-Repo Agent Execution
  Protocol.
- Repository: [EugOT/pz](https://github.com/EugOT/pz)  
  Fallback operator path: `/Volumes/Crucial/ghq/github.com/EugOT/pz`.
- Coverage backlog: [GitHub PR #19](https://github.com/EugOT/pz/pull/19) and
  [`docs/TEST-COVERAGE-PLAN.md`](docs/TEST-COVERAGE-PLAN.md).
- Product specification: [`docs/PZ-TODO.md`](docs/PZ-TODO.md).
- Working chronology: Tana node `9VfptmBg0aIk` under the 2026-07-13 day node.

## Verified baseline

Observed on `Evgeniis-Mac-mini` on 2026-07-13:

- `main@origin`: change `wxlqylkr`, commit `c5a7042efabe`.
- Normalized integration baseline: change `vvxtkxtw`, commit `23046c722b27`.
- Workspace-policy change: `tlqsovny`, commit `41bcaede`.
- Current clean integration lane: `tpttzvkq`, commit `663c8f2f`.
- Preserved legacy state: change `ruvvvttv`, commit `2b0946036d78`, local
  bookmark `preserved/cel-683-recovered-pre-merge`.
- Preserved legacy delta against `main@origin`: 45 paths, 1 added, 35
  modified, 9 deleted, 1,897 insertions, and 7,932 deletions.
- Preserved recovery patch SHA-256:
  `8caf03ba36a314d89e56768c9042c11f49849133429913f23846322d37fc580b`.
- The six recovery-patch intents are merged or superseded on current main. The
  patch must not be replayed.
- GitHub PRs #1 through #22 are merged. No open PZ PR or GitHub issue existed
  at the baseline check.
- `docs/TEST-COVERAGE-PLAN.md` matches PR #19 head
  `e97d3525f2a99e7675039c86b835187fc8392572` byte-for-byte. Both SHA-256
  values are
  `8dfc0dec137d7da5bb84dc83da271dd1e524e4ebe84fbb1c2962474d8ffec9b4`.
- Required Zig: `0.16.0-dev.3142+5ccfeb926`.
- `zig fmt --check build.zig src`: passed.
- `zig build check --summary failures`: passed after the pinned dependency
  fetch was allowed.
- `timeout 60 zig build test 2>&1 | tail -5`: invoked exactly once, exited 0,
  and produced no final output lines.
- `mnemnion/pretty` is pinned to `zig0.16-shim-compat`; its fetched
  `build.zig` uses `.link_libc = true`. CEL-451 is Done.
- CEL-656 is Done from merged PR #22.

## Milestones

- M0 — Reconcile & Baseline: preserve legacy state, normalize main, verify the
  build, and enforce workspace policy. Exit when CEL-683, CEL-684, and CEL-724
  are Done.
- M1 — Governance & Test Contract: track this plan and reconcile every deferred
  claim from merged PRs. Exit when CEL-685 and CEL-686 are Done.
- M2 — Built-in Task Management: implement SK8 through disjoint,
  dependency-ordered changes. Exit when CEL-687 through CEL-690 are Done.
- M3 — Integration, UX & Release Gate: integrate verified changes, run terminal
  checks once, and publish coherent evidence. Exit when CEL-691 is Done.

## Linear issue graph

Statuses in this table are the verified snapshot used to create this plan.
Linear remains authoritative when a status changes.

| Issue | Status | Contention key | Depends on | Owned outcome |
| --- | --- | --- | --- | --- |
| [CEL-682](https://linear.app/cellkinetica/issue/CEL-682/control-pz-unified-execution-ledger-and-jj-workspace-dispatcher) | In Progress | `repo:control` | CEL-668 protocol | Project dispatcher and evidence ledger |
| [CEL-683](https://linear.app/cellkinetica/issue/CEL-683/pz-preserve-divergent-legacy-jj-change-and-normalize-onto-mainorigin) | Done | `repo:control` | None | Preserve `ruvvvttv` and normalize the operator workspace |
| [CEL-684](https://linear.app/cellkinetica/issue/CEL-684/pz-verify-main-baseline-and-reconcile-stale-zig-blocker-cel-451) | Done | `repo:baseline` | CEL-683 | Bounded build/test baseline and CEL-451 reconciliation |
| [CEL-724](https://linear.app/cellkinetica/issue/CEL-724/pz-track-planmd-and-ignore-issue-scoped-jj-workspaces) | Done | `repo:workspace-policy` | CEL-683 | Track `PLAN.md` and ignore `.jj-ws/` |
| [CEL-685](https://linear.app/cellkinetica/issue/CEL-685/pz-create-canonical-planmd-and-verify-merged-coverage-plan-provenance) | In Progress | `docs:plan` | CEL-683, CEL-724 | This file and read-only coverage provenance |
| [CEL-686](https://linear.app/cellkinetica/issue/CEL-686/pz-reconcile-merged-pr-1-22-deferred-acceptance-and-test-debt) | Todo | `audit:merged-prs` | CEL-684, CEL-685 | Classify every merged PR caveat and create only proven follow-ups |
| [CEL-687](https://linear.app/cellkinetica/issue/CEL-687/pz-sk8-implement-secure-single-file-tasklist-core) | Todo | `core:tasks` | CEL-684, CEL-685, CEL-686 | `src/core/tasks/**` storage, parser, renderer, and properties |
| [CEL-688](https://linear.app/cellkinetica/issue/CEL-688/pz-sk8-wire-todo-tool-policy-audit-events-context-and-proofs) | Todo | `runtime:todo` | CEL-687 | Coupled tool, runtime, session, policy, audit, event, and proof wiring |
| [CEL-689](https://linear.app/cellkinetica/issue/CEL-689/pz-sk8-implement-todo-transcript-overlay-and-keyboard-ux) | Todo | `ui:todo` | CEL-688 | Transcript, overlay, command picker, mock-terminal, and PTY UX |
| [CEL-690](https://linear.app/cellkinetica/issue/CEL-690/pz-sk8-add-deterministic-dots-to-tasks-import-subcommand) | Todo | `cli:todo-import` | CEL-688 | Explicit one-time `.dots/` import command |
| [CEL-691](https://linear.app/cellkinetica/issue/CEL-691/pz-integrate-verified-lanes-and-pass-ux-security-and-release-gate) | Todo | `release:gate` | CEL-689, CEL-690, and every live issue created by CEL-686 | Terminal integration, UX, security, review, and release gate |

The dependency order is:

```text
CEL-683 ─┬─> CEL-684 ─────────────┐
         └─> CEL-724 ─> CEL-685 ─┴─> CEL-686
                                      │
                                      v
CEL-687 ─> CEL-688 ─┬─> CEL-689 ─┐
                    └─> CEL-690 ─┴─> CEL-691
```

CEL-687 also requires CEL-684 and CEL-685 explicitly. CEL-691 must gain blocker
relations to every still-live follow-up created by CEL-686 before dispatch.

## Active workspace leases

- `default`: change `tpttzvkq` / `663c8f2f`, based on CEL-724 change
  `tlqsovny` / `41bcaede`; contention key `repo:control`; clean integration
  lane with no implementation edits.
- `.jj-ws/CEL-685-plan`: stable change ID `rlnylvrr`, based on CEL-724 change
  `tlqsovny` / `41bcaede`; contention key `docs:plan`; CEL-685 owns only
  `PLAN.md`. Its commit ID remains mutable until the working copy is integrated.

Registered historical workspace `cel-656-vibemon` is not an active lease. Do
not forget or delete it without a separate Linear issue and preservation check.

## Dispatch protocol

Every agent must execute this sequence:

1. Read its Linear issue, blockers, CEL-682, AGENTS.md, LESSONS.md, and the
   smallest relevant file windows.
2. Validate live Linear, GitHub, Jujutsu, and path state. Treat Tana, memory,
   branch names, and chat as search leads until corroborated.
3. Run `observation-stamp` before the first durable write when available. When
   unavailable, record host, UTC time, workspace path, change, parent, base,
   status summary, and touched-path digest in Linear.
4. Search Linear and open GitHub work for duplicate outcomes and overlapping
   paths.
5. Acquire exactly one contention key and post the workspace lease before
   editing.
6. Work only in `.jj-ws/<issue>-<slug>` from the verified dependency change.
7. Do not edit files owned by another active lease. Stop and request ownership
   transfer when an unowned file is required.
8. Run the issue's focused validation. Do not run the full suite in worker
   lanes.
9. Send the issue criteria, complete diff, full touched-file contents, and test
   results to a fresh verifier.
10. Require PASS for every criterion with file-and-line evidence, named tests,
    shortcut checks, and at least one residual risk.
11. On verifier FAIL, fix only in the owning workspace and re-verify.
12. Integrate verified changes in dependency order. A changed base or path
    digest invalidates prior verification.
13. Resolve rebase conflicts in a child change, verify the resolution, and
    squash it into the conflicted change only after full PASS.
14. Attach GitHub review/check evidence to Linear and write a concise,
    provenance-backed Tana summary after reading the target node and schema.
15. Mark Done only when Linear, GitHub, repository, and validation state agree.

## Agent-count policy

- One agent: execute the ready queue serially.
- Two to four agents: reserve one integration lane and run at most three
  disjoint worker or verification lanes.
- Five to eight agents: keep one integration lane; use additional capacity for
  independent verification and bounded research, not overlapping code edits.
- Nine or more agents: shard only across distinct ready contention keys. Extra
  agents verify files, tests, security, accessibility, and evidence.
- Agent count never changes dependency order, ownership, acceptance criteria,
  or completion semantics.

## Verification and test rules

- Use the configured Zig
  `/nix/store/rhhq7c94npl0z0zd0l3r2pkdphm2vwyp-zig-0.16.0-dev.3142+5ccfeb926/bin/zig`
  unless the repository policy changes through Linear.
- Use `ohsnap` for structs, multi-field values, serialized payloads, and screen
  output. Use scalar equality only for scalar primitives.
- Use `joelreymont/zcheck` for parser and state-machine properties, including a
  shrink-specific property for each new generator.
- Every bug fix must add or strengthen a behavior test.
- Every UX row requires both an in-memory mock-terminal test and a real PTY
  keyboard test using `runPtyInteractive` with wait-for-text synchronization.
- Do not add fixed sleeps or new `runPzPtySteps` callers.
- The integration lane runs
  `timeout 60 zig build test 2>&1 | tail -5` exactly once. No retries, loops, or
  filtered substitutes establish terminal confidence.
- Any new `catch {}`, `catch return null`, warning replacing error propagation,
  or `unreachable` is a verification failure unless the issue explicitly proves
  the behavior correct.
- Thread dispatch, file ownership, join, or cancellation changes require the
  repository TLA+ gate.
- Release work requires `.claude/skills/release/SKILL.md` and a CHANGELOG entry
  before tagging.

## Evidence classification

### Observed

- CEL-683, CEL-684, CEL-724, CEL-451, and CEL-656 are Done in Linear.
- The default integration lane and CEL-685 workspace are clean at lease time.
- The legacy tree and its patch remain recoverable through the preservation
  bookmark.
- The coverage document matches merged PR #19 exactly.
- The bounded main build and full test baseline pass.

### Inferred from observed evidence

- Replaying `.reclaimed-dirty-pz.patch` would duplicate or regress merged
  runtime-policy work, so it is preservation evidence only.
- CEL-689 and CEL-690 are the first implementation issues that can run in
  parallel after CEL-688 because their declared paths are disjoint.
- Additional agents before those lanes should verify or research rather than
  edit overlapping runtime surfaces.

### Decisions required later

- CEL-686 decides which historical PR caveats remain live; it must not create
  issues from stale wording without reproduction.
- CEL-691 must select a release version before editing CHANGELOG or invoking the
  release skill.
- Cleanup of `cel-656-vibemon`, the preservation bookmark, or other historical
  workspaces requires a separate preservation-aware Linear issue.
- Any expansion beyond the declared SK8 paths requires coordinator approval and
  an updated contention key before editing.

## Current ready queue

CEL-685 is the only active worker. After its independently verified change is
integrated, CEL-686 becomes the sole ready issue. No SK8 implementation lane is
ready yet.

[linear-project]: https://linear.app/cellkinetica/project/pz-unified-development-359378458cb3
[cel-682]: https://linear.app/cellkinetica/issue/CEL-682/control-pz-unified-execution-ledger-and-jj-workspace-dispatcher
[cel-668]: https://linear.app/cellkinetica/issue/CEL-668/control-three-repo-parallel-execution-ledger-preservation-gates-and
