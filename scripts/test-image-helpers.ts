// Regression test for the paragon.image helper (charts/paragon-templates).
// Renders the real _helpers.tpl through `helm template`.
//
//   cd scripts && pnpm test:images        (needs helm and Node >= 22.6)

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { after, describe, it } from "node:test";
import { fileURLToPath } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const helpers = join(repoRoot, "charts/paragon-templates/templates/_helpers.tpl");

const workDir = mkdtempSync(join(tmpdir(), "paragon-image-test-"));
after(() => rmSync(workDir, { recursive: true, force: true }));

mkdirSync(join(workDir, "templates"));
cpSync(helpers, join(workDir, "templates/_helpers.tpl"));
writeFileSync(join(workDir, "Chart.yaml"), "apiVersion: v2\nname: image-test\nversion: 0.1.0\n");
writeFileSync(
  join(workDir, "templates/image.yaml"),
  `image: {{ include "paragon.image" (dict "root" . "repository" .Values.call.repository "registry" (.Values.call.registry | default "") "defaultRegistry" (.Values.call.defaultRegistry | default "") "tag" "v1" "sha" (.Values.call.sha | default "")) }}\n`,
);

interface Case {
  name: string;
  call: Record<string, unknown>;
  global?: Record<string, unknown>;
  want: string;
}

const registry = "af.example.com/paragon";

// Mirrors how the charts call the helper for third-party images:
// bare repository + defaultRegistry (e.g. flipt, openobserve, configmap-reload).
const flipt = { repository: "flipt/flipt", defaultRegistry: "docker.flipt.io" };
const bare = { repository: "useparagon/zeus" };

const cases: Case[] = [
  { name: "default host is kept when nothing is set", call: flipt, want: "docker.flipt.io/flipt/flipt:v1" },
  { name: "bare repository stays bare when nothing is set", call: bare, want: "useparagon/zeus:v1" },
  { name: "global registry covers third-party default", call: flipt, global: { imageRegistry: registry }, want: `${registry}/flipt/flipt:v1` },
  { name: "global registry covers useparagon images", call: bare, global: { imageRegistry: registry }, want: `${registry}/useparagon/zeus:v1` },
  { name: "empty prefix strips useparagon/", call: bare, global: { imageRegistry: registry, imageRepositoryPrefix: "" }, want: `${registry}/zeus:v1` },
  { name: "prefix applies to third-party images", call: flipt, global: { imageRegistry: registry, imageRepositoryPrefix: "mirror" }, want: `${registry}/mirror/flipt/flipt:v1` },
  { name: "per-chart registry beats global registry", call: { ...flipt, registry: "flipt-af.example.com/remote" }, global: { imageRegistry: registry }, want: "flipt-af.example.com/remote/flipt/flipt:v1" },
  { name: "per-chart registry beats default host", call: { ...flipt, registry: "flipt-af.example.com/remote" }, want: "flipt-af.example.com/remote/flipt/flipt:v1" },
  { name: "fully qualified repository is an explicit pin", call: { repository: "mirror.corp.example/flipt/flipt", defaultRegistry: "docker.flipt.io" }, global: { imageRegistry: registry }, want: "mirror.corp.example/flipt/flipt:v1" },
  { name: "host:port repository is an explicit pin", call: { repository: "localhost:5000/foo" }, global: { imageRegistry: registry }, want: "localhost:5000/foo:v1" },
  { name: "trailing slash on global registry is trimmed", call: flipt, global: { imageRegistry: `${registry}/` }, want: `${registry}/flipt/flipt:v1` },
  { name: "trailing slash on per-chart registry is trimmed", call: { ...flipt, registry: "x.example.com/r/" }, want: "x.example.com/r/flipt/flipt:v1" },
  { name: "per-chart registry applies to useparagon images (migration jobs)", call: { ...bare, registry: "svc-af.example.com/svc" }, global: { imageRegistry: registry }, want: "svc-af.example.com/svc/useparagon/zeus:v1" },
  { name: "digest is appended", call: { ...flipt, sha: "sha256:abc" }, global: { imageRegistry: registry }, want: `${registry}/flipt/flipt:v1@sha256:abc` },
];

function render(testCase: Case): string {
  const valuesFile = join(workDir, "values.json");
  writeFileSync(valuesFile, JSON.stringify({ call: testCase.call, global: testCase.global ?? {} }));
  const output = execFileSync("helm", ["template", "t", workDir, "-f", valuesFile], { encoding: "utf8" });
  const match = output.match(/^image: (.+)$/m);
  assert.ok(match, `no image line in output:\n${output}`);
  return match[1].trim();
}

describe("paragon.image", () => {
  for (const testCase of cases) {
    it(testCase.name, () => {
      assert.equal(render(testCase), testCase.want);
    });
  }
});
