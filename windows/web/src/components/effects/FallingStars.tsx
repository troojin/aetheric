"use client";

import { useEffect, useRef } from "react";

interface Comet {
  x: number;
  y: number;
  r: number;
  vx: number;
  vy: number;
  alpha: number;
  tail: number;
}

interface FallingStarsProps {
  maxYRatio?: number;
}

export default function FallingStars({ maxYRatio = 0.72 }: FallingStarsProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    let raf = 0;
    let w = 0;
    let h = 0;
    const comets: Comet[] = [];
    let nextSpawnAt = performance.now() + 600;

    const resize = () => {
      const parent = canvas.parentElement;
      if (!parent) return;
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      w = parent.clientWidth;
      h = parent.clientHeight;
      canvas.width = w * dpr;
      canvas.height = h * dpr;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    };

    const spawnComet = (): Comet => {
      const speed = 7.5 + Math.random() * 4.0;
      const angle = Math.PI * (0.58 + Math.random() * 0.14);
      return {
        x: Math.random() * ((w || 1200) + 180),
        y: -20,
        r: 1.3 + Math.random() * 0.7,
        vx: Math.cos(angle) * speed,
        vy: Math.sin(angle) * speed,
        alpha: 0.65 + Math.random() * 0.3,
        tail: 52 + Math.random() * 40,
      };
    };

    resize();

    const tick = (now: number) => {
      ctx.clearRect(0, 0, w, h);

      if (now >= nextSpawnAt) {
        if (comets.length < 2) {
          comets.push(spawnComet());
        }
        nextSpawnAt = now + 4500 + Math.random() * 1500;
      }

      for (let i = comets.length - 1; i >= 0; i--) {
        const c = comets[i];
        c.x += c.vx;
        c.y += c.vy;

        const maxY = h * maxYRatio;
        const fadeStart = maxY * 0.68;
        const horizonFade =
          c.y > fadeStart ? Math.max(0, 1 - (c.y - fadeStart) / Math.max(1, maxY - fadeStart)) : 1;

        const len = Math.hypot(c.vx, c.vy) || 1;
        const tx = c.x - (c.vx / len) * c.tail;
        const ty = c.y - (c.vy / len) * c.tail;

        const a = c.alpha * horizonFade;
        const grad = ctx.createLinearGradient(c.x, c.y, tx, ty);
        grad.addColorStop(0, `rgba(255,255,255,${a})`);
        grad.addColorStop(0.25, `rgba(255,255,255,${a * 0.45})`);
        grad.addColorStop(1, "rgba(255,255,255,0)");

        ctx.strokeStyle = grad;
        ctx.lineWidth = c.r;
        ctx.lineCap = "round";
        ctx.beginPath();
        ctx.moveTo(c.x, c.y);
        ctx.lineTo(tx, ty);
        ctx.stroke();

        ctx.fillStyle = `rgba(255,255,255,${Math.min(1, a + 0.15 * horizonFade)})`;
        ctx.beginPath();
        ctx.arc(c.x, c.y, c.r * 0.95, 0, Math.PI * 2);
        ctx.fill();

        if (c.y > maxY + 10 || c.x < -120) {
          comets.splice(i, 1);
        }
      }
      raf = requestAnimationFrame(tick);
    };

    window.addEventListener("resize", resize);
    raf = requestAnimationFrame(tick);
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("resize", resize);
    };
  }, [maxYRatio]);

  return (
    <canvas
      ref={canvasRef}
      aria-hidden="true"
      className="pointer-events-none absolute inset-0 h-full w-full"
    />
  );
}
