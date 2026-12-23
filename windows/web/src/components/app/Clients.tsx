"use client";

import Ico from "./ico";

export type Client = { pid: number; title: string; started: string; mem: number };
export type Ver = { id: string; src: string; date: string };

const ago = (iso: string) => {
  const m = Math.max(0, Math.floor((Date.now() - new Date(iso).getTime()) / 60000));
  return m < 1 ? "just now" : m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
};

type P = { list: Client[]; target: number; setTarget: (n: number) => void; refresh: () => void; versions: Ver[]; latest: string | null; launch: (id: string) => void; getRoblox: () => void };

const btn = "inline-flex h-8 items-center rounded-lg bg-white px-3.5 text-[12px] font-semibold text-black transition-transform active:scale-[0.96]";

export default function Clients({ list, target, setTarget, refresh, versions, latest, launch, getRoblox }: P) {
  const has = !!latest && versions.some((v) => v.id === latest);
  return (
    <div className="flex h-full flex-col">
      <div className="mb-5 flex items-center justify-between">
        <div>
          <h2 className="text-xl font-medium tracking-[-0.03em]">Clients</h2>
          <p className="mt-0.5 text-[12px] text-white/40">{list.length ? `${list.length} Roblox ${list.length === 1 ? "client" : "clients"} running` : "Open Roblox to see it here"}</p>
        </div>
        <button onClick={refresh} className="inline-flex h-10 items-center gap-2 rounded-xl border border-white/[0.12] px-4 text-[13px] font-medium text-white/90 transition-all hover:border-white/30 hover:bg-white/[0.04] active:scale-[0.96]">
          <Ico n="refresh" /> Refresh
        </button>
      </div>

      <div className="min-h-0 flex-1 overflow-y-auto">
        <div className="mb-5">
          <div className="mb-2 text-[11px] font-medium uppercase tracking-[0.08em] text-white/35">Roblox version</div>
          <div className="flex flex-col gap-2">
            {latest && (
              <div className="flex items-center gap-3 rounded-xl border border-white/[0.07] p-3">
                <div className="min-w-0 flex-1">
                  <div className="truncate text-[13px] font-medium">{latest}</div>
                  <div className="text-[11px] text-white/40">{has ? "Installed" : "Update needed"}</div>
                </div>
                {has ? <button className={btn} onClick={() => launch(latest)}>Launch</button> : <button className={btn} onClick={getRoblox}>Update</button>}
              </div>
            )}
            {versions.filter((v) => v.id !== latest).map((v) => (
              <div key={v.id} className="flex items-center gap-3 rounded-xl border border-white/[0.07] p-3">
                <div className="min-w-0 flex-1">
                  <div className="truncate text-[13px] font-medium">{v.id}</div>
                  <div className="text-[11px] text-white/40">{v.src} · {latest ? "Outdated" : "Installed"}</div>
                </div>
                <button className={btn} onClick={() => launch(v.id)}>Launch</button>
              </div>
            ))}
            {!latest && versions.length === 0 && <div className="text-[12px] text-white/35">No Roblox install found</div>}
          </div>
        </div>
        <div className="mb-2 text-[11px] font-medium uppercase tracking-[0.08em] text-white/35">Running</div>
        {list.length === 0 ? (
          <div className="flex flex-col items-center justify-center gap-3 py-10 text-center text-white/35">
            <Ico n="monitor" className="h-8 w-8" />
            <p className="text-[13px]">No Roblox client found</p>
          </div>
        ) : (
          <div className="flex flex-col gap-2">
            <button onClick={() => setTarget(0)} className={`flex items-center justify-between rounded-xl border p-3 text-left transition-colors ${target === 0 ? "border-white/25 bg-white/[0.05]" : "border-white/[0.07] hover:border-white/15"}`}>
              <span className="text-[13px] font-medium">All clients</span>
              <span className="text-[11px] text-white/40">{target === 0 ? "Selected" : ""}</span>
            </button>
            {list.map((c) => (
              <button key={c.pid} onClick={() => setTarget(c.pid)} className={`flex items-center gap-3 rounded-xl border p-3 text-left transition-colors ${target === c.pid ? "border-white/25 bg-white/[0.05]" : "border-white/[0.07] hover:border-white/15"}`}>
                <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-white/[0.05] text-white/60">
                  <Ico n="monitor" className="h-4 w-4" />
                </div>
                <div className="min-w-0 flex-1">
                  <div className="truncate text-[13px] font-medium">{c.title || "Roblox"}</div>
                  <div className="text-[11px] text-white/40">
                    PID {c.pid} · {c.mem} MB · {ago(c.started)}
                  </div>
                </div>
                <span className="text-[11px] text-white/40">{target === c.pid ? "Selected" : ""}</span>
              </button>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
