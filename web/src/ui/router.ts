export type Route =
  | { kind: "list" }
  | { kind: "note"; id: string }
  | { kind: "settings" };

export function parseHash(hash: string): Route {
  const raw = hash.replace(/^#/, "");
  if (raw === "/settings" || raw.startsWith("/settings?")) return { kind: "settings" };
  const match = /^\/notes\/([^/?#]+)/.exec(raw);
  if (match) {
    let id = match[1];
    try {
      id = decodeURIComponent(id);
    } catch {
      /* keep raw */
    }
    return { kind: "note", id };
  }
  return { kind: "list" };
}

export function routeToHash(route: Route): string {
  if (route.kind === "settings") return "#/settings";
  if (route.kind === "note") return "#/notes/" + encodeURIComponent(route.id);
  return "#/";
}

export function sameRoute(a: Route, b: Route): boolean {
  if (a.kind !== b.kind) return false;
  if (a.kind === "note" && b.kind === "note") return a.id === b.id;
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
