import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { readFileSync } from "node:fs";
import { validateRepository, validateWorkflow } from "./actions_policy";

const root = join(import.meta.dir, "..", "..");
const ci = readFileSync(join(root, ".github", "workflows", "ci.yml"), "utf8");
const release = readFileSync(
  join(root, ".github", "workflows", "release.yml"),
  "utf8",
);

function expectViolation(source: string, needle: string): void {
  expect(validateWorkflow("ci.yml", source).join("\n")).toContain(needle);
}

describe("Actions policy", () => {
  test("accepts the repository workflow inventory", () => {
    expect(validateRepository(root)).toEqual([]);
  });

  test("rejects a hosted runner fixture", () => {
    expectViolation(
      ci.replace("[self-hosted, linux, x64, zig016, minerva]", "ubuntu-latest"),
      "hosted runner label is forbidden",
    );
  });

  test("rejects an untrusted fork PR fixture", () => {
    expectViolation(
      ci.replace("on:\n", "on:\n  pull_request:\n"),
      "events must be push and workflow_dispatch only",
    );
  });

  test("rejects pull_request_target fixture", () => {
    expectViolation(
      ci.replace("on:\n", "on:\n  pull_request_target:\n"),
      "pull_request_target",
    );
  });

  test("rejects an unpinned action fixture", () => {
    expectViolation(
      ci.replace(
        "actions/checkout@9c091bb21b7c1c1d1991bb908d89e4e9dddfe3e0",
        "actions/checkout@v7.0.0",
      ),
      "not pinned to a full commit SHA",
    );
  });

  test("rejects excessive CI permissions fixture", () => {
    expectViolation(
      ci.replace("contents: read", "contents: write"),
      "contents: read",
    );
  });

  test("rejects missing timeout fixture", () => {
    expectViolation(
      ci.replace("    timeout-minutes: 60\n", ""),
      "timeout-minutes",
    );
  });

  test("rejects a multi-job release fixture", () => {
    const mutated = release.replace(
      "jobs:\n  release:",
      "jobs:\n  hosted-build:\n    runs-on: ubuntu-latest\n    timeout-minutes: 5\n    steps:\n      - run: true\n  release:",
    );
    const violations = validateWorkflow("release.yml", mutated).join("\n");
    expect(violations).toContain("release.yml: jobs must be exactly release");
    expect(violations).toContain("hosted runner label is forbidden");
  });
});
