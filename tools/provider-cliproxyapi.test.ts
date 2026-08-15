import { expect, test } from "bun:test";

import { buildBody, parseSseData } from "./provider-cliproxyapi";

test("buildBody rejects malformed tool schema JSON", () => {
  expect(() =>
    buildBody({
      tools: [{ name: "read", desc: "Read a file", schema: "{" }],
    }),
  ).toThrow("invalid tool schema");
});

test("adapter rejects malformed schema before credential lookup", async () => {
  const script = new URL("./provider-cliproxyapi", import.meta.url).pathname;
  const proc = Bun.spawn([process.execPath, script], {
    env: { PATH: "/usr/bin:/bin" },
    stdin: new TextEncoder().encode(
      JSON.stringify({ tools: [{ name: "read", schema: "{" }] }),
    ),
    stdout: "pipe",
    stderr: "pipe",
  });

  const stdout = await new Response(proc.stdout).text();
  expect(await proc.exited).toBe(0);
  expect(stdout).toContain('err:invalid tool schema for "read"');
  expect(stdout).toContain("stop:err");
  expect(stdout).not.toContain("token helper");
});

test.each(["null", "[]", "false"])(
  "buildBody rejects non-object tool schema %s",
  (schema) => {
    expect(() => buildBody({ tools: [{ name: "read", schema }] })).toThrow(
      "expected a JSON object",
    );
  },
);

test("buildBody constrains an omitted tool schema", () => {
  const body = buildBody({ tools: [{ name: "read" }] });
  expect(body.tools?.[0]?.parameters).toEqual({
    type: "object",
    properties: {},
  });
});

test("parseSseData rejects malformed gateway event JSON", () => {
  expect(() => parseSseData('{"type":')).toThrow("invalid gateway SSE JSON");
});

test("parseSseData returns a valid gateway event", () => {
  expect(parseSseData('{"type":"response.completed"}')).toEqual({
    type: "response.completed",
  });
});
