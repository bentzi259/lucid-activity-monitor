import { generateKeyPairSync } from "node:crypto";
import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config";

// A throwaway RSA key so the GitHub App JWT code path runs for real in tests.
const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });

export default defineWorkersConfig({
  test: {
    poolOptions: {
      workers: {
        singleWorker: true,
        wrangler: { configPath: "./wrangler.toml" },
        miniflare: {
          bindings: {
            GITHUB_APP_ID: "12345",
            GITHUB_APP_PRIVATE_KEY: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
          },
        },
      },
    },
  },
});
