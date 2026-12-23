"use client";

import { useEffect, useRef, useState } from "react";
import Ico from "./ico";

export type Saved = { id?: string; name: string; code: string; slug?: string; game?: string; gameImg?: string; universal?: boolean };
type Item = { id: string; name: string; game: string; img: string; views: number; verified: boolean; key: boolean; patched: boolean; code: string; slug: string; universal: boolean };

const SB = "https://scriptblox.com";
const abs = (u?: string) => (!u ? "" : /^https?:/.test(u) ? u : SB + (u.startsWith("/") ? "" : "/") + u);

export default function Hub({ saved, onSave, onRun, onOpen, onRemove }: { saved: Saved[]; onSave: (s: Saved) => void; onRun: (c: string, n: string) => void; onOpen: (s: Saved) => void; onRemove: (s: Saved) => void }) {
  const [mode, setMode] = useState<"hub" | "saved">("hub");
  const [q, setQ] = useState("");
  const [items, setItems] = useState<Item[]>([]);
  const [page, setPage] = useState(1);
  const [more, setMore] = useState(true);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const req = useRef(0);
  const box = useRef<HTMLDivElement>(null);

  const load = async (p: number, query: string, reset: boolean) => {
    const id = ++req.current;
    setBusy(true);
    setErr("");
    try {
      const u = new URL(SB + (query ? "/api/script/search" : "/api/script/fetch"));
      u.searchParams.set("max", "20");
      u.searchParams.set("page", String(p));
      if (query) u.searchParams.set("q", query);
      const r = await fetch(u);
      const j = await r.json();
      if (id !== req.current) return;
      if (!j.result) throw new Error("bad");
      const list: Item[] = (j.result.scripts || []).map((x: Record<string, any>) => ({
        id: x._id || x.slug,
        name: x.title || "Untitled",
        game: x.game?.name || "",
        img: abs(x.game?.imageUrl),
        views: Number(x.views) || 0,
        verified: !!x.verified,
        key: !!x.key,
        patched: !!x.isPatched,
        code: x.script || "",
        slug: x.slug || "",
        universal: !!x.isUniversal,
      }));
      setItems((o) => (reset ? list : [...o, ...list.filter((n) => !o.some((m) => m.id === n.id))]));
      setPage(p);
      setMore(p < (Number(j.result.totalPages) || 1));
    } catch {
      if (id === req.current) setErr("Couldn't load scripts");
    }
    if (id === req.current) setBusy(false);
  };

  useEffect(() => {
    if (mode !== "hub") return;
    const t = setTimeout(() => load(1, q.trim(), true), q ? 350 : 0);
    return () => clearTimeout(t);
  }, [q, mode]);

  const onScroll = () => {
    const el = box.current;
    if (el && mode === "hub" && !busy && more && el.scrollHeight - el.scrollTop - el.clientHeight < 400) load(page + 1, q.trim(), false);
  };

  const has = (i: Item) => saved.some((s) => s.id === i.id);
  const shown = mode === "saved" ? saved.filter((s) => s.name.toLowerCase().includes(q.toLowerCase())) : items;

  return (
    <div className="flex h-full flex-col">
      <div className="mb-5 flex items-center gap-3">
        <div className="flex rounded-xl border border-white/[0.07] p-1">
          {(["hub", "saved"] as const).map((m) => (
            <button key={m} onClick={() => setMode(m)} className={`h-8 rounded-lg px-4 text-[13px] font-medium capitalize transition-colors ${mode === m ? "bg-white text-black" : "text-white/55 hover:text-white"}`}>
              {m === "hub" ? "Hub" : `Saved${saved.length ? ` · ${saved.length}` : ""}`}
            </button>
          ))}
        </div>
        <div className="relative min-w-0 flex-1">
          <Ico n="search" className="absolute left-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-white/35" />
          <input value={q} onChange={(e) => setQ(e.target.value)} placeholder={mode === "hub" ? "Search ScriptBlox" : "Search saved"} className="h-10 w-full rounded-xl border border-white/[0.08] bg-transparent pl-10 pr-4 text-[13px] outline-none transition-colors placeholder:text-white/30 focus:border-white/30" />
        </div>
      </div>

      <div ref={box} onScroll={onScroll} className="min-h-0 flex-1 overflow-y-auto pr-1">
        <div className="grid grid-cols-2 gap-2 xl:grid-cols-3">
          {shown.map((s, n) => {
            const h = mode === "hub" ? (s as Item) : null;
            const sv = mode === "saved" ? (s as Saved) : null;
            const name = s.name;
            const code = s.code;
            const sub = h ? h.game || (h.universal ? "Universal" : "") : sv?.game || "";
            const img = h ? h.img : sv?.gameImg;
            return (
              <div key={(h?.id || sv?.id || name) + n} className="group flex flex-col gap-2 rounded-xl border border-white/[0.07] bg-white/[0.015] p-3 transition-all duration-300 ease-[cubic-bezier(0.16,1,0.3,1)] hover:-translate-y-0.5 hover:border-white/20 hover:bg-white/[0.03]">
                <div className="flex items-center gap-2.5">
                  {img ? <img src={img} alt="" loading="lazy" className="h-8 w-8 shrink-0 rounded-md object-cover" /> : <div className="h-8 w-8 shrink-0 rounded-md bg-white/[0.06]" />}
                  <div className="min-w-0">
                    <div className="truncate text-[13px] font-medium">{name}</div>
                    <div className="truncate text-[11px] text-white/40">{sub || "—"}</div>
                  </div>
                </div>
                {h && (h.verified || h.key || h.patched) && (
                  <div className="flex gap-1.5 text-[10px] uppercase tracking-wider">
                    {h.verified && <span className="rounded-md bg-white/[0.07] px-1.5 py-0.5 text-white/70">Verified</span>}
                    {h.key && <span className="rounded-md bg-white/[0.07] px-1.5 py-0.5 text-white/70">Key</span>}
                    {h.patched && <span className="rounded-md bg-white/[0.07] px-1.5 py-0.5 text-white/50">Patched</span>}
                  </div>
                )}
                <div className="mt-auto flex gap-2">
                  <button onClick={() => onRun(code, name)} className="inline-flex h-7 flex-1 items-center justify-center gap-1.5 rounded-lg bg-white text-[12px] font-medium text-black transition-all hover:bg-white/85 active:scale-[0.96]">
                    <Ico n="play" className="h-3 w-3" /> Run
                  </button>
                  {h ? (
                    <button disabled={has(h)} onClick={() => onSave({ id: h.id, name: h.name, code: h.code, slug: h.slug, game: h.game, gameImg: h.img, universal: h.universal })} className="inline-flex h-7 w-7 items-center justify-center rounded-lg border border-white/[0.12] text-white/70 transition-all hover:border-white/40 hover:text-white active:scale-[0.96] disabled:opacity-35">
                      <Ico n="bookmark" className="h-3.5 w-3.5" />
                    </button>
                  ) : (
                    <>
                      <button onClick={() => onOpen(sv!)} className="inline-flex h-7 w-7 items-center justify-center rounded-lg border border-white/[0.12] text-white/70 transition-all hover:border-white/40 hover:text-white active:scale-[0.96]">
                        <Ico n="pencil" className="h-3.5 w-3.5" />
                      </button>
                      <button onClick={() => onRemove(sv!)} className="inline-flex h-7 w-7 items-center justify-center rounded-lg border border-white/[0.12] text-white/70 transition-all hover:border-white/40 hover:text-white active:scale-[0.96]">
                        <Ico n="trash" className="h-3.5 w-3.5" />
                      </button>
                    </>
                  )}
                </div>
              </div>
            );
          })}
        </div>
        {busy && <div className="py-6 text-center text-[12px] text-white/40">Loading…</div>}
        {err && (
          <div className="py-6 text-center text-[12px] text-white/50">
            {err} · <button className="underline" onClick={() => load(page, q.trim(), items.length === 0)}>Retry</button>
          </div>
        )}
        {!busy && !err && shown.length === 0 && <div className="py-16 text-center text-[13px] text-white/40">{mode === "saved" ? "Nothing saved yet — save scripts from the Hub" : "No scripts found"}</div>}
      </div>
    </div>
  );
}
