// Run against an isolated Chrome profile and a locally served Flutter profile build.
// Requires Playwright (see PERFORMANCE.md). Writes CPU profiles, timing JSON,
// and screenshots to build/performance. Resets this test origin's local storage.
const { chromium } = require("playwright");
const fs = require("node:fs");
const outputDir = "build/performance";
fs.mkdirSync(outputDir, { recursive: true });
(async () => {
  const label = process.argv[2] || "profile";
  if (!/^[a-zA-Z0-9_-]+$/.test(label))
    throw Error("Use an alphanumeric run label");
  const b = await chromium.connectOverCDP("http://127.0.0.1:9223");
  const p = b.contexts()[0].pages()[0];
  await p.setViewportSize({ width: 1440, height: 1000 });
  p.setDefaultTimeout(10000);
  const errors = [];
  p.on("pageerror", (e) => errors.push(String(e)));
  console.log("Browser:", b.version());
  await p.goto("http://127.0.0.1:8765");
  await p.evaluate(() => localStorage.clear());
  await p.reload();
  await p.waitForTimeout(1500);
  await p.locator("flt-semantics-placeholder").evaluate((e) => e.click());
  await p.waitForTimeout(300);
  const click = async (role, name) => {
    await p.getByRole(role, { name, exact: true }).dispatchEvent("click");
    await p.waitForTimeout(280);
  };
  const cdp = await p.context().newCDPSession(p);
  await cdp.send("Profiler.enable");
  await cdp.send("Performance.enable");
  const results = [];
  async function measure(name, fn) {
    await p.waitForTimeout(600);
    await p.evaluate(() => {
      window.perfLong = [];
      window.perfFrames = [];
      window.perfObs = new PerformanceObserver((l) =>
        perfLong.push(...l.getEntries().map((e) => e.duration)),
      );
      perfObs.observe({ type: "longtask" });
      window.perfActive = true;
      let last = performance.now();
      function tick(t) {
        if (!perfActive) return;
        perfFrames.push(t - last);
        last = t;
        requestAnimationFrame(tick);
      }
      requestAnimationFrame(tick);
    });
    const m0 = Object.fromEntries(
      (await cdp.send("Performance.getMetrics")).metrics.map((x) => [
        x.name,
        x.value,
      ]),
    );
    await cdp.send("Profiler.start");
    const t = Date.now();
    await fn();
    await p.waitForTimeout(400);
    const ms = Date.now() - t;
    const { profile } = await cdp.send("Profiler.stop");
    fs.writeFileSync(
      `${outputDir}/${label}-${name}.cpuprofile`,
      JSON.stringify(profile),
    );
    const m1 = Object.fromEntries(
      (await cdp.send("Performance.getMetrics")).metrics.map((x) => [
        x.name,
        x.value,
      ]),
    );
    const obs = await p.evaluate(() => {
      perfActive = false;
      perfObs.disconnect();
      return { long: perfLong, frames: perfFrames };
    });
    const sorted = obs.frames.filter((x) => x > 0).sort((a, b) => a - b);
    const names = new Map(
      profile.nodes.map((n) => [
        n.id,
        n.callFrame.functionName || n.callFrame.url,
      ]),
    );
    const totals = {};
    profile.samples.forEach((s, i) => {
      const n = names.get(s);
      totals[n] = (totals[n] || 0) + (profile.timeDeltas[i] || 0) / 1000;
    });
    const r = {
      name,
      ms,
      taskMs: (m1.TaskDuration - m0.TaskDuration) * 1000,
      scriptMs: (m1.ScriptDuration - m0.ScriptDuration) * 1000,
      longTasks: obs.long.length,
      maxLongMs: Math.max(0, ...obs.long),
      frameP95: sorted[Math.floor(sorted.length * 0.95)],
      framesOver32: sorted.filter((x) => x > 32).length,
      top: Object.entries(totals)
        .sort((a, b) => b[1] - a[1])
        .slice(0, 18),
    };
    results.push(r);
    console.log(JSON.stringify(r));
    fs.writeFileSync(
      `${outputDir}/${label}.json`,
      JSON.stringify({ results, errors }, null, 2),
    );
  }
  await click("checkbox", "Patreon V2 (18×24)");
  await click("button", "2. Design");
  await click("button", "Presets & Actions");
  await click("menuitem", "Preset: Sakura Sunset Medallion");
  await p.waitForTimeout(800);
  await p.screenshot({ path: `${outputDir}/${label}-designer.png` });
  await measure("designer-hover", async () => {
    for (let i = 0; i < 120; i++) {
      await p.mouse.move(500 + (i % 15) * 30, 200 + Math.floor(i / 15) * 75);
      await p.waitForTimeout(16);
    }
  });
  await measure("designer-paint", async () => {
    await p.mouse.move(550, 250);
    await p.mouse.down();
    for (let i = 0; i < 50; i++) {
      await p.mouse.move(550 + (i % 10) * 35, 250 + Math.floor(i / 10) * 95);
      await p.waitForTimeout(20);
    }
    await p.mouse.up();
  });
  await click("button", "1. Panel Size");
  await click("checkbox", "Square (8×8)");
  await measure("export-preview", async () => {
    await click("button", "3. 3MF Export");
    await p
      .getByRole("button", { name: /Download .3mf/ })
      .waitFor({ timeout: 120000 });
    await p.waitForFunction(
      () => {
        const e = [...document.querySelectorAll("[role=button]")].find((x) =>
          (x.getAttribute("aria-label") || x.textContent).includes(
            "Download .3mf",
          ),
        );
        return e && e.getAttribute("aria-disabled") !== "true";
      },
      {},
      { timeout: 120000 },
    );
  });
  await p.screenshot({ path: `${outputDir}/${label}-export.png` });
  await measure("assembly-open", async () => {
    await click("button", "4. Assembly Guide");
    await p.getByRole("button", { name: "Next Step", exact: true }).waitFor();
    await p.waitForTimeout(1000);
  });
  await measure("assembly-steps", async () => {
    for (let i = 0; i < 7; i++) {
      await click("button", "Next Step");
      await p.waitForTimeout(200);
    }
  });
  await p.screenshot({ path: `${outputDir}/${label}-assembly.png` });
  console.log("ERRORS", errors);
  process.exit(errors.length ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
