import { afterEach, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

const adapter = join(import.meta.dir, "provider-codex");
const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0))
    rmSync(root, { recursive: true, force: true });
});

function makeHarness() {
  const root = mkdtempSync(join(tmpdir(), "pz-provider-codex-"));
  const cwd = join(root, "outside-git");
  const bin = join(root, "bin");
  const argsPath = join(root, "args");
  const stdinPath = join(root, "stdin");
  roots.push(root);
  mkdirSync(cwd);
  mkdirSync(bin);
  const fakeCodex = join(bin, "codex");
  writeFileSync(
    fakeCodex,
    `#!/bin/sh
printf '%s\\n' "$@" > "$FAKE_CODEX_ARGS"
/bin/cat > "$FAKE_CODEX_STDIN"
if [ "\${FAKE_CODEX_EXIT:-0}" -ne 0 ]; then
  printf '%s\\n' "$FAKE_CODEX_STDERR" >&2
  exit "$FAKE_CODEX_EXIT"
fi
printf 'PZ_SUBSCRIPTION_OK\\n'
`,
  );
  chmodSync(fakeCodex, 0o755);
  return { root, cwd, bin, argsPath, stdinPath };
}

function runAdapter(
  harness: ReturnType<typeof makeHarness>,
  input: string,
  env: Record<string, string> = {},
) {
  return spawnSync(process.execPath, [adapter], {
    cwd: harness.cwd,
    env: {
      HOME: join(harness.root, "home"),
      PATH: harness.bin,
      FAKE_CODEX_ARGS: harness.argsPath,
      FAKE_CODEX_STDIN: harness.stdinPath,
      ...env,
    },
    input,
    encoding: "utf8",
  });
}

test("delegates to Codex CLI from a disposable non-git directory", () => {
  const harness = makeHarness();
  expect(existsSync(join(harness.cwd, ".git"))).toBe(false);

  const request = {
    model: "gpt-5.5",
    msgs: [
      {
        role: "system",
        parts: [{ type: "text", text: "Keep the boundary explicit." }],
      },
      { role: "user", parts: [{ type: "text", text: "PZ_SUBSCRIPTION_OK" }] },
    ],
    tools: [
      { name: "lookup", desc: "Read a fact", schema: '{"type":"object"}' },
    ],
  };
  const child = runAdapter(harness, JSON.stringify(request), {
    PZ_CODEX_REASONING_EFFORT: "high",
  });

  expect(child.status).toBe(0);
  expect(child.stderr).toBe("");
  expect(child.stdout).toBe("text:PZ_SUBSCRIPTION_OK\nstop:done\n");
  expect(
    readFileSync(harness.argsPath, "utf8").split("\n").filter(Boolean),
  ).toEqual([
    "exec",
    "--skip-git-repo-check",
    "-m",
    "gpt-5.5",
    "-c",
    'model_reasoning_effort="high"',
    "-",
  ]);
  expect(readFileSync(harness.stdinPath, "utf8")).toBe(
    `<system>\nKeep the boundary explicit.\n</system>\n\n<user>\nPZ_SUBSCRIPTION_OK\n</user>\n\n<available_pz_tools>\n- lookup: Read a fact\n  schema: {"type":"object"}\n</available_pz_tools>`,
  );
});

test("rejects invalid provider JSON without invoking Codex CLI", () => {
  const harness = makeHarness();
  const child = runAdapter(harness, "{not-json");

  expect(child.status).toBe(0);
  expect(child.stderr).toBe("");
  expect(child.stdout).toStartWith("err:invalid pz provider request JSON:");
  expect(child.stdout).toEndWith("\nstop:err\n");
  expect(child.stdout).not.toContain("text:");
  expect(existsSync(harness.argsPath)).toBe(false);
});

test("reports Codex CLI failure without falling back", () => {
  const harness = makeHarness();
  const child = runAdapter(harness, JSON.stringify({ msgs: [] }), {
    FAKE_CODEX_EXIT: "17",
    FAKE_CODEX_STDERR: "subscription session unavailable",
  });

  expect(child.status).toBe(0);
  expect(child.stderr).toBe("");
  expect(child.stdout).toBe("err:subscription session unavailable\nstop:err\n");
  expect(child.stdout).not.toContain("text:");
});

test("reports a missing Codex CLI without a platform-specific error match", () => {
  const harness = makeHarness();
  const emptyBin = join(harness.root, "empty-bin");
  mkdirSync(emptyBin);
  const child = runAdapter(harness, JSON.stringify({ msgs: [] }), {
    PATH: emptyBin,
  });
  const frames = child.stdout.trimEnd().split("\n");

  expect(child.status).toBe(0);
  expect(child.stderr).toBe("");
  expect(frames).toHaveLength(2);
  expect(frames[0]).toStartWith("err:");
  expect(frames[0].length).toBeGreaterThan("err:".length);
  expect(frames[1]).toBe("stop:err");
  expect(child.stdout).not.toContain("text:");
});
