# pz vs pi-mono — gap analysis & benchmark (2026-06-19)

Compared `pz` (Zig 0.16 CLI coding-agent, ~89k LOC) against `EugOT/pi-mono`
(`@earendil-works/pi-coding-agent` + `pi-ai` + `pi-tui` + `pi-agent-core`,
TypeScript, ~102k LOC). Static source comparison (6 dimensions, file:line
evidence) plus a live `--version` micro-benchmark on the same host.

## Verdict per dimension

| Dimension | Verdict | Note |
|---|---|---|
| Functionality | **pz BEHIND** | breadth: providers, slash-commands, extensions, RPC |
| Reliability | **pz BEHIND** | agent-loop retry/recovery, stream timeout, overflow→compact |
| Performance | **pz AHEAD** | static binary, arena, native event loop |
| Resilience | **pz AHEAD** | 2 critical: signal handling, SSE-stream cancellation |
| Security | **pz AHEAD** | 2 critical: sandbox-exec, env scrubbing; + policy/audit/TOCTOU |
| Memory | **pz AHEAD** | per-turn arena, bounded buffers, explicit free |

Net: pz wins 4/6 (perf, resilience, security, memory). Behind on functional
breadth and agent-loop reliability.

## Benchmark (`--version`, same host, macOS arm64)

| Metric | pz (Zig ReleaseFast) | pi (TS via bun, source) | pz advantage |
|---|---|---|---|
| startup (median) | ~50 ms | ~3270 ms | ~65× |
| startup (min) | ~20 ms | ~1390 ms | ~70× |
| peak RSS | 4.0 MB | 174 MB | ~43× |
| artifact | 10 MB static binary | 351 MB node_modules | self-contained |

Caveats: `/usr/bin/time -p` granularity is 10 ms so pz numbers are coarse
(true exec floor likely <20 ms). pi was run from TS source via `bun`
(re-transpiles per launch); a `bun build --compile` artifact would cut its
cold start, but the Node/bun runtime floor (~100–170 MB RSS, hundreds of ms)
is architectural — a static Zig binary wins startup+RSS by 1–2 orders of
magnitude regardless. pi's `ai` package would not fully build here
(`amazon-bedrock.ts` missing `@smithy/types` + implicit-any); the `agent`
package was built standalone to get pi to launch.

## Prioritized pz backlog (only pz-behind items; pz-ahead items = keep)

### HIGH — reliability (agent loop hardening) — biggest correctness wins
- Integrate `retry.zig` Policy into `loop.zig` run(): wrap `provider.startStream()`
  in exponential-backoff retry; classify `Err.retryable` vs fatal; emit retry events.
- Classify network errors for retryability at loop level (currently not done).
- Auto-compaction on context overflow: `types.isOverflowError()` → compact → retry
  (not fatal). Distinguish overflow from other fatal errors.
- Streaming timeout: add `timeout_ms` to SSE client; track `last_event_ms`;
  reconnect on stall (default ~90 s). Currently a hung stream hangs forever.
- Session write errors: stop silently emitting `session_write_err`; retry append
  ×3 w/ backoff, then in-memory fallback + warn (no silent data loss).

### HIGH — functionality (breadth)
- Multi-provider: only Anthropic+OpenAI native (pi has ~18 provider files / 40+
  providers / 260+ openrouter models). Add dynamic provider registration in
  `providers/models.zig`; add Google/Mistral/Bedrock/Azure.
- Slash-command system: absent. Add dispatcher + `/model /export /fork /tree
  /compact /reload …` to TUI input routing.
- Extensions/plugin system: none. Add lifecycle + registry (custom tools/commands).

### MEDIUM
- RPC mode (`modes/rpc.zig`), model registry per-model config, git session
  metadata, image/clipboard (note: `modes/tui/image.zig` partially exists — verify),
  resource loader (`~/.pz/{skills,prompts,context}`), session fork/tree commands.
- reliability: bash exit-code/timeout/signal detail, tool-auth-denied event,
  retry-after-transient test coverage, graceful truncation under OOM,
  SSE BadFrame/MissingStop → reconnect classification.

### LOW
- richer session entry metadata, HTML export, custom message types, per-model
  thinking levels, keybindings manager (skill exists — verify), package-manager
  tool, project-trust, diagnostics, theme auto dark/light.

## Keep (pz already ahead — do NOT regress)
- macOS sandbox-exec isolation; env-var credential scrubbing; TOCTOU/path-guard
  defenses; SSRF credential stripping in web tool; Ed25519 signed policy locks;
  HMAC-chained audit log; SIGCHLD + graceful shutdown; persistent audit spool
  with backoff reconnect; per-turn arena + bounded buffers; native kqueue/epoll
  event loop; differential TUI frame rendering.

## Recommended focus order
1. **Reliability HIGH** (loop retry, overflow→compact, stream timeout, session-write
   recovery) — these are correctness bugs an agent hits in real long sessions; cheap, high value.
2. **Functionality HIGH** (multi-provider, slash commands) — biggest perceived gap vs pi.
3. Extensions + RPC — platform reach.

> Verification note: gap analysis ran on worktree `e215004`. A few "absent"
> functionality items (image.zig, keybindings) may already exist partially —
> confirm before scheduling. Perf/resilience/security/memory verdicts are
> code-evidenced and solid.

## CodeRabbit backlog (pre-existing main code, found during MP1 review — not PR-scoped)
- `src/core/session/writer.zig:16-22` + `src/core/tools/write.zig:69-75`: duplicate `seekEnd` (lseek) — writer uses raw `unexpectedErrno`, write uses `shared.mapFsErr`. Extract shared helper (io_util.zig / fs_secure.zig) to avoid drift. [trivial]
- `src/core/event_loop.zig:101-132`: [major potential_issue] — re-review when touching event loop.
- `src/core/time.zig:3-19`: [trivial nitpick].
