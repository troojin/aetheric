"use client";

import Image from "next/image";
import { useCallback, useEffect, useRef, useState } from "react";
import Clients, { type Client, type Ver } from "./Clients";
import Hub, { type Saved } from "./Hub";
import Ico from "./ico";
import { post, useLocal } from "./store";
import { mark, pull } from "./sync";

type Tab = { id: number; name: string; code: string };
type Line = { t: string; k: "info" | "warn" | "err"; m: string };

const NAV = [
  { id: "editor", label: "Editor", ic: "code" },
  { id: "scripts", label: "Scripts", ic: "library" },
  { id: "clients", label: "Clients", ic: "monitor" },
  { id: "console", label: "Console", ic: "terminal" },
] as const;

const btn = "inline-flex h-10 items-center justify-center gap-2 rounded-xl px-4 text-[13px] font-medium transition-all duration-200 active:scale-[0.96]";
const solid = `${btn} bg-white text-black hover:bg-white/85`;
const ghost = `${btn} border border-white/[0.12] text-white/90 hover:border-white/30 hover:bg-white/[0.04]`;
const now = () => new Date().toLocaleTimeString([], { hour12: false });
const blank: Tab[] = [{ id: 1, name: "Script 1", code: "" }];

export default function Shell({ name, onLogout }: { name: string; onLogout: () => void }) {
  const [view, setView] = useState<(typeof NAV)[number]["id"]>("editor");
  const [saved, setSaved] = useLocal<Saved[]>("aetheric-menu-scripts", []);
  const [tabs, setTabs] = useLocal<Tab[]>("aetheric-exec-tabs", blank);
  const [cur, setCur] = useState(1);
  const [clients, setClients] = useState<Client[]>([]);
  const [vers, setVers] = useState<Ver[]>([]);
  const [latest, setLatest] = useState<string | null>(null);
  const [target, setTarget] = useLocal<number>("aetheric-pc-target", 0);
  const [lines, setLines] = useState<Line[]>([]);
  const [toast, setToast] = useState("");
  const tt = useRef<ReturnType<typeof setTimeout> | null>(null);

  const say = useCallback((m: string) => {
    setToast(m);
    if (tt.current) clearTimeout(tt.current);
    tt.current = setTimeout(() => setToast(""), 1800);
  }, []);
  const log = useCallback((m: string, k: Line["k"] = "info") => setLines((l) => [...l.slice(-299), { t: now(), k, m }]), []);

  useEffect(() => {
    const h = (e: { data: unknown }) => {
      const d = e.data as { status?: string; log?: string; level?: Line["k"]; clients?: Client[]; versions?: Ver[]; current?: string | null } | null;
      if (d?.clients) setClients(d.clients);
      if (d?.versions) { setVers(d.versions); setLatest(d.current ?? null); }
      if (d?.status) log(d.status);
      if (d?.log) log(d.log, d.level || "info");
    };
    window.chrome?.webview?.addEventListener("message", h);
    post("ready");
    pull((k, v) => (k === "scripts" ? setSaved(v as Saved[]) : setTabs(v as Tab[])));
    return () => window.chrome?.webview?.removeEventListener("message", h);
  }, [log, setSaved, setTabs]);

  useEffect(() => {
    if (view !== "clients") return;
    post("clients");
    post("versions");
    const t = setInterval(() => post("clients"), 3000);
    return () => clearInterval(t);
  }, [view]);

  useEffect(() => {
    if (tabs.length && !tabs.find((t) => t.id === cur)) setCur(tabs[0].id);
  }, [tabs, cur]);

  const tab = tabs.find((t) => t.id === cur) || tabs[0] || blank[0];

  const editTabs = (f: (t: Tab[]) => Tab[]) => {
    setTabs(f);
    mark("tabs");
  };
  const editSaved = (f: (s: Saved[]) => Saved[]) => {
    setSaved(f);
    mark("scripts");
  };

  const run = (code: string, label: string) => {
    if (!code.trim()) return say("Nothing to execute");
    log(`Executing ${label}`);
    post("execute", { source: code, pid: target || undefined });
  };

  const addTab = (n = "", c = "") => {
    const id = Math.max(0, ...tabs.map((t) => t.id)) + 1;
    editTabs((t) => [...t, { id, name: n || `Script ${id}`, code: c }]);
    setCur(id);
  };

  return (
    <div className="relative flex h-screen pt-11 text-white">
      <div aria-hidden="true" className="pointer-events-none absolute inset-0 overflow-hidden">
        <Image src="https://cdn.troojin.com/aetheric/images/milky-way.webp" alt="" fill sizes="100vw" className="object-cover object-center opacity-[0.12]" />
        <div className="absolute inset-0 bg-[radial-gradient(ellipse_at_top,transparent_10%,rgba(4,4,4,0.9)_100%)]" />
      </div>
      <aside className="relative z-10 flex w-[184px] shrink-0 flex-col border-r border-white/[0.05] p-3">
        <nav className="flex flex-col gap-1">
          {NAV.map((n) => (
            <button key={n.id} onClick={() => setView(n.id)} className={`flex h-10 items-center gap-3 rounded-xl px-3 text-[13px] font-medium transition-colors ${view === n.id ? "bg-white/[0.07] text-white" : "text-white/45 hover:bg-white/[0.03] hover:text-white"}`}>
              <Ico n={n.ic} className="h-[17px] w-[17px]" />
              {n.label}
            </button>
          ))}
        </nav>
        <button onClick={onLogout} title="Sign out" className="mt-auto flex h-10 items-center gap-3 rounded-xl px-3 text-left text-[12px] text-white/40 transition-colors hover:bg-white/[0.05] hover:text-white">
          <Ico n="out" className="h-4 w-4 shrink-0" />
          <span className="truncate">{name || "Sign out"}</span>
        </button>
      </aside>

      <main key={view} className="hero-enter relative z-10 min-w-0 flex-1 px-7 py-6">
        {view === "editor" && (
          <div className="flex h-full flex-col">
            <div className="mb-3 flex items-center gap-2">
              <div className="flex min-w-0 flex-1 items-center gap-1.5 overflow-x-auto">
                {tabs.map((t) => (
                  <div key={t.id} className={`flex h-8 shrink-0 items-center gap-2 rounded-lg px-3 text-[12px] transition-colors ${t.id === tab.id ? "bg-white/[0.07]" : "text-white/45 hover:text-white"}`}>
                    {t.id === tab.id ? <input value={t.name} onChange={(e) => editTabs((l) => l.map((x) => (x.id === t.id ? { ...x, name: e.target.value } : x)))} className="w-20 bg-transparent outline-none" /> : <button onClick={() => setCur(t.id)}>{t.name}</button>}
                    <button onClick={() => (tabs.length === 1 ? editTabs(() => blank) : editTabs((l) => l.filter((x) => x.id !== t.id)))} className="text-white/30 hover:text-white">
                      <Ico n="x" className="h-3 w-3" />
                    </button>
                  </div>
                ))}
                <button onClick={() => addTab()} className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg text-white/45 hover:text-white">
                  <Ico n="plus" />
                </button>
              </div>
              <button
                className={ghost}
                onClick={() => {
                  if (!tab.code.trim()) return say("Nothing to save");
                  editSaved((s) => [{ id: `pc-${Date.now()}`, name: tab.name, code: tab.code }, ...s]);
                  say("Saved");
                }}
              >
                <Ico n="save" /> Save
              </button>
              <button className={solid} onClick={() => run(tab.code, tab.name)}>
                <Ico n="play" className="h-3.5 w-3.5" /> Execute
              </button>
            </div>
            <textarea
              value={tab.code}
              onChange={(e) => editTabs((l) => l.map((x) => (x.id === tab.id ? { ...x, code: e.target.value } : x)))}
              spellCheck={false}
              wrap="off"
              placeholder="-- write your script here"
              className="min-h-0 flex-1 resize-none rounded-2xl border border-white/[0.07] bg-white/[0.012] p-5 font-mono text-[13px] leading-relaxed text-white/90 outline-none transition-colors placeholder:text-white/25 focus:border-white/20"
            />
          </div>
        )}

        {view === "scripts" && (
          <Hub
            saved={saved}
            onSave={(s) => {
              editSaved((l) => [s, ...l]);
              say("Saved");
            }}
            onRun={run}
            onOpen={(s) => {
              addTab(s.name, s.code);
              setView("editor");
            }}
            onRemove={(s) => editSaved((l) => l.filter((x) => x !== s))}
          />
        )}

        {view === "clients" && <Clients list={clients} target={target} setTarget={setTarget} versions={vers} latest={latest} launch={(id) => { post("launch", { id }); say("Launching Roblox"); }} getRoblox={() => post("openUrl", { url: "https://www.roblox.com/download" })} refresh={() => { post("clients"); post("versions"); }} />}

        {view === "console" && (
          <div className="flex h-full flex-col">
            <div className="mb-3 flex justify-end">
              <button className={ghost} onClick={() => setLines([])}>
                <Ico n="eraser" /> Clear
              </button>
            </div>
            <div className="min-h-0 flex-1 overflow-y-auto rounded-2xl border border-white/[0.07] bg-white/[0.012] p-5 font-mono text-[12px] leading-6">
              {lines.length === 0 && <div className="text-white/30">No output</div>}
              {lines.map((l, i) => (
                <div key={i} className={l.k === "err" ? "text-red-400" : l.k === "warn" ? "text-amber-300" : "text-white/75"}>
                  <span className="mr-3 text-white/25">{l.t}</span>
                  {l.m}
                </div>
              ))}
            </div>
          </div>
        )}
      </main>

      <div className={`pointer-events-none fixed bottom-5 left-1/2 z-50 -translate-x-1/2 rounded-full border border-white/10 bg-black/60 px-4 py-2 text-[13px] backdrop-blur-md transition-all duration-300 ${toast ? "translate-y-0 opacity-100" : "translate-y-3 opacity-0"}`}>{toast}</div>
    </div>
  );
}
