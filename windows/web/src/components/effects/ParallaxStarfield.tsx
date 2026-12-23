"use client";

import { useEffect, useRef } from "react";
import Image from "next/image";
import MilkyWayCanvas from "@/components/effects/MilkyWayCanvas";

export default function ParallaxStarfield() {
  const wrapRef = useRef<HTMLDivElement | null>(null);
  const imgRef = useRef<HTMLImageElement | null>(null);

  useEffect(() => {
    const wrap = wrapRef.current;
    const img = imgRef.current;
    if (!wrap || !img) return;
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    let raf = 0;
    const state = { x: 0, y: 0, tx: 0, ty: 0 };

    const onMove = (e: MouseEvent) => {
      const rect = wrap.getBoundingClientRect();
      const inside =
        e.clientX >= rect.left &&
        e.clientX <= rect.right &&
        e.clientY >= rect.top &&
        e.clientY <= rect.bottom;
      if (!inside) {
        state.tx = 0;
        state.ty = 0;
        return;
      }
      const nx = (e.clientX - rect.left) / Math.max(1, rect.width) - 0.5;
      const ny = (e.clientY - rect.top) / Math.max(1, rect.height) - 0.5;
      state.tx = nx * 24;
      state.ty = ny * 16;
    };

    const onLeave = () => {
      state.tx = 0;
      state.ty = 0;
    };

    const tick = () => {
      state.x += (state.tx - state.x) * 0.06;
      state.y += (state.ty - state.y) * 0.06;
      img.style.transform = `translate3d(${state.x.toFixed(2)}px, ${state.y.toFixed(2)}px, 0) scale(1.12)`;
      raf = requestAnimationFrame(tick);
    };

    window.addEventListener("mousemove", onMove, { passive: true });
    window.addEventListener("mouseleave", onLeave, { passive: true });
    raf = requestAnimationFrame(tick);

    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("mouseleave", onLeave);
    };
  }, []);

  return (
    <div ref={wrapRef} aria-hidden="true" className="pointer-events-none absolute inset-0 overflow-hidden">
      <Image
        ref={imgRef}
        src="https://cdn.troojin.com/aetheric/images/starfield.webp"
        alt=""
        fill
        sizes="100vw"
        style={{ transform: "scale(1.12)" }}
        className="absolute inset-0 h-full w-full object-cover opacity-40 will-change-transform"
      />
      <MilkyWayCanvas transparentBg showMilkyWay={false} followMouse />
    </div>
  );
}