export type ThemePref = "system" | "light" | "dark" | "eink";

const STORAGE_KEY = "markdown-city-theme";

export function isThemePref(value: unknown): value is ThemePref {
  return value === "system" || value === "light" || value === "dark" || value === "eink";
}

export function loadThemePref(): ThemePref {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (isThemePref(raw)) return raw;
  } catch {
    /* storage unavailable */
  }
  return "system";
}

export function saveThemePref(pref: ThemePref): void {
  try {
    window.localStorage.setItem(STORAGE_KEY, pref);
  } catch {
    /* storage unavailable */
  }
}

export function resolveTheme(pref: ThemePref, systemDark: boolean): "light" | "dark" | "eink" {
  if (pref === "system") return systemDark ? "dark" : "light";
  return pref;
}

export function applyResolvedTheme(theme: "light" | "dark" | "eink"): void {
  const root = document.documentElement;
  root.dataset.theme = theme;
  root.dataset.themePref = theme;
  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta) {
    if (theme === "dark") meta.setAttribute("content", "#15161a");
    else if (theme === "eink") meta.setAttribute("content", "#f4f2ec");
    else meta.setAttribute("content", "#f7f6f2");
  }
}
