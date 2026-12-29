import { createRoot } from "react-dom/client";
import { App } from "./ui/App";
import { initInstallCapture } from "./ui/install";
import { initPwa } from "./ui/pwa";
import "./styles/index.css";

initInstallCapture();
initPwa();

const root = document.getElementById("root");
if (root) {
  createRoot(root).render(<App />);
}
