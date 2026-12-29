import { test as base } from "@playwright/test";
import { startRelay, startStaticServer, type LocalRelay, type StaticServer } from "./helpers";

export const test = base.extend<{ staticServer: StaticServer; relay: LocalRelay }>({
  staticServer: async ({}, use) => {
    const server = await startStaticServer();
    await use(server);
    await server.close();
  },
  relay: async ({}, use) => {
    const relay = await startRelay();
    await use(relay);
    await relay.stop();
  },
});

export { expect } from "@playwright/test";
