import { useCallback, useEffect, useMemo, useState } from "react";
import type { PublicRoute } from "../router";
import { decodeNip19Pointer } from "../../core/public/nip19";
import { NIP23_KIND } from "../../core/public/nip23";
import { fetchPublicDocument, type PublicDocumentTarget } from "../../core/public/fetchDocument";
import { fetchAuthorProfile, type AuthorProfile } from "../../core/public/authorProfile";
import { fetchNip89Handlers, type Nip89Handler } from "../../core/public/nip89";
import { APP_NAME } from "../../core/public/config";
import { applyResolvedTheme, loadThemePref, resolveTheme, saveThemePref, type ThemePref } from "../theme";
import { PublicDocumentView, type PublicViewState } from "./PublicDocumentView";

type TargetResolution =
  | { ok: true; target: PublicDocumentTarget }
  | { ok: false; message: string };

function resolveTarget(route: PublicRoute): TargetResolution {
  const pointer = decodeNip19Pointer(route.code);
  const badLink = "Check that you copied the whole link, then try opening it again.";
  const wrongKind = "This link points to a different kind of content, not a Markdown document.";
  if (!pointer) return { ok: false, message: badLink };
  if (route.kind === "public-naddr") {
    if (pointer.type !== "naddr") return { ok: false, message: badLink };
    if (pointer.kind !== NIP23_KIND) return { ok: false, message: wrongKind };
    return { ok: true, target: { kind: "naddr", pointer } };
  }
  if (pointer.type !== "nevent") return { ok: false, message: badLink };
  if (pointer.kind !== undefined && pointer.kind !== NIP23_KIND) return { ok: false, message: wrongKind };
  return { ok: true, target: { kind: "nevent", pointer } };
}

export function PublicDocumentApp({ route }: { route: PublicRoute }) {
  const routeKind = route.kind;
  const routeCode = route.code;
  const relayKey = route.relays.join("\n");
  const plan = useMemo(() => resolveTarget(route), [routeKind, routeCode]);
  const [attempt, setAttempt] = useState(0);
  const [state, setState] = useState<PublicViewState>({ phase: "loading" });
  const [handlers, setHandlers] = useState<Nip89Handler[]>([]);
  const [handlersLoading, setHandlersLoading] = useState(false);
  const [profile, setProfile] = useState<AuthorProfile | null>(null);
  const [systemDark, setSystemDark] = useState(() => {
    try {
      return window.matchMedia("(prefers-color-scheme: dark)").matches;
    } catch {
      return false;
    }
  });
  const [themePref, setThemePref] = useState<ThemePref>(() => loadThemePref());
  const resolvedTheme = resolveTheme(themePref, systemDark);

  useEffect(() => {
    applyResolvedTheme(resolvedTheme);
  }, [resolvedTheme]);

  const onToggleTheme = useCallback(() => {
    const next: ThemePref = resolvedTheme === "dark" ? "light" : "dark";
    setThemePref(next);
    saveThemePref(next);
  }, [resolvedTheme]);

  useEffect(() => {
    let mq: MediaQueryList | null = null;
    try {
      mq = window.matchMedia("(prefers-color-scheme: dark)");
    } catch {
      return;
    }
    const handler = () => setSystemDark(mq!.matches);
    mq.addEventListener?.("change", handler);
    return () => mq?.removeEventListener?.("change", handler);
  }, []);

  useEffect(() => {
    const originalTitle = document.title;
    const meta = document.querySelector('meta[name="description"]');
    const originalDescription = meta ? meta.getAttribute("content") : null;
    return () => {
      document.title = originalTitle;
      if (meta && originalDescription !== null) meta.setAttribute("content", originalDescription);
    };
  }, []);

  useEffect(() => {
    if (state.phase === "success") {
      const { doc } = state.result;
      document.title = doc.title + " · " + APP_NAME;
      const meta = document.querySelector('meta[name="description"]');
      if (meta) meta.setAttribute("content", doc.summary || doc.title);
    } else {
      document.title = APP_NAME;
    }
  }, [state]);

  useEffect(() => {
    let cancelled = false;
    if (!plan.ok) {
      setState({
        phase: "failure",
        failure: { ok: false, code: "invalid-target", message: plan.message },
      });
      return;
    }
    setState({ phase: "loading" });
    setHandlers([]);
    setHandlersLoading(false);
    const relays = relayKey.length > 0 ? relayKey.split("\n") : [];
    fetchPublicDocument(plan.target, { relayOverride: relays })
      .then((result) => {
        if (cancelled) return;
        if (result.ok) setState({ phase: "success", result });
        else setState({ phase: "failure", failure: result });
      })
      .catch(() => {
        if (cancelled) return;
        setState({
          phase: "failure",
          failure: { ok: false, code: "all-relays-failed", message: "We couldn't load this document. Check your connection and try again." },
        });
      });
    return () => {
      cancelled = true;
    };
  }, [plan, relayKey, attempt]);

  const onRefresh = useCallback(() => setAttempt((n) => n + 1), []);

  const failureCode = state.phase === "failure" ? state.failure.code : "";
  const failureRelayKey = state.phase === "failure" ? (state.failure.relaysTried ?? []).join("\n") : "";
  useEffect(() => {
    if (failureCode !== "not-found" || routeKind !== "public-naddr" || !plan.ok) {
      setHandlers([]);
      setHandlersLoading(false);
      return;
    }
    let cancelled = false;
    setHandlersLoading(true);
    const relays = failureRelayKey.length > 0 ? failureRelayKey.split("\n") : relayKey.length > 0 ? relayKey.split("\n") : [];
    fetchNip89Handlers(relays, routeCode)
      .then((list) => {
        if (!cancelled) setHandlers(list);
      })
      .catch(() => {
        if (!cancelled) setHandlers([]);
      })
      .finally(() => {
        if (!cancelled) setHandlersLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [failureCode, failureRelayKey, routeKind, routeCode, plan.ok, relayKey, attempt]);

  const profileAuthor = state.phase === "success" ? state.result.provenance.authorHex : "";
  const profileRelayKey = state.phase === "success" ? state.result.provenance.relaysTried.join("\n") : "";
  useEffect(() => {
    setProfile(null);
    if (!profileAuthor || !profileRelayKey) return;
    let cancelled = false;
    fetchAuthorProfile(profileAuthor, profileRelayKey.split("\n"))
      .then((result) => {
        if (!cancelled) setProfile(result);
      })
      .catch(() => {
        if (!cancelled) setProfile(null);
      });
    return () => {
      cancelled = true;
    };
  }, [profileAuthor, profileRelayKey, attempt]);

  return (
    <PublicDocumentView
      state={state}
      onRefresh={onRefresh}
      handlers={handlers}
      handlersLoading={handlersLoading}
      profile={profile}
      theme={resolvedTheme}
      onToggleTheme={onToggleTheme}
    />
  );
}
