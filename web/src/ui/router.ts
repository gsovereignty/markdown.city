export type PublicRoute =
  | { kind: "public-naddr"; code: string; relays: string[] }
  | { kind: "public-nevent"; code: string; relays: string[] };

export type Route =
  | { kind: "list" }
  | { kind: "note"; id: string }
  | { kind: "settings" }
  | PublicRoute;

export function isPublicRoute(route: Route): route is PublicRoute {
  return route.kind === "public-naddr" || route.kind === "public-nevent";
}

function parseRelayOverrides(query: string): string[] {
  if (!query) return [];
  const relays: string[] = [];
  try {
    const params = new URLSearchParams(query);
    for (const value of params.getAll("relay")) {
      const trimmed = value.trim();
      if (trimmed && !relays.includes(trimmed)) relays.push(trimmed);
    }
  } catch {
    /* malformed query: no overrides */
  }
  return relays;
}

function relayQuery(relays: string[]): string {
  if (relays.length === 0) return "";
  return "?" + relays.map((relay) => "relay=" + encodeURIComponent(relay)).join("&");
}

function decodePathSegment(segment: string): string {
  try {
    return decodeURIComponent(segment);
  } catch {
    return segment;
  }
}

export function parseHash(hash: string): Route {
  const raw = hash.replace(/^#/, "");
  const queryIndex = raw.indexOf("?");
  const path = queryIndex >= 0 ? raw.slice(0, queryIndex) : raw;
  const query = queryIndex >= 0 ? raw.slice(queryIndex + 1) : "";
  if (path === "/settings") return { kind: "settings" };
  const noteMatch = /^\/notes\/([^/?#]+)/.exec(raw);
  if (noteMatch) {
    return { kind: "note", id: decodePathSegment(noteMatch[1]) };
  }
  const relays = parseRelayOverrides(query);
  const naddrMatch = /^\/a\/([^/?#]+)\/?$/.exec(path);
  if (naddrMatch) return { kind: "public-naddr", code: decodePathSegment(naddrMatch[1]), relays };
  const neventMatch = /^\/e\/([^/?#]+)\/?$/.exec(path);
  if (neventMatch) return { kind: "public-nevent", code: decodePathSegment(neventMatch[1]), relays };
  return { kind: "list" };
}

export function routeToHash(route: Route): string {
  if (route.kind === "settings") return "#/settings";
  if (route.kind === "note") return "#/notes/" + encodeURIComponent(route.id);
  if (route.kind === "public-naddr") return "#/a/" + encodeURIComponent(route.code) + relayQuery(route.relays);
  if (route.kind === "public-nevent") return "#/e/" + encodeURIComponent(route.code) + relayQuery(route.relays);
  return "#/";
}

export function sameRoute(a: Route, b: Route): boolean {
  if (a.kind !== b.kind) return false;
  if (a.kind === "note" && b.kind === "note") return a.id === b.id;
  if (a.kind === "public-naddr" && b.kind === "public-naddr") {
    return a.code === b.code && sameRelays(a.relays, b.relays);
  }
  if (a.kind === "public-nevent" && b.kind === "public-nevent") {
    return a.code === b.code && sameRelays(a.relays, b.relays);
  }
  return true;
}

function sameRelays(a: string[], b: string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

export function writeRoute(route: Route, replace: boolean = false): void {
  const hash = routeToHash(route);
  if (window.location.hash === hash) return;
  if (replace) {
    window.history.replaceState(null, "", hash);
  } else {
    window.location.hash = hash;
  }
}

export function leavesNote(current: Route, target: Route): boolean {
  if (current.kind !== "note") return false;
  if (target.kind !== "note") return true;
  return target.id !== current.id;
}
