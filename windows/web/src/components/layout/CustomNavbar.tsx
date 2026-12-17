"use client";

import type { MouseEvent } from "react";

declare global {
  interface Window {
    chrome?: {
      webview?: {
        postMessage: (message: unknown) => void;
      };
    };
  }
}

function postHostMessage(type: string) {
  try {
    window.chrome?.webview?.postMessage({ type });
  } catch {
  }
}

export default function CustomNavbar() {
  const handleDrag = (e: MouseEvent<HTMLElement>) => {
    if (e.button !== 0) return;
    postHostMessage("window:drag");
  };

  return (
    <header
      onMouseDown={handleDrag}
      className="fixed top-0 left-0 right-0 z-50 flex h-11 select-none items-center justify-between border-b border-white/[0.08] bg-white/[0.03] px-4 backdrop-blur-2xl"
    >
      <div className="flex items-center gap-2">
        <img
          src="/aetheric-icon.png"
          alt=""
          className="h-5 w-5 rounded-md object-contain"
          draggable={false}
        />
        <span className="text-[13px] font-medium tracking-[-0.01em] text-white/90">
          Aetheric
        </span>
      </div>

      <div
        className="flex items-center gap-1.5"
        onMouseDown={(e) => e.stopPropagation()}
      >
        <button
          type="button"
          aria-label="Minimize"
          onClick={() => postHostMessage("window:minimize")}
          className="inline-flex h-7 w-7 items-center justify-center rounded-lg text-white/60 transition-all duration-150 hover:bg-white/10 hover:text-white active:scale-95"
        >
          <svg viewBox="0 0 12 12" className="h-3 w-3" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round">
            <line x1="2.5" y1="6" x2="9.5" y2="6" />
          </svg>
        </button>

        <button
          type="button"
          aria-label="Close"
          onClick={() => postHostMessage("window:close")}
          className="inline-flex h-7 w-7 items-center justify-center rounded-lg text-white/60 transition-all duration-150 hover:bg-red-500/25 hover:text-white active:scale-95"
        >
          <svg viewBox="0 0 12 12" className="h-3 w-3" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round">
            <line x1="2.75" y1="2.75" x2="9.25" y2="9.25" />
            <line x1="9.25" y1="2.75" x2="2.75" y2="9.25" />
          </svg>
        </button>
      </div>
    </header>
  );
}