import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { parse } from "yaml";

const workflow = (name) => parse(readFileSync(`.github/workflows/${name}.yml`, "utf8"));
const resolvedStructureBase = "${{ steps.structure-base.outputs.sha }}";
const devStructureBase = "${{ needs.changes.outputs.structure_base }}";
const stepRunning = (steps, command) => {
  const matches = steps.filter((step) => step.run?.split("\n").some((line) => line.trim() === command));
  assert.equal(matches.length, 1, command);
  const [step] = matches;
  return step;
};

test("步骤定位只匹配独立执行的命令行", () => {
  const command = "cargo clippy --locked --workspace --all-targets --all-features -- -D warnings";
  for (const run of [`# ${command}`, `echo '${command}'`, `printf '%s' '${command}'`]) {
    assert.throws(() => stepRunning([{ run }], command), { code: "ERR_ASSERTION" });
  }
  const step = { run: `cargo fmt --all -- --check\n  ${command}\n` };
  assert.equal(stepRunning([step], command), step);
});

test("分发允许复用验收时跳过间接 verify，但要求所有直接依赖成功", () => {
  const job = workflow("release").jobs.distribute;
  const expression = job.if.slice(3, -2).replaceAll("needs.*.result", "Object.values(needs).map(job => job.result)");
  const evaluate = new Function("needs", "cancelled", "contains", `return ${expression}`);
  const needs = Object.fromEntries(job.needs.map(name => [name, { result: "success" }]));
  needs.verify = { result: "skipped" };
  const check = (cancelled = false) => evaluate(needs, () => cancelled, (values, value) => values.includes(value));
  assert.equal(check(), true);
  assert.equal(check(true), false);
  for (const name of job.needs) {
    for (const result of ["failure", "cancelled", "skipped"]) {
      needs[name].result = result;
      assert.equal(check(), false, `${name}: ${result}`);
    }
    needs[name].result = "success";
  }
});
test("Release 由手动构建生成草稿，发布草稿不会再次触发构建", () => {
  const release = workflow("release");
  assert.deepEqual(Object.keys(release.on), ["workflow_dispatch"]);
  for (const platform of ["android", "linux", "windows", "macos", "ios", "ohos"]) {
    assert.ok(release.jobs.distribute.needs.includes(platform));
  }
  // 留空 Tag 与显式 Tag 解析为同一版本，分组不能随输入形式变化，否则两次运行会并行写入同一草稿和 R2 路径。
  assert.equal(release.concurrency.group, "release");
  assert.equal(release.concurrency["cancel-in-progress"], false);
});
test("开发提交不会直接触发完整验收和原生工作流", () => {
  const full = workflow("ci");
  assert.deepEqual(full.on.pull_request.branches, ["main"]);
  assert.equal(full.on.push, undefined);
  const native = workflow("flutter-platforms");
  assert.equal(native.on.push, undefined);
  assert.equal(native.on.pull_request, undefined);
  assert.ok(Object.hasOwn(native.on, "workflow_call"));
});

test("原生工作流合并连续 dev 推送的并发组并隔离其他入口", () => {
  const { group, "cancel-in-progress": cancelInProgress } = workflow("flutter-platforms").concurrency;
  assert.equal(cancelInProgress, true);
  const evaluate = (expression, github) => new Function("github", `return ${expression}`)(github);
  const groupFor = (github) => group.replace(/\$\{\{(.+?)\}\}/g, (_, expression) => evaluate(expression, github));
  const dev = { workflow: workflow("dev").name, event_name: "push", ref: "refs/heads/dev", run_id: "1" };
  const main = { workflow: workflow("ci").name, event_name: "pull_request", ref: "refs/pull/8/merge", run_id: "3" };
  const manual = { ...dev, event_name: "workflow_dispatch", run_id: "4" };
  const release = { ...manual, workflow: workflow("release").name, ref: "refs/heads/main", run_id: "5" };
  assert.equal(groupFor(dev), groupFor({ ...dev, run_id: "2" }));
  assert.equal(groupFor(main), groupFor({ ...main, run_id: "6" }));
  assert.equal(new Set([dev, main, manual, release].map(groupFor)).size, 4);
});

test("dev 的每次推送独立运行，同一个 PR 取消旧运行", () => {
  const { group, "cancel-in-progress": cancelInProgress } = workflow("dev").concurrency;
  const evaluate = (expression, github) => new Function("github", `return ${expression}`)(github);
  const groupFor = (github) => group.replace(/\$\{\{(.+?)\}\}/g, (_, expression) => evaluate(expression, github));
  const cancels = (github) => typeof cancelInProgress === "boolean"
    ? cancelInProgress
    : evaluate(cancelInProgress.slice(3, -2), github);
  const pushes = ["1", "2", "3"].map((run_id) => ({ event_name: "push", ref: "refs/heads/dev", run_id }));
  for (const push of pushes) assert.equal(cancels(push), false);
  assert.equal(new Set(pushes.map(groupFor)).size, pushes.length);
  const pr = { event_name: "pull_request", ref: "refs/pull/8/merge", run_id: "4" };
  assert.equal(cancels(pr), true);
  assert.equal(groupFor(pr), groupFor({ ...pr, run_id: "5" }));
  assert.notEqual(groupFor(pr), groupFor({ ...pr, ref: "refs/pull/9/merge", run_id: "6" }));
  const manual = { ...pushes[0], event_name: "workflow_dispatch", run_id: "7" };
  assert.equal(cancels(manual), false);
  assert.ok(!pushes.map(groupFor).includes(groupFor(manual)));
});
test("Linux Vault 依赖覆盖开发与完整验收的 Rust 作业，夜间复用同一工作流", () => {
  const toolchain = parse(readFileSync(".github/actions/toolchain/action.yml", "utf8"));
  assert.equal(toolchain.inputs.linux_vault.default, "false");
  const install = toolchain.runs.steps.find(step => step.run?.includes("libsecret-1-dev"));
  assert.equal(install.if, "runner.os == 'Linux' && inputs.linux_vault == 'true'");
  assert.match(install.run, /sudo apt-get update --error-on=any && sudo apt-get install -y/);
  for (const pkg of ["libsecret-1-dev", "libglib2.0-dev", "pkg-config", "g++"]) {
    assert.ok(install.run.split(/\s+/).includes(pkg), pkg);
  }
  for (const [name, jobs] of [["dev", ["rust"]], ["ci", ["rust-checks", "rust-builds", "rust-tests"]]]) {
    for (const job of jobs) {
      const { steps } = workflow(name).jobs[job];
      const setup = steps.findIndex(step => step.uses === "./.github/actions/toolchain");
      assert.equal(steps[setup].with?.linux_vault, true, job);
      assert.ok(setup < steps.findIndex(step => step.run?.includes("cargo ")), job);
      assert.ok(!steps.some(step => step.uses === "./.github/actions/flutter"), job);
    }
  }
  assert.match(workflow("dev-nightly").jobs.verify.uses, /workflows\/ci\.yml@dev$/);
  const codegen = workflow("frb-codegen").jobs.codegen.steps;
  assert.equal(codegen.find(step => step.uses === "./.github/actions/toolchain").with.linux_vault, true);
});

test("桌面宿主单独检查默认 feature，生产构建保留已有宿主", () => {
  const contract = readFileSync("scripts/tests/facade-test-contract.sh", "utf8").split("\n");
  for (const args of ["ubaa-vault --lib", "ubaa-runtime --lib", "ubaa-cli --lib --bins",
    "ubaa-ai --lib", "ubaa-command --lib", "ubaa-core-live --bins", "ubaa_flutter_bridge --lib"]) {
    assert.ok(contract.includes(`cargo check --locked -p ${args}`), args);
  }
  const { steps } = workflow("ci").jobs["rust-builds"];
  stepRunning(steps, "cargo build --locked -p ubaa-core-live -p ubaa_flutter_bridge");
  stepRunning(steps, "cargo build --locked -p ubaa-runtime -p ubaa-cli");
});

test("dev Rust 执行 Clippy、Core 合同及其余工作区测试", () => {
  const { steps } = workflow("dev").jobs.rust;
  assert.equal(steps.find((step) => step.uses === "./.github/actions/rust_cache").with.kind, "tests");
  for (const command of [
    "cargo fmt --all -- --check",
    "cargo clippy --locked --workspace --all-targets --all-features -- -D warnings",
    "just structure-rust-check",
    "just core-test-contract",
    "cargo test --locked --workspace --exclude ubaa-core",
  ]) stepRunning(steps, command);
});
test("Rust CI 用比较基线运行 Clippy 结构守卫", () => {
  for (const [workflowName, jobName, baseline] of [
    ["dev", "rust", devStructureBase],
    ["ci", "rust-checks", resolvedStructureBase],
  ]) {
    const { steps } = workflow(workflowName).jobs[jobName];
    const checkout = steps.find(step => step.uses?.startsWith("actions/checkout@"));
    const guard = steps.find(step => step.run?.split("\n").includes("just structure-rust-check"));
    assert.equal(checkout.with?.["fetch-depth"], 0, workflowName);
    assert.equal(guard?.env?.UBAA_STRUCTURE_BASE, baseline, workflowName);
  }
});
test("dev Flutter 在静态分析后把选中的包传给非 golden 测试入口", () => {
  const { changes, flutter } = workflow("dev").jobs;
  assert.equal(flutter["runs-on"], "ubuntu-latest");
  assert.equal(flutter.needs, "changes");
  assert.equal(changes.outputs.flutter_packages, "${{ steps.paths.outputs.flutter_packages }}");
  const analyze = stepRunning(flutter.steps, "bash scripts/check/flutter-workspace.sh analyze");
  const check = stepRunning(flutter.steps, "just structure-dart-check");
  const tests = stepRunning(flutter.steps, 'bash scripts/check/flutter-workspace.sh test-non-golden "$FLUTTER_PACKAGES"');
  assert.ok(flutter.steps.indexOf(analyze) < flutter.steps.indexOf(check));
  assert.ok(flutter.steps.indexOf(check) < flutter.steps.indexOf(tests));
  assert.equal(tests.env.FLUTTER_PACKAGES, "${{ needs.changes.outputs.flutter_packages }}");
});
test("开发和完整验收在官方 Dart 工具链下运行 Cargokit 回归", () => {
  const { changes, flutter } = workflow("dev").jobs;
  const full = workflow("ci").jobs["flutter-analysis"];
  const development = stepRunning(flutter.steps, "just cargokit-test");
  assert.equal(changes.outputs.cargokit, "${{ steps.paths.outputs.cargokit }}");
  assert.equal(development.if, "needs.changes.outputs.cargokit == 'true'");
  for (const { steps } of [flutter, full]) {
    const sdk = steps.find(step => step.uses === "./.github/actions/flutter");
    assert.ok(sdk);
    assert.ok(steps.indexOf(stepRunning(steps, "just cargokit-test")) > steps.indexOf(sdk));
  }
});
test("Flutter 在根依赖解析后运行 Dart AST 守卫并传递比较基线", () => {
  for (const [workflowName, jobName, baseline] of [
    ["dev", "flutter", devStructureBase],
    ["ci", "flutter-analysis", resolvedStructureBase],
  ]) {
    const { steps } = workflow(workflowName).jobs[jobName];
    const analyze = stepRunning(steps, "bash scripts/check/flutter-workspace.sh analyze");
    const guard = stepRunning(steps, "just structure-dart-check");
    assert.ok(steps.indexOf(guard) > steps.indexOf(analyze), workflowName);
    assert.equal(guard.env?.UBAA_STRUCTURE_BASE, baseline, workflowName);
    assert.equal(steps.find(step => step.uses?.startsWith("actions/checkout@")).with?.["fetch-depth"], 0);
  }
});
test("dev 夜间定时或手动运行，以只读权限复用 dev 的完整验收", () => {
  const nightly = workflow("dev-nightly");
  assert.deepEqual(Object.keys(nightly.on).sort(), ["schedule", "workflow_dispatch"]);
  assert.equal(nightly.on.schedule.length, 1);
  assert.match(nightly.on.schedule[0].cron, /^\d+ \d+ \* \* \*$/);
  assert.deepEqual(nightly.permissions, { contents: "read", actions: "read" });
  assert.doesNotMatch(JSON.stringify(nightly), /\bsecrets\b/);
  assert.deepEqual(Object.keys(nightly.jobs).sort(), ["prepare", "verify"]);
  const checkout = nightly.jobs.prepare.steps.find((step) => step.uses?.startsWith("actions/checkout@"));
  assert.equal(checkout.with.ref, "refs/heads/dev");
  assert.equal(checkout.with["persist-credentials"], false);
  const verify = nightly.jobs.verify;
  assert.equal(verify.needs, "prepare");
  assert.equal(verify.if, "needs.prepare.outputs.accepted == 'false'");
  assert.equal(verify.uses, "BUAASubnet/UBAA/.github/workflows/ci.yml@dev");
  assert.deepEqual(verify.with, { checkout_ref: "${{ needs.prepare.outputs.sha }}", local_macos: false });
});
test("夜间候选传给完整验收及原生子流程，现有调用默认检出保持不变", () => {
  const full = workflow("ci");
  const native = workflow("flutter-platforms");
  for (const caller of [full, native]) {
    assert.equal(caller.on.workflow_call.inputs.checkout_ref.default, "");
    for (const job of Object.values(caller.jobs)) {
      for (const step of job.steps ?? []) {
        if (step.uses?.startsWith("actions/checkout@")) {
          assert.equal(step.with.ref, "${{ inputs.checkout_ref }}");
        }
      }
    }
  }
  assert.equal(full.jobs.native.with.checkout_ref, "${{ inputs.checkout_ref }}");
  assert.equal(workflow("release").jobs.verify.with.checkout_ref, undefined);
  const plan = full.jobs.plan.steps.find((step) => step.id === "plan");
  const sha = "a".repeat(40);
  for (const [checkoutRef, workflowSha, status] of [["", undefined, 0], [sha, sha, 0], [sha, "b".repeat(40), 1]]) {
    const result = spawnSync("bash", ["-euo", "pipefail", "-c", plan.run], {
      env: { ...process.env, BASE_SHA: "", CHECKOUT_REF: checkoutRef,
        WORKFLOW_JOB: JSON.stringify({ workflow_sha: workflowSha }), GITHUB_OUTPUT: "/dev/null" },
      encoding: "utf8",
    });
    assert.equal(result.status, status, result.stderr);
  }
});
test("商店上传只等待对应平台构建，失败或取消时不上传", () => {
  const release = workflow("release");
  for (const [store, platform] of [["app-store", "ios"], ["appgallery", "ohos"]]) {
    const job = release.jobs[store];
    assert.deepEqual(new Set(job.needs), new Set(["metadata", platform]));
    const condition = new Function("needs", "cancelled", `return ${job.if.slice(3, -2)}`);
    for (const result of ["success", "failure", "cancelled", "skipped"]) {
      const needs = { metadata: { result: "success" }, [platform]: { result } };
      assert.equal(condition(needs, () => false), result === "success");
      assert.equal(condition(needs, () => true), false);
    }
  }
});
test("main 必需检查拒绝失败、取消和被跳过的验收", () => {
  const full = workflow("ci");
  const required = full.jobs["main-required"];
  assert.ok(required);
  assert.deepEqual([...required.needs].sort(), Object.keys(full.jobs).filter((key) => key !== "main-required").sort());
  for (const result of ["success", "failure", "cancelled", "skipped"]) {
    const needs = Object.fromEntries(required.needs.map((key) => [key, { result: "success" }]));
    needs[required.needs[0]].result = result;
    const execution = spawnSync("bash", ["-euo", "pipefail", "-c", stepRunning(required.steps, "python3 scripts/check/ci/plan.py gate").run], {
      env: { ...process.env, NEEDS: JSON.stringify(needs), CODEGEN_REQUIRED: "true" }, encoding: "utf8",
    });
    assert.equal(execution.status, result === "success" ? 0 : 1, execution.stderr);
  }
});
test("Android 并行作业覆盖三个 ABI 且产物名称互不覆盖", () => {
  const native = workflow("flutter-platforms");
  const job = native.jobs["native-debug"];
  stepRunning(native.jobs.plan.steps, "python3 scripts/check/ci/changes.py native-matrix");
  const selected = spawnSync("python3", ["scripts/check/ci/changes.py", "native-matrix"], {
    env: { ...process.env, BUILD_TARGETS: '["android-apk"]', GITHUB_OUTPUT: "" }, encoding: "utf8",
  });
  assert.equal(selected.status, 0, selected.stderr);
  assert.equal(job.strategy.matrix, "${{ fromJSON(needs.plan.outputs.matrix) }}");
  const android = JSON.parse(selected.stdout).include;
  assert.ok(android.every((entry) => entry.platform === "android-apk"));
  assert.deepEqual(android.map(({ abi, android_target }) => [abi, android_target]).sort(), [
    ["arm64-v8a", "android-arm64"], ["armeabi-v7a", "android-arm"], ["x86_64", "android-x64"],
  ].sort());
  assert.equal(new Set(android.map((entry) => entry.artifact_id)).size, 3);
  assert.equal(job.strategy["fail-fast"], false);
});

test("dev 按选定目标复用原生作业及 FRB 漂移检查", () => {
  const { native, codegen, changes } = workflow("dev").jobs;
  assert.equal(changes.outputs.build_targets, "${{ steps.paths.outputs.build_targets }}");
  assert.equal(changes.outputs.codegen, "${{ steps.paths.outputs.codegen }}");
  assert.equal(native.uses, "./.github/workflows/flutter-platforms.yml");
  assert.equal(native.needs, "changes");
  assert.equal(native.if, "needs.changes.outputs.build_targets != '[]'");
  assert.equal(native.with.build_targets, "${{ needs.changes.outputs.build_targets }}");
  assert.equal(codegen.needs, "changes");
  assert.equal(codegen.if, "needs.changes.outputs.codegen == 'true'");
  assert.equal(codegen.uses, workflow("ci").jobs.codegen.uses);
  assert.equal(workflow("ci").jobs.codegen.with.checkout_ref, "${{ inputs.checkout_ref }}");
  stepRunning(workflow("frb-codegen").jobs.codegen.steps, "just flutter-codegen-check");

  const jobs = workflow("flutter-platforms").jobs;
  assert.equal(jobs["native-ohos"].if, "needs.plan.outputs.ohos == 'true'");
  stepRunning(jobs["native-ohos"].steps, "just ohos-check mode=debug");
  const desktop = stepRunning(jobs["native-debug"].steps,
    'python3 scripts/tests/platform/desktop_command.py "$PLATFORM" "$ARTIFACT"');
  assert.equal(desktop.env.PLATFORM, "${{ matrix.platform }}");
  assert.equal(desktop.env.ARTIFACT, "${{ matrix.artifact }}");
});

test("Gradle 依赖缓存只用于非 Release 的 Android 验收", () => {
  const { steps } = workflow("flutter-platforms").jobs["native-debug"];
  const cache = steps.find((step) => step.with?.path === "~/.gradle/caches/modules-2");
  const wrapper = steps.find((step) => step.with?.path === "~/.gradle/wrapper");
  assert.ok(cache);
  assert.equal(cache.uses, wrapper.uses);
  assert.equal(cache.env.TAR_OPTIONS, "--exclude=*.lock --exclude=gc.properties");
  assert.ok(cache.with.key.startsWith(cache.with["restore-keys"].trim()));
  assert.match(cache.with["restore-keys"], /runner\.os.*gradle-wrapper\.properties/);
  for (const file of ["apps/ubaa_flutter/android/**/*.gradle.kts", "pubspec.lock", "scripts/tools/versions.env"]) {
    assert.ok(cache.with.key.includes(`'${file}'`), file);
  }
  assert.equal(workflow("release").jobs.verify.uses, "./.github/workflows/ci.yml");
  assert.equal(workflow("ci").jobs.native.uses, "./.github/workflows/flutter-platforms.yml");
  const evaluate = new Function("matrix", "github", `return ${cache.if}`);
  const enabled = (platform, name) => evaluate({ platform }, { workflow: workflow(name).name, ref: "refs/heads/main" });
  assert.equal(enabled("android-apk", "dev-nightly"), true);
  assert.equal(enabled("android-apk", "release"), false);
  assert.equal(enabled("linux", "ci"), false);
});

test("Android 只重试 Gradle 下载失败并保留最后一次构建退出码", () => {
  const { steps } = workflow("flutter-platforms").jobs["native-debug"];
  const build = stepRunning(steps, 'just flutter-build "platform=$PLATFORM" mode=debug');
  const networkError = "Gradle threw an error while downloading artifacts from the network.";
  const pluginError = "Plugin Repositories (could not resolve plugin artifact 'org.jetbrains.kotlin.android:org.jetbrains.kotlin.android.gradle.plugin:2.4.21')";
  const rateLimit = "Received status code 429 from server: Too Many Requests";
  const cases = [
    { results: ["0|成功"], waits: [], exitCode: 0 },
    { results: [`1|${networkError}`, `2|${pluginError}`, "0|成功"], waits: [60, 120], exitCode: 0 },
    { results: [`1|${networkError}`, `2|${rateLimit}`, "0|成功"], waits: [60, 120], exitCode: 0 },
    { results: [`1|${rateLimit}`, `1|${rateLimit}`, `37|${rateLimit}`], waits: [60, 120], exitCode: 37 },
    { results: ["23|编译失败"], waits: [], exitCode: 23 },
    { results: [`1|${rateLimit}`, "23|编译失败 status code 4290"], waits: [60], exitCode: 23 },
    { platform: "linux", results: [`23|${rateLimit}`], waits: [], exitCode: 23 },
  ];
  for (const { platform = "android-apk", results, waits, exitCode } of cases) {
    const execution = spawnSync("bash", ["-eo", "pipefail", "-c", `
      just() {
        IFS='|' read -r exit_code output || return 99
        printf '构建 %s\\n' "$*"
        printf '%s\\n' "$output" >&2
        return "$exit_code"
      }
      sleep() { printf '等待 %s\\n' "$1"; }
      ${build.run.replaceAll("${{ matrix.platform }}", platform)}
    `], { env: { ...process.env, PLATFORM: platform }, input: `${results.join("\n")}\n`, encoding: "utf8" });
    const output = execution.stdout + execution.stderr;
    assert.equal(execution.status, exitCode, output);
    assert.deepEqual([...output.matchAll(/^等待 (\d+)$/gm)].map((match) => Number(match[1])), waits, output);
    const command = `构建 flutter-build platform=${platform} mode=debug`;
    assert.deepEqual(output.split("\n").filter((line) => line.startsWith("构建 ")), results.map(() => command), output);
    for (const result of results) assert.ok(output.includes(result.split("|")[1]), output);
  }
});

const runnerFor = (job, local, os, event = "workflow_dispatch", ref = "refs/heads/main") => {
  const evaluate = new Function("inputs", "matrix", "github", `return ${job["runs-on"].slice(3, -2)}`);
  return evaluate({ local_macos: local }, { os }, { event_name: event, ref, workflow: "Release 构建与草稿" });
};
test("本机 Release 路由覆盖 Apple 构建与验收，普通 CI 保留托管 runner", () => {
  const release = workflow("release");
  assert.equal(release.on.workflow_dispatch.inputs.local_macos.default, false);
  assert.equal(release.jobs.verify.with.local_macos, "${{ inputs.local_macos }}");
  for (const [name, hosted] of [["macos", "macos-26-intel"], ["ios", "xcode-27"], ["app-store", "xcode-27"], ["store-access", "macos-26"]]) {
    assert.equal(runnerFor(release.jobs[name], true, hosted), "ubaa-release-macos");
    assert.equal(runnerFor(release.jobs[name], false, hosted), hosted);
  }
  const ci = workflow("ci");
  const native = workflow("flutter-platforms");
  assert.equal(ci.jobs.native.with.local_macos, "${{ inputs.local_macos || false }}");
  for (const job of [ci.jobs["rust-checks"], ci.jobs["rust-builds"], ci.jobs["rust-tests"], ci.jobs["flutter-tests"], native.jobs["native-debug"]]) {
    for (const os of ["macos-26", "xcode-27", "ubuntu-24.04", "windows-2025"]) {
      const apple = os === "macos-26" || os === "xcode-27";
      assert.equal(runnerFor(job, true, os), apple ? "ubaa-release-macos" : os);
      assert.equal(runnerFor(job, false, os), os);
      assert.equal(runnerFor(job, true, os, "pull_request", "refs/pull/1/merge"), os);
    }
  }
});

test("HarmonyOS 商店产物与公开安装包分别上传", () => {
  const uploads = workflow("release").jobs.ohos.steps.filter((step) => step.uses?.startsWith("actions/upload-artifact@"));
  assert.deepEqual(uploads.filter((step) => step.with.name.startsWith("public-")).map((step) => step.with.path), ["dist/release/public/*"]);
  assert.equal(uploads.find((step) => step.with.name === "store-harmonyos").with.path, "dist/release/store/*.app");
  const recovery = workflow("release-distribute");
  assert.deepEqual(Object.keys(recovery.on), ["workflow_dispatch"]);
  assert.equal(recovery.concurrency.group, workflow("release").jobs.distribute.concurrency.group);
  const job = recovery.jobs.distribute;
  assert.equal(job.environment, "release-production");
  const download = job.steps.find((step) => step.uses?.startsWith("actions/download-artifact@"));
  assert.equal(download.with["run-id"], "${{ inputs.source_run }}");
  assert.equal(download.with.path, "dist/release/public");
});

test("Flutter 原生调试产物先收集到 dist 再上传", () => {
  const jobs = workflow("flutter-platforms").jobs;
  const native = jobs["native-debug"];
  const collect = native.steps.find((step) => step.id === "debug-artifact");
  assert.equal(collect.shell, "bash");
  assert.equal(collect.env.ARTIFACT_DIR, "${{ matrix.artifact_id || matrix.platform }}");
  assert.match(collect.run, /dist\/flutter_debug\/\$ARTIFACT_DIR/);
  const upload = native.steps.find((step) => step.with?.name === "ubaa-${{ matrix.artifact_id || matrix.platform }}-debug-${{ github.run_id }}");
  assert.equal(upload.with.path, "${{ steps.debug-artifact.outputs.path }}");
  const ohos = jobs["native-ohos"];
  stepRunning(ohos.steps, "cp apps/ubaa_ohos/build/ohos/hap/*.hap dist/flutter_debug/ohos/");
  assert.equal(ohos.steps.find((step) => step.uses?.startsWith("actions/upload-artifact@")).with.path, "dist/flutter_debug/ohos/*.hap");
});

test("发布作业始终清理 runner 临时签名和商店密钥", () => {
  const { jobs } = workflow("release");
  for (const name of ["android", "ohos", "app-store", "store-access"]) {
    const { steps } = jobs[name];
    const cleanup = steps.find((step) => /\$\{RUNNER_TEMP:\?\}\/ubaa_(release_signing|store_api)/.test(step.run));
    assert.ok(cleanup);
    assert.equal(cleanup.if, "${{ always() }}");
    assert.equal(steps.at(-1), cleanup);
  }
  for (const name of ["ios", "macos"]) {
    const { steps } = jobs[name];
    const cleanup = stepRunning(steps, "python3 scripts/release/platforms/apple_signing.py cleanup");
    assert.equal(cleanup.if, "${{ always() }}");
    assert.equal(steps.at(-1), cleanup);
  }
});

test("脚本结构额度使用对应工作流的比较基线", () => {
  for (const [name, reference] of [
    ["dev", devStructureBase],
    ["ci", resolvedStructureBase],
  ]) {
    const { steps } = workflow(name).jobs.scripts;
    const checkout = steps.find(step => step.uses?.startsWith("actions/checkout@"));
    const check = steps.find(step => step.run?.split("\n").includes("just script-check"));
    assert.equal(checkout.with?.["fetch-depth"], 0, name);
    assert.equal(check.env?.UBAA_STRUCTURE_BASE, reference, name);
  }
});

test("dev 结构门禁集中解析 PR、推送和手动检查的比较基线", (t) => {
  const { jobs } = workflow("dev");
  const { changes } = jobs;
  const resolver = changes.steps.find(step => step.id === "structure-base");
  assert.ok(resolver);
  assert.equal(changes.outputs.structure_base, resolvedStructureBase);
  assert.equal(changes.steps.find(step => step.id === "paths").env.BASE_SHA,
    "${{ steps.structure-base.outputs.event_sha }}");
  for (const job of ["scripts", "rust", "flutter"]) assert.equal(jobs[job].needs, "changes");
  const temp = mkdtempSync(join(tmpdir(), "ubaa-dev-structure-base-"));
  t.after(() => rmSync(temp, { recursive: true, force: true }));
  const [head, parent, fork, before, pr, missing] = ["a", "b", "c", "d", "e", "f"].map(c => c.repeat(40));
  const fakeGit = `
git() {
  case "$*" in
    "rev-parse --verify --quiet --end-of-options $BEFORE_COMMIT^{commit}") printf '%s\\n' "$BEFORE_COMMIT" ;;
    "rev-parse --verify --quiet --end-of-options $PR_COMMIT^{commit}") printf '%s\\n' "$PR_COMMIT" ;;
    'merge-base origin/main HEAD') [[ -n "$FORK" ]] && printf '%s\\n' "$FORK" ;;
    'rev-parse HEAD') printf '%s\\n' "$HEAD_SHA" ;;
    'rev-parse HEAD~1') printf '%s\\n' "$PARENT_SHA" ;;
    *) return 2 ;;
  esac
}
`;
  const cases = [
    ["PR", pr, before, fork, pr, pr],
    ["普通推送", "", before, fork, before, before],
    ["手动触发", "", "", fork, fork, ""],
    ["首次推送", "", "0".repeat(40), fork, fork, ""],
    ["推送前提交不可解析", "", missing, fork, fork, ""],
    ["与 main 同提交", "", "", head, parent, ""],
    ["缺少 main 远端引用", "", "", "", parent, ""],
  ];
  for (const [index, [label, prBase, eventBefore, branchBase, expected, eventSha]] of cases.entries()) {
    const output = join(temp, `output-${index}`);
    const result = spawnSync("bash", ["-e", "-o", "pipefail", "-c", fakeGit + resolver.run], {
      encoding: "utf8",
      env: {
        ...process.env, HEAD_SHA: head, PARENT_SHA: parent, FORK: branchBase,
        PR_COMMIT: pr, BEFORE_COMMIT: before, PR_BASE_SHA: prBase, BEFORE_SHA: eventBefore,
        GITHUB_OUTPUT: output,
      },
    });
    assert.equal(result.status, 0, `${label} ${result.stderr}`);
    assert.equal(readFileSync(output, "utf8"), `sha=${expected}\nevent_sha=${eventSha}\n`, label);
  }
});

test("完整验收在各检出候选上解析同一套结构基线", () => {
  const { jobs } = workflow("ci");
  const resolver = jobs.scripts.steps.find(step => step.id === "structure-base");
  assert.ok(resolver);
  assert.equal(resolver.env.PR_BASE_SHA, "${{ github.event.pull_request.base.sha }}");
  assert.equal(resolver.env.BEFORE_SHA, "${{ github.event.before }}");
  for (const [job, command] of [
    ["scripts", "just script-check"],
    ["rust-checks", "just structure-rust-check"],
    ["flutter-analysis", "just structure-dart-check"],
  ]) {
    const { steps } = jobs[job];
    const checkout = steps.find(step => step.uses?.startsWith("actions/checkout@"));
    const resolve = steps.find(step => step.id === resolver.id);
    const guard = stepRunning(steps, command);
    assert.deepEqual(resolve, resolver, job);
    assert.equal(checkout.with["fetch-depth"], 0, job);
    assert.equal(checkout.with.ref, "${{ inputs.checkout_ref }}", job);
    assert.ok(steps.indexOf(checkout) < steps.indexOf(resolve) && steps.indexOf(resolve) < steps.indexOf(guard));
  }
});

test("非 PR 基线覆盖 dev 累积提交，并在 main 上按事件前提交或父提交比较", (t) => {
  const resolver = workflow("ci").jobs.scripts.steps.find(step => step.id === "structure-base");
  assert.ok(resolver);
  const temp = mkdtempSync(join(tmpdir(), "ubaa-structure-base-"));
  t.after(() => rmSync(temp, { recursive: true, force: true }));
  const [head, parent, fork, before, pr] = ["a", "b", "c", "d", "e"].map(c => c.repeat(40));
  const fakeGit = `
git() {
  case "$*" in
    'merge-base origin/main HEAD') [[ -n "$FORK" ]] && printf '%s\n' "$FORK" ;;
    'rev-parse HEAD') printf '%s\n' "$HEAD_SHA" ;;
    'rev-parse HEAD~1') printf '%s\n' "$PARENT_SHA" ;;
    *) return 2 ;;
  esac
}
`;
  const cases = [
    ["PR", pr, fork, before, pr],
    ["dev 夜间验收", "", fork, "", fork],
    ["main 有推送前提交", "", head, before, before],
    ["Release 手动验收", "", head, "", parent],
    ["main 首次推送占位值", "", head, "0".repeat(40), parent],
    ["无共同祖先", "", "", "", parent],
  ];
  for (const [index, [label, prBase, branchBase, eventBefore, expected]] of cases.entries()) {
    const output = join(temp, `output-${index}`);
    const result = spawnSync("bash", ["-e", "-o", "pipefail", "-c", fakeGit + resolver.run], {
      encoding: "utf8",
      env: {
        ...process.env, HEAD_SHA: head, PARENT_SHA: parent, FORK: branchBase,
        PR_BASE_SHA: prBase, BEFORE_SHA: eventBefore, GITHUB_OUTPUT: output,
      },
    });
    assert.equal(result.status, 0, `${label} ${result.stderr}`);
    assert.equal(readFileSync(output, "utf8").trim(), `sha=${expected}`, label);
  }
});

test("Rust 离线结构检查前预取解析后基线的锁定依赖", () => {
  const { steps } = workflow("ci").jobs["rust-checks"];
  const resolve = steps.findIndex(step => step.id === "structure-base");
  const prepare = steps.findIndex(step => step.run?.includes("cargo fetch --locked"));
  const check = steps.findIndex(step => step.run === "just structure-rust-check");
  assert.ok(resolve >= 0 && resolve < prepare && prepare < check);
  assert.match(steps[prepare].run, /git archive/);
  assert.equal(steps[prepare].if, steps[check].if);
  assert.equal(steps[prepare].env.UBAA_STRUCTURE_BASE, resolvedStructureBase);
});

test("dev 与完整验收均运行真实 FFI 全栈用户体验测试", () => {
  const devUx = workflow("dev").jobs["ux-e2e"];
  assert.equal(devUx["runs-on"], "ubuntu-24.04");
  assert.equal(devUx.needs, "changes");
  assert.equal(workflow("dev").jobs.changes.outputs.desktop_rust_only, "${{ steps.paths.outputs.desktop_rust_only }}");
  assert.equal(devUx.if, "needs.changes.outputs.flutter == 'true' || (needs.changes.outputs.rust == 'true' && needs.changes.outputs.desktop_rust_only != 'true')");
  assert.equal(devUx.steps.find(step => step.uses === "./.github/actions/rust_cache").with.kind, "ux-e2e");
  assert.ok(devUx.steps.some(step => step.uses === "./.github/actions/flutter"));
  stepRunning(devUx.steps, "just flutter-dependencies");
  stepRunning(devUx.steps, "just ux-e2e");

  const ci = workflow("ci");
  const ciUx = ci.jobs["ux-e2e"];
  assert.equal(ciUx["runs-on"], "ubuntu-24.04");
  assert.equal(ciUx.steps.find(step => step.uses === "./.github/actions/rust_cache").with.kind, "ux-e2e");
  assert.ok(ciUx.steps.some(step => step.uses === "./.github/actions/flutter"));
  stepRunning(ciUx.steps, "just flutter-dependencies");
  stepRunning(ciUx.steps, "just ux-e2e");
  for (const job of [devUx, ciUx]) {
    assert.equal(job.steps.find(step => step.uses === "./.github/actions/toolchain").with.linux_vault, true);
  }
  assert.ok(ci.jobs["main-required"].needs.includes("ux-e2e"));
});
