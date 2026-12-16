"use client";

import { useEffect, useState } from "react";

declare global {
  interface Window {
    chrome?: {
      webview?: {
        postMessage: (message: unknown) => void;
        addEventListener: (
          type: "message",
          listener: (event: { data: unknown }) => void
        ) => void;
        removeEventListener: (
          type: "message",
          listener: (event: { data: unknown }) => void
        ) => void;
      };
    };
  }
}

export default function HomePage() {
  const [source, setSource] = useState('print("Hello from Aetheric")');
  const [status, setStatus] = useState("Ready");
  const [isWebView, setIsWebView] = useState(false);

  useEffect(() => {
    const wv = window.chrome?.webview;
    setIsWebView(Boolean(wv));
    if (!wv) return;

    const onMessage = (event: { data: unknown }) => {
      if (typeof event.data === "string") {
        setStatus(event.data);
      } else if (event.data && typeof event.data === "object" && "status" in event.data) {
        setStatus(String((event.data as { status: unknown }).status));
      }
    };

    wv.addEventListener("message", onMessage);
    wv.postMessage({ type: "ready" });
    return () => wv.removeEventListener("message", onMessage);
  }, []);

  const handleExecute = () => {
    const wv = window.chrome?.webview;
    if (wv) {
      wv.postMessage({ type: "execute", source });
      setStatus("Sent to WebView2 host");
    } else {
      setStatus("Browser preview mode (WebView2 host not attached)");
    }
  };

  return (
    <main className="shell">
      <header className="header">
        <span className="title">Aetheric</span>
        <span className="badge">{isWebView ? "WebView2" : "Browser"}</span>
      </header>

      <textarea
        className="editor"
        value={source}
        onChange={(e) => setSource(e.target.value)}
        spellCheck={false}
      />

      <div className="actions">
        <button type="button" className="btn btn-primary" onClick={handleExecute}>
          Execute
        </button>
        <button type="button" className="btn" onClick={() => setSource("")}>
          Clear
        </button>
      </div>

      <div className="status">{status}</div>
    </main>
  );
}
