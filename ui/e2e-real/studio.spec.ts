import { test, expect, type Page } from "@playwright/test";
import { join } from "node:path";
import {
  readFileSync,
  readdirSync,
  writeFileSync,
  copyFileSync,
} from "node:fs";
import { convert, negative, project, run, sandbox, windows } from "./host";
import { click, drag, feature, preview, tab } from "../e2e/helpers";

async function name(page: Page, text: string) {
  const field = page.getByRole("dialog").getByRole("textbox").last();
  await field.fill(text);
  await field.press("Enter");
}
test("real negatives, spatial edits, history, presets, export, virtual frames and recovery", async () => {
  const root = sandbox();
  const library = join(root, "library.json");
  const files = [negative(root)];
  if (!windows) {
    for (const file of [
      "DirtPath-colorchecker-960.png",
      "KodakEktar100GrainScan04-960.png",
    ]) {
      copyFileSync(
        join(project, "Tests/.fixture-cache", file),
        join(root, file),
      );
      files.push(join(root, file));
    }
  }
  await run(root, [files], async (page) => {
    await convert(page);
    const input = feature(page, "inspector.develop.exposure").locator(
      "input[type=number]",
    );
    await input.fill("1.25");
    await input.press("Enter");
    await input.blur();
    await expect(input).toHaveValue("1.25");
    await page.keyboard.press("Control+z");
    await expect(input).not.toHaveValue("1.25");
    await page.keyboard.press("Control+Shift+z");
    await expect(input).toHaveValue("1.25");
    await page.keyboard.press("Control+Shift+s");
    await name(page, "Real studio");
    await expect(feature(page, "preset.choose")).toContainText("Real studio");
    await page.keyboard.press("q");
    await drag(page, preview(page), 35, -28, 0.36, 0.56);
    await expect(feature(page, "canvas.spot")).toBeVisible();
    await drag(page, feature(page, "canvas.source"), 28, 3);
    await click(page, "inspector.local.add");
    await drag(page, feature(page, "canvas.mask"), -35, -22);
    await expect(
      feature(page, "inspector.local.x").locator("input[type=number]"),
    ).not.toHaveValue("0.5");
    await page.keyboard.press("Escape");
    await page.keyboard.press("r");
    await feature(page, "inspector.frame.ratio").selectOption("ratio3x2");
    await drag(page, page.locator("[data-edge=rt]"), -55, 46);
    await page.keyboard.press("Enter");
    await expect(feature(page, "canvas.crop")).toHaveCount(0);
    for (const style of ["archive", "share"]) {
      await page.keyboard.press("Control+Shift+e");
      await click(page, "export." + style);
      if (style === "archive") await click(page, "export.folder");
      await click(page, "export.enqueue");
      await expect(feature(page, "queue.reveal")).toBeVisible({
        timeout: 30000,
      });
      await click(page, "queue.clear");
      await expect(feature(page, "queue.empty")).toBeVisible();
      await page.keyboard.press("Escape");
    }
    await tab(page, "frame");
    await click(page, "inspector.frame.split");
    await feature(page, "split.count").selectOption("3");
    await click(page, "split.save");
    await name(page, "Real layout");
    await expect(feature(page, "split.templates")).toContainText("Real layout");
    await click(page, "split.create");
    await tab(page, "info");
    await expect(feature(page, "inspector.info.virtual")).toBeVisible();
    await page.keyboard.press("Control+,");
    await feature(page, "settings.appearance").selectOption("light");
    await expect(page.locator("html")).toHaveAttribute("data-mode", "light");
    await page.keyboard.press("Escape");
  });
  const json = (name: string) =>
    JSON.parse(readFileSync(join(root, name + ".json"), "utf8"));
  const assets = json("library").flatMap(
    (roll: { assets: unknown[] }) => roll.assets,
  );
  expect(
    assets.filter((a: { sourceCrop?: unknown }) => a.sourceCrop),
  ).toHaveLength(3);
  const edits = assets.find(
    (a: { filename: string }) => a.filename === "01-negative.bmp",
  ).adjustments;
  expect(edits).toMatchObject({ exposure: 1.25, crop: { aspect: "ratio3x2" } });
  expect(edits.localAdjustments).toHaveLength(1);
  expect(edits.healSpots[0].isSourceManual).toBe(true);
  expect(assets).toHaveLength(files.length + 3);
  expect(JSON.stringify(json("templates"))).toContain("Real layout");
  expect(JSON.stringify(json("presets"))).toContain("Real studio");
  expect(json("queue")).toBeTruthy();
  const folder = join(root, "exports");
  const data = (ext: string) =>
    readFileSync(
      join(folder, readdirSync(folder).find((f) => f.endsWith(ext))!),
    );
  const tif = data(".tif"),
    jpeg = data(".jpg");
  expect(tif.readUInt32LE(0)).toBe(0x2a4949);
  const ifd = tif.readUInt32LE(4);
  expect(tif.readUInt32LE(ifd + 10)).toBeGreaterThan(100);
  expect(tif.readUInt32LE(ifd + 22)).toBeGreaterThan(100);
  expect(tif.readUInt16LE(tif.readUInt32LE(ifd + 34))).toBe(16);
  expect(jpeg.readUInt16BE(0)).toBe(0xffd8);
  expect(jpeg.readUInt16BE(jpeg.length - 2)).toBe(0xffd9);
  for (const image of [tif, jpeg]) {
    expect(image.includes("acsp")).toBe(true);
    expect(image.includes("xmpmeta")).toBe(true);
  }
  copyFileSync(library, join(root, "library.backup.json"));
  writeFileSync(library, "damaged temporary library");
  await run(root, [], async (page) => {
    await expect(page.locator("html")).toHaveAttribute("data-mode", "light");
    await click(page, "protection.backup");
    await expect(feature(page, "contact.select")).toBeVisible();
  });
  expect(
    json("library").flatMap((r: { assets: unknown[] }) => r.assets),
  ).toHaveLength(assets.length);
  expect(readdirSync(root).some((f) => f.includes("unreadable"))).toBe(true);
});
