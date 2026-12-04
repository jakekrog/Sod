/**
 * Bundles consumer TypeScript schemas into a JavaScriptCore-safe IIFE that
 * registers them on `globalThis.__sodSchemas`, reading Zod from `globalThis.z`.
 */
import { build } from "esbuild";
import { join, resolve } from "node:path";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";

export interface SchemaEntry {
  /** Registry name passed to `validate(..., against: name)` */
  name: string;
  /** Module path relative to the config directory */
  from: string;
  /** Named export to register */
  export: string;
}

export interface SchemasBundleResult {
  schemasPath: string;
  sizeKB: string;
}

/** A plain JavaScript identifier, the form `import { name }` accepts. */
const IDENTIFIER = /^[A-Za-z_$][\w$]*$/;

function buildEntryContents(schemas: SchemaEntry[], configDir: string): string {
  // Local bindings are numbered, so a schema name only ever appears as a string
  // key and can be anything (`Order-V2`, `user.create`).
  const imports = schemas
    .map((schema, index) => {
      const modulePath = resolve(configDir, schema.from);
      return `import { ${schema.export} as __sod_${index} } from ${JSON.stringify(modulePath)};`;
    })
    .join("\n");

  const registrations = schemas
    .map(
      (schema, index) =>
        `globalThis.__sodSchemas[${JSON.stringify(schema.name)}] = __sod_${index};`,
    )
    .join("\n");

  return `
${imports}
globalThis.__sodSchemas = globalThis.__sodSchemas || {};
${registrations}
`;
}

export async function bundleSchemas(options: {
  schemas: SchemaEntry[];
  configDir: string;
  outDir: string;
}): Promise<SchemasBundleResult> {
  const { schemas, configDir, outDir } = options;

  if (schemas.length === 0) {
    throw new Error("sod.config.js must declare at least one schema");
  }

  for (const schema of schemas) {
    if (!IDENTIFIER.test(schema.export)) {
      throw new Error(
        `schema "${schema.name}": export "${schema.export}" is not a valid JavaScript identifier. ` +
          `Declare it as { name: ${JSON.stringify(schema.name)}, from, export: "<the module's export name>" }.`,
      );
    }
  }

  const tempDir = mkdtempSync(join(tmpdir(), "sod-build-"));
  let result;
  try {
    const shimPath = join(tempDir, "zodShim.js");
    writeFileSync(shimPath, "export const z = globalThis.z;\nexport default globalThis.z;\n");

    result = await build({
      stdin: {
        contents: buildEntryContents(schemas, configDir),
        resolveDir: configDir,
        loader: "ts",
        sourcefile: "sod-schemas-entry.ts",
      },
      bundle: true,
      write: false,
      format: "iife",
      platform: "neutral",
      target: ["es2020"],
      minify: true,
      legalComments: "none",
      alias: { zod: shimPath },
    });
  } finally {
    rmSync(tempDir, { recursive: true, force: true });
  }

  const [output] = result.outputFiles;
  if (output === undefined) {
    throw new Error("esbuild produced no schema bundle output");
  }

  if (!output.text.includes("globalThis.z")) {
    throw new Error("schemas.bundle.js does not read globalThis.z — the zod alias is not working");
  }

  const schemasPath = join(outDir, "schemas.bundle.js");
  writeFileSync(schemasPath, output.text);

  return {
    schemasPath,
    sizeKB: (output.text.length / 1024).toFixed(1),
  };
}
