import { generateKeyPairSync } from "node:crypto";
import path from "node:path";
import { defineWorkersConfig, readD1Migrations } from "@cloudflare/vitest-pool-workers/config";

// A throwaway RSA key so the GitHub App JWT code path runs for real in tests.
const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });

const migrations = await readD1Migrations(path.join(__dirname, "migrations"));

export default defineWorkersConfig({
  test: {
    setupFiles: ["./test/apply-migrations.ts"],
    poolOptions: {
      workers: {
        singleWorker: true,
        wrangler: { configPath: "./wrangler.toml" },
        miniflare: {
          bindings: {
            GITHUB_APP_ID: "12345",
            TEST_MIGRATIONS: migrations,
            STATS_TOKEN: "test-stats-token",
            STORE_JURISDICTION: "", // workerd cannot emulate jurisdictions locally
            GITHUB_APP_PRIVATE_KEY: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
          },
        },
      },
    },
  },
});
