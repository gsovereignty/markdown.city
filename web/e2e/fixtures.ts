import { test as base } from "@playwright/test";
import { startBlossomServer, startRelay, startStaticServer, type LocalBlossom, type LocalRelay, type StaticServer } from "./helpers";

export const test = base.extend<{ staticServer: StaticServer; relay: LocalRelay; blossom: LocalBlossom }>({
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
  blossom: async ({}, use) => {
    const blossom = await startBlossomServer();
    await use(blossom);
    await blossom.stop();
  },
});

export { expect } from "@playwright/test";
