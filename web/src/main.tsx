import { useEffect, useState, type ComponentType } from "react";
import { createRoot } from "react-dom/client";
import { PublicDocumentApp } from "./ui/public/PublicDocumentApp";
import { isPublicRoute, parseHash, type Route } from "./ui/router";
import { initInstallCapture } from "./ui/install";
import { initPwa } from "./ui/pwa";
import "./styles/index.css";

initInstallCapture();
initPwa();

function PrivateAppRoot() {
  const [AppComponent, setAppComponent] = useState<ComponentType | null>(null);
  const [loadError, setLoadError] = useState("");

  useEffect(() => {
    let alive = true;
    import("./ui/App")
      .then((mod) => {
        if (alive) setAppComponent(() => mod.App);
      })
      .catch(() => {
        if (alive) setLoadError("The app couldn't be loaded. Reload to try again.");
      });
    return () => {
      alive = false;
    };
  }, []);

  if (loadError) {
    return (
      <div className="centered-screen">
        <p>{loadError}</p>
      </div>
    );
  }
  if (!AppComponent) {
    return (
      <div className="centered-screen" role="status" aria-live="polite">
        <span className="spinner spinner-large" aria-hidden="true" />
      </div>
    );
  }
  return <AppComponent />;
}

function Root() {
  const [route, setRoute] = useState<Route>(() => parseHash(window.location.hash));

  useEffect(() => {
    const onHashChange = () => setRoute(parseHash(window.location.hash));
    window.addEventListener("hashchange", onHashChange);
    return () => window.removeEventListener("hashchange", onHashChange);
  }, []);

  if (isPublicRoute(route)) return <PublicDocumentApp route={route} />;
  return <PrivateAppRoot />;
}

const root = document.getElementById("root");
if (root) {
  createRoot(root).render(<Root />);
}
