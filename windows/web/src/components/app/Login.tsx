"use client";

import Image from "next/image";
import { useCallback, useEffect, useRef, useState } from "react";
import FallingStars from "@/components/effects/FallingStars";
import { siteConfig } from "@/lib/config";
import { API, deviceId, post } from "./store";

export default function Login({ onDone }: { onDone: (token: string, name?: string) => void }) {
  const [msg, setMsg] = useState("");
  const [wait, setWait] = useState(false);
  const timer = useRef<ReturnType<typeof setInterval> | null>(null);
  const busy = useRef(false);

  const stop = useCallback(() => {
    if (timer.current) clearInterval(timer.current);
    timer.current = null;
    setWait(false);
  }, []);

  useEffect(() => stop, [stop]);

  const open = () => {
    const t = Array.from(crypto.getRandomValues(new Uint8Array(12)), (b) => b.toString(16).padStart(2, "0")).join("").toUpperCase();
    post("openUrl", { url: `${API}/auth/discord?device_id=${encodeURIComponent(deviceId())}&mode=app&ticket=${t}` });
    setWait(true);
    setMsg("Finish signing in in your browser");
    const t0 = Date.now();
    if (timer.current) clearInterval(timer.current);
    timer.current = setInterval(async () => {
      if (Date.now() - t0 > 3e5) {
        stop();
        return setMsg("Timed out, try again");
      }
      if (busy.current) return;
      busy.current = true;
      try {
        const r = await fetch(`${API}/auth/exchange`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: t }) });
        const d = await r.json().catch(() => ({}));
        if (r.ok && d.token) {
          stop();
          onDone(d.token, d.username);
        }
      } catch {}
      busy.current = false;
    }, 2000);
  };

  return (
    <main className="relative flex h-screen items-center justify-center overflow-hidden px-6 pt-11">
      <div
        aria-hidden="true"
        style={{ maskImage: "linear-gradient(to bottom, black 0%, black 60%, transparent 100%)", WebkitMaskImage: "linear-gradient(to bottom, black 0%, black 60%, transparent 100%)" }}
        className="pointer-events-none absolute inset-0 overflow-hidden"
      >
        <Image src="https://cdn.troojin.com/aetheric/images/milky-way.webp" alt="" fill priority sizes="100vw" className="galaxy-drift object-cover object-center opacity-60" />
        <div className="absolute inset-0 bg-black/35" />
        <FallingStars maxYRatio={0.85} />
      </div>
      <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(ellipse_at_center,transparent_30%,rgba(4,4,4,0.8)_100%)]" />

      <div className="hero-enter relative z-10 flex w-full max-w-sm flex-col items-center rounded-3xl border border-white/[0.08] bg-white/[0.02] px-8 py-9 text-center backdrop-blur-sm">
        <img src="/aetheric-icon.png" alt="" className="h-12 w-12 rounded-2xl object-contain" draggable={false} />
        <h1 className="mt-4 text-3xl font-medium tracking-[-0.035em]">Welcome to Aetheric</h1>
        <p className="mt-2 text-sm leading-relaxed text-white/60">Sign in with Discord to continue.</p>

        <button onClick={open} disabled={wait} className="mt-6 inline-flex h-11 w-full items-center justify-center rounded-2xl bg-white text-sm font-medium text-black transition-all duration-300 ease-[cubic-bezier(0.16,1,0.3,1)] hover:scale-[1.02] hover:bg-white/85 active:scale-[0.97] disabled:opacity-70">
          {wait ? "Waiting for Discord…" : "Continue with Discord"}
        </button>
        <p className="mt-3 h-4 text-xs text-white/45">{msg}</p>
        <p className="mt-3 text-xs text-white/30">v{siteConfig.version}</p>
      </div>
    </main>
  );
}
