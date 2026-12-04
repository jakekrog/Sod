import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { afterEach, describe, expect, it } from "vitest";
import { bundleSchemas } from "./bundle-schemas.ts";

describe("bundleSchemas", () => {
  const tempDirs: string[] = [];

  afterEach(() => {
    for (const dir of tempDirs) {
      rmSync(dir, { recursive: true, force: true });
    }
    tempDirs.length = 0;
  });

  function tempProject(): { configDir: string; outDir: string } {
    const configDir = mkdtempSync(join(tmpdir(), "sod-bundle-schemas-"));
    const outDir = mkdtempSync(join(tmpdir(), "sod-bundle-schemas-out-"));
    tempDirs.push(configDir, outDir);

    writeFileSync(
      join(configDir, "widget.ts"),
      `import { z } from "zod";\nexport const Widget = z.object({ id: z.string() });\n`,
    );

    return { configDir, outDir };
  }

  it("throws when no schemas are declared", async () => {
    const outDir = mkdtempSync(join(tmpdir(), "sod-bundle-schemas-out-"));
    tempDirs.push(outDir);

    await expect(
      bundleSchemas({
        schemas: [],
        configDir: tmpdir(),
        outDir,
      }),
    ).rejects.toThrow(/at least one schema/);
  });

  it("bundles schema modules and registers them on globalThis.__sodSchemas", async () => {
    const { configDir, outDir } = tempProject();

    const result = await bundleSchemas({
      schemas: [{ name: "Widget", from: "./widget.ts", export: "Widget" }],
      configDir,
      outDir,
    });

    const source = readFileSync(result.schemasPath, "utf8");

    expect(result.schemasPath).toBe(join(outDir, "schemas.bundle.js"));
    expect(source).toContain("globalThis.z");
    expect(source).toContain("globalThis.__sodSchemas");
    expect(source).toContain("__sodSchemas.Widget");
    expect(result.sizeKB).toMatch(/^\d+\.\d$/);
  });

  it("registers a schema whose name isn't a JavaScript identifier", async () => {
    const { configDir, outDir } = tempProject();

    const result = await bundleSchemas({
      schemas: [{ name: "Widget-V2", from: "./widget.ts", export: "Widget" }],
      configDir,
      outDir,
    });

    expect(readFileSync(result.schemasPath, "utf8")).toContain('__sodSchemas["Widget-V2"]');
  });

  it("rejects an export name that isn't a JavaScript identifier", async () => {
    const { configDir, outDir } = tempProject();

    await expect(
      bundleSchemas({
        schemas: [{ name: "Widget-V2", from: "./widget.ts", export: "Widget-V2" }],
        configDir,
        outDir,
      }),
    ).rejects.toThrow(/export "Widget-V2" is not a valid JavaScript identifier/);
  });

  it("removes its temporary directory", async () => {
    const { configDir, outDir } = tempProject();
    const scratch = mkdtempSync(join(tmpdir(), "sod-bundle-schemas-tmp-"));
    tempDirs.push(scratch);
    const previous = process.env.TMPDIR;
    process.env.TMPDIR = scratch;
    try {
      await bundleSchemas({
        schemas: [{ name: "Widget", from: "./widget.ts", export: "Widget" }],
        configDir,
        outDir,
      });
    } finally {
      if (previous === undefined) {
        delete process.env.TMPDIR;
      } else {
        process.env.TMPDIR = previous;
      }
    }

    expect(readdirSync(scratch)).toEqual([]);
  });
});
