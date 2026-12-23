"use client";

import { useCallback, useEffect, useState } from "react";

declare global {
  interface Window {
    chrome?: { webview?: { postMessage: (m: unknown) => void; addEventListener: (t: string, f: (e: { data: unknown }) => void) => void; removeEventListener: (t: string, f: (e: { data: unknown }) => void) => void } };
  }
}

export function useLocal<T>(key: string, init: T) {
  const [v, setV] = useState<T>(init);
  const [ready, setReady] = useState(false);
  useEffect(() => {
    try {
      const raw = localStorage.getItem(key);
      if (raw !== null) setV(JSON.parse(raw));
    } catch {}
    setReady(true);
  }, [key]);
  const set = useCallback(
    (n: T | ((p: T) => T)) => {
      setV((p) => {
        const x = typeof n === "function" ? (n as (p: T) => T)(p) : n;
        try {
          localStorage.setItem(key, JSON.stringify(x));
        } catch {}
        return x;
      });
    },
    [key]
  );
  return [v, set, ready] as const;
}

export function post(type: string, extra: Record<string, unknown> = {}) {
  try {
    window.chrome?.webview?.postMessage({ type, ...extra });
  } catch {}
}

export const API = "https://api.aethericed.xyz";

export function deviceId() {
  let d = localStorage.getItem("aetheric-device-id");
  if (!d) {
    d = crypto.randomUUID();
    localStorage.setItem("aetheric-device-id", d);
  }
  return d;
}
