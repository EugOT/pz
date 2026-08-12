import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import {
  bootstrapBranch,
  validateRepository,
  validateWorkflow,
} from "./actions_policy";

const root = join(import.meta.dir, "..", "..");
const ci = readFileSync(join(root, ".github", "workflows", "ci.yml"), "utf8");
const release = readFileSync(
  join(root, ".github", "workflows", "release.yml"),
  "utf8",
);
const finalFilter = "      - main\n";
const bootstrapFilter = `      - main\n      - ${bootstrapBranch}\n`;
const mode = ci.includes(bootstrapFilter) ? "bootstrap" : "final";
const finalCi =
  mode === "bootstrap" ? ci.replace(bootstrapFilter, finalFilter) : ci;

function expectViolation(source: string, needle: string): void {
  expect(validateWorkflow("ci.yml", source, mode).join("\n")).toContain(needle);
}

function mutate(source: string, from: string, to: string): string {
  const mutated = source.replace(from, to);
  if (mutated === source) {
    throw new Error(`mutation did not change source: ${JSON.stringify(from)}`);
  }
  return mutated;
}

describe("Actions policy", () => {
  test("accepts the repository workflow inventory", () => {
    expect(validateRepository(root, mode)).toEqual([]);
  });

  test("rejects a hosted runner fixture", () => {
    expectViolation(
      mutate(ci, "[self-hosted, linux, x64, zig016, minerva]", "ubuntu-latest"),
      "runs-on must be exactly",
    );
  });

  test("rejects an untrusted fork PR fixture", () => {
    expectViolation(
      mutate(ci, '"on":\n', '"on":\n  pull_request:\n'),
      "events must be push and workflow_dispatch only",
    );
  });

  test("rejects pull_request_target fixture", () => {
    expectViolation(
      mutate(ci, '"on":\n', '"on":\n  pull_request_target:\n'),
      "events must be push and workflow_dispatch only",
    );
  });

  test("rejects an unpinned action fixture", () => {
    expectViolation(
      mutate(
        ci,
        "actions/checkout@9c091bb21b7c1c1d1991bb908d89e4e9dddfe3e0",
        "actions/checkout@v7.0.0",
      ),
      "not pinned to a full commit SHA",
    );
  });

  test("rejects excessive CI permissions fixture", () => {
    expectViolation(
      mutate(ci, "contents: read", "contents: write"),
      "contents: read",
    );
  });

  test("rejects missing timeout fixture", () => {
    expectViolation(
      mutate(ci, "    timeout-minutes: 60\n", ""),
      "timeout-minutes",
    );
  });

  test("rejects a scheduled execution fixture", () => {
    expectViolation(
      mutate(
        ci,
        "  workflow_dispatch:\n",
        '  schedule:\n    - cron: "0 0 * * *"\n',
      ),
      "events must be push and workflow_dispatch only",
    );
  });

  test("rejects checkout credential persistence fixture", () => {
    expectViolation(
      mutate(ci, "persist-credentials: false", "persist-credentials: true"),
      "checkout must set persist-credentials: false",
    );
  });

  test("rejects a cache action fixture", () => {
    expectViolation(
      mutate(
        ci,
        "      - name: format\n",
        "      - uses: actions/cache@0000000000000000000000000000000000000000\n      - name: format\n",
      ),
      "cache actions are forbidden",
    );
  });

  test("rejects setup-zig cache writes fixture", () => {
    expectViolation(
      mutate(ci, "use-cache: false", "use-cache: true"),
      "setup-zig must set use-cache: false",
    );
  });

  test("rejects job-local permissions fixture", () => {
    expectViolation(
      mutate(
        ci,
        "    name: zig\n",
        "    name: zig\n    permissions:\n      contents: read\n      id-token: write\n",
      ),
      "job-local permissions are forbidden",
    );
  });

  test("rejects secret reference fixture", () => {
    expectViolation(
      mutate(
        ci,
        '          test "$(bun --version)" = 1.3.14\n',
        '          echo "${{ secrets.CEL744_PROBE }}"\n',
      ),
      "secret references are forbidden",
    );
  });

  test("requires pinned exact Bun setup fixture", () => {
    expectViolation(
      mutate(ci, "          bun-version: 1.3.14\n", ""),
      "setup-bun must pin bun-version: 1.3.14",
    );
  });

  test("accepts only the exact reviewed bootstrap branch in bootstrap mode", () => {
    const bootstrap = mutate(finalCi, finalFilter, bootstrapFilter);
    expect(validateWorkflow("ci.yml", bootstrap, "bootstrap")).toEqual([]);
    expect(validateWorkflow("ci.yml", bootstrap).join("\n")).toContain(
      "push branches must be exactly main",
    );
    expect(
      validateWorkflow(
        "ci.yml",
        mutate(bootstrap, bootstrapBranch, "unreviewed-branch"),
        "bootstrap",
      ).join("\n"),
    ).toContain(`push branches must be exactly main, ${bootstrapBranch}`);
  });

  test("returns filesystem failures as policy errors", () => {
    const empty = mkdtempSync(join(tmpdir(), "pz-actions-policy-"));
    try {
      expect(validateRepository(empty).join("\n")).toContain(
        "workflow inventory cannot be read",
      );
      expect(validateRepository(empty).join("\n")).toContain(
        "ci.yml: cannot be read",
      );
    } finally {
      rmSync(empty, { recursive: true, force: true });
    }
  });

  test("rejects malformed YAML fixture", () => {
    expect(validateWorkflow("ci.yml", '"on": [').join("\n")).toContain(
      "invalid YAML",
    );
  });

  test("rejects a multi-job release fixture", () => {
    const mutated = mutate(
      release,
      "jobs:\n  release:",
      "jobs:\n  hosted-build:\n    runs-on: ubuntu-latest\n    timeout-minutes: 5\n    steps:\n      - run: true\n  release:",
    );
    const violations = validateWorkflow("release.yml", mutated).join("\n");
    expect(violations).toContain("release.yml: jobs must be exactly release");
    expect(violations).toContain("runs-on must be exactly");
  });
});
