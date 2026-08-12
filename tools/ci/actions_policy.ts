import { join } from "node:path";
import { readdirSync, readFileSync } from "node:fs";

type RecordValue = Record<string, unknown>;

export const requiredRunnerLabels = [
  "self-hosted",
  "linux",
  "x64",
  "zig016",
  "minerva",
] as const;

export const bootstrapBranch =
  "evgeniiotretiakov/cel-744-pz-cut-over-ci-and-release-to-reviewed-minerva-only-actions";

type ValidationMode = "final" | "bootstrap";

const workflowNames = ["ci.yml", "release.yml"] as const;
const pinnedAction = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+@[0-9a-f]{40}$/;

function asRecord(value: unknown): RecordValue | null {
  if (value === null || typeof value !== "object" || Array.isArray(value))
    return null;
  return value as RecordValue;
}

function stringArray(value: unknown): string[] | null {
  if (!Array.isArray(value) || value.some((item) => typeof item !== "string"))
    return null;
  return value as string[];
}

function sameStrings(actual: string[], expected: readonly string[]): boolean {
  return (
    actual.length === expected.length &&
    actual.every((item, index) => item === expected[index])
  );
}

function exactKeys(record: RecordValue, expected: readonly string[]): boolean {
  return sameStrings(Object.keys(record).sort(), [...expected].sort());
}

function containsSecretReference(value: unknown): boolean {
  if (typeof value === "string") return /\$\{\{\s*secrets\./.test(value);
  if (Array.isArray(value)) return value.some(containsSecretReference);
  const record = asRecord(value);
  return record ? Object.values(record).some(containsSecretReference) : false;
}

function validateBranchFilter(
  errors: string[],
  workflow: string,
  event: RecordValue,
  eventName: string,
  mode: ValidationMode,
): void {
  const config = asRecord(event[eventName]);
  const branches = stringArray(config?.branches);
  const expected = mode === "bootstrap" ? ["main", bootstrapBranch] : ["main"];
  if (!config || !branches || !sameStrings(branches, expected)) {
    errors.push(
      `${workflow}: ${eventName} branches must be exactly ${expected.join(", ")}`,
    );
  }
}

function validateSteps(
  errors: string[],
  workflow: string,
  jobName: string,
  job: RecordValue,
): void {
  const steps = job.steps;
  if (!Array.isArray(steps) || steps.length === 0) {
    errors.push(`${workflow}:${jobName}: steps must be a non-empty array`);
    return;
  }

  let setupBunCount = 0;

  for (const [index, value] of steps.entries()) {
    const step = asRecord(value);
    if (!step) {
      errors.push(
        `${workflow}:${jobName}: step ${index + 1} must be an object`,
      );
      continue;
    }

    if (typeof step.uses !== "string") continue;
    if (step.uses.startsWith("./")) continue;
    if (!pinnedAction.test(step.uses)) {
      errors.push(
        `${workflow}:${jobName}: ${step.uses} is not pinned to a full commit SHA`,
      );
    }

    if (step.uses.startsWith("actions/cache@")) {
      errors.push(`${workflow}:${jobName}: cache actions are forbidden`);
    }

    if (step.uses.startsWith("actions/checkout@")) {
      const withConfig = asRecord(step.with);
      if (withConfig?.["persist-credentials"] !== false) {
        errors.push(
          `${workflow}:${jobName}: checkout must set persist-credentials: false`,
        );
      }
    }

    if (step.uses.startsWith("mlugg/setup-zig@")) {
      const withConfig = asRecord(step.with);
      if (withConfig?.["use-cache"] !== false) {
        errors.push(
          `${workflow}:${jobName}: setup-zig must set use-cache: false`,
        );
      }
    }

    if (step.uses.startsWith("oven-sh/setup-bun@")) {
      setupBunCount += 1;
      const withConfig = asRecord(step.with);
      if (
        !withConfig ||
        !exactKeys(withConfig, ["bun-version"]) ||
        withConfig["bun-version"] !== "1.3.14"
      ) {
        errors.push(
          `${workflow}:${jobName}: setup-bun must pin bun-version: 1.3.14`,
        );
      }
    }
  }

  if (workflow === "ci.yml" && setupBunCount !== 1) {
    errors.push(
      `${workflow}:${jobName}: exactly one setup-bun step is required`,
    );
  }
}

function validateJob(
  errors: string[],
  workflow: string,
  jobName: string,
  value: unknown,
): void {
  const job = asRecord(value);
  if (!job) {
    errors.push(`${workflow}:${jobName}: job must be an object`);
    return;
  }

  if ("permissions" in job) {
    errors.push(`${workflow}:${jobName}: job-local permissions are forbidden`);
  }

  const labels = stringArray(job["runs-on"]);
  if (!labels || !sameStrings(labels, requiredRunnerLabels)) {
    errors.push(
      `${workflow}:${jobName}: runs-on must be exactly [${requiredRunnerLabels.join(", ")}]`,
    );
  }

  if (
    typeof job["timeout-minutes"] !== "number" ||
    job["timeout-minutes"] <= 0
  ) {
    errors.push(
      `${workflow}:${jobName}: timeout-minutes must be a positive number`,
    );
  }

  validateSteps(errors, workflow, jobName, job);
}

export function validateWorkflow(
  workflow: string,
  source: string,
  mode: ValidationMode = "final",
): string[] {
  const errors: string[] = [];
  let parsed: unknown;
  try {
    parsed = Bun.YAML.parse(source);
  } catch (error) {
    return [`${workflow}: invalid YAML: ${String(error)}`];
  }

  const document = asRecord(parsed);
  if (!document) return [`${workflow}: root must be an object`];

  if (containsSecretReference(document)) {
    errors.push(`${workflow}: secret references are forbidden`);
  }

  const concurrency = asRecord(document.concurrency);
  if (
    !concurrency ||
    typeof concurrency.group !== "string" ||
    typeof concurrency["cancel-in-progress"] !== "boolean"
  ) {
    errors.push(
      `${workflow}: concurrency requires group and cancel-in-progress`,
    );
  }

  const permissions = asRecord(document.permissions);
  const requiredPermission = workflow === "release.yml" ? "write" : "read";
  if (
    !permissions ||
    !exactKeys(permissions, ["contents"]) ||
    permissions.contents !== requiredPermission
  ) {
    errors.push(
      `${workflow}: permissions must be exactly contents: ${requiredPermission}`,
    );
  }

  const events = asRecord(document.on);
  if (!events) {
    errors.push(`${workflow}: on must be an event map`);
  } else if (workflow === "ci.yml") {
    if (!exactKeys(events, ["push", "workflow_dispatch"])) {
      errors.push(
        `${workflow}: events must be push and workflow_dispatch only`,
      );
    }
    validateBranchFilter(errors, workflow, events, "push", mode);
  } else if (workflow === "release.yml") {
    if (!exactKeys(events, ["push"]))
      errors.push(`${workflow}: release must be tag-push only`);
    const push = asRecord(events.push);
    const tags = stringArray(push?.tags);
    if (!push || !tags || !sameStrings(tags, ["v*"]) || "branches" in push) {
      errors.push(`${workflow}: release push must target only v* tags`);
    }
  } else {
    errors.push(`${workflow}: unexpected active workflow`);
  }

  const jobs = asRecord(document.jobs);
  const expectedJobs = workflow === "ci.yml" ? ["zig"] : ["release"];
  if (!jobs || !exactKeys(jobs, expectedJobs)) {
    errors.push(`${workflow}: jobs must be exactly ${expectedJobs.join(", ")}`);
  }

  if (jobs) {
    for (const [jobName, job] of Object.entries(jobs)) {
      validateJob(errors, workflow, jobName, job);
    }
  }

  return errors;
}

export function validateRepository(
  root: string,
  mode: ValidationMode = "final",
): string[] {
  const workflowDir = join(root, ".github", "workflows");
  const errors: string[] = [];
  let entries: string[] | null = null;

  try {
    entries = readdirSync(workflowDir).sort();
  } catch (error) {
    errors.push(`workflow inventory cannot be read: ${String(error)}`);
  }

  if (entries && !sameStrings(entries, workflowNames)) {
    errors.push(
      `workflow inventory must be exactly ${workflowNames.join(", ")}; found ${entries.join(", ")}`,
    );
  }

  for (const workflow of workflowNames) {
    const path = join(workflowDir, workflow);
    try {
      errors.push(
        ...validateWorkflow(workflow, readFileSync(path, "utf8"), mode),
      );
    } catch (error) {
      errors.push(`${workflow}: cannot be read: ${String(error)}`);
    }
  }

  return errors;
}

if (import.meta.main) {
  const root = join(import.meta.dir, "..", "..");
  const args = Bun.argv.slice(2);
  let mode: ValidationMode = "final";
  if (args.length === 1 && args[0] === "--bootstrap") {
    mode = "bootstrap";
  } else if (args.length > 0) {
    console.error(
      "actions policy: expected no arguments or exactly --bootstrap",
    );
    process.exit(2);
  }

  const errors = validateRepository(root, mode);
  if (errors.length > 0) {
    for (const error of errors) console.error(`actions policy: ${error}`);
    process.exit(1);
  }
  console.log("actions policy passed");
}
