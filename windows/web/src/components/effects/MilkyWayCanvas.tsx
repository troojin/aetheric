"use client";

import { useEffect, useRef } from "react";

interface Star {
  x: number;
  y: number;
  bx: number;
  by: number;
  r: number;
  alpha: number;
  depth: number;
  color: string;
  twinklePhase: number;
  twinkleSpeed: number;
  wx: number;
  wy: number;
  wvx: number;
  wvy: number;
}

interface MilkyWayCanvasProps {
  transparentBg?: boolean;
  skyClipRatio?: number;
  opacity?: number;
  showMilkyWay?: boolean;
  followMouse?: boolean;
  autoDrift?: boolean;
  idleWander?: boolean;
}

export default function MilkyWayCanvas({
  transparentBg = false,
  skyClipRatio = 1,
  opacity = 1,
  showMilkyWay = true,
  followMouse = true,
  autoDrift = false,
  idleWander = true,
}: MilkyWayCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    let raf = 0;
    let w = 0;
    let h = 0;
    let dpr = 1;
    let stars: Star[] = [];
    let nebulaCanvas: HTMLCanvasElement | null = null;
    let lastMove = 0;
    let idleAmt = 0;

    const mouse = { x: 0.5, y: 0.5, tx: 0.5, ty: 0.5, active: false };

    const seeded = (seed: number) => {
      let s = seed % 2147483647;
      if (s <= 0) s += 2147483646;
      return () => {
        s = (s * 16807) % 2147483647;
        return (s - 1) / 2147483646;
      };
    };

    const buildScene = () => {
      const parent = canvas.parentElement;
      if (!parent) return;
      dpr = Math.min(window.devicePixelRatio || 1, 2);
      w = parent.clientWidth;
      h = parent.clientHeight;
      canvas.width = Math.max(1, Math.floor(w * dpr));
      canvas.height = Math.max(1, Math.floor(h * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

      const rand = seeded(4219);

      if (showMilkyWay) {
        const off = document.createElement("canvas");
        off.width = Math.max(1, Math.floor(w * 1.15));
        off.height = Math.max(1, Math.floor(h * 1.15));
        const octx = off.getContext("2d");
        if (octx) {
          const ow = off.width;
          const oh = off.height;

          if (!transparentBg) {
            octx.fillStyle = "#010103";
            octx.fillRect(0, 0, ow, oh);
          }

          const drawBandPuff = (
            cx: number,
            cy: number,
            rx: number,
            ry: number,
            rot: number,
            stops: [number, string][]
          ) => {
            octx.save();
            octx.translate(cx, cy);
            octx.rotate(rot);
            octx.scale(1, ry / rx);
            const g = octx.createRadialGradient(0, 0, 0, 0, 0, rx);
            for (const [pos, col] of stops) {
              g.addColorStop(pos, col);
            }
            octx.fillStyle = g;
            octx.beginPath();
            octx.arc(0, 0, rx, 0, Math.PI * 2);
            octx.fill();
            octx.restore();
          };

          const bandAngle = Math.atan2(oh * 0.92, ow * 0.85);

          for (let i = 0; i < 28; i++) {
            const t = i / 27;
            const bx = ow * (0.14 + t * 0.80) + (rand() - 0.5) * ow * 0.05;
            const by = oh * (0.04 + t * 0.92) + (rand() - 0.5) * oh * 0.05;
            const distFromCore = Math.abs(t - 0.58);
            const coreBoost = Math.max(0, 1 - distFromCore * 2.5);
            const rad = ow * (0.11 + rand() * 0.1);

            drawBandPuff(bx, by, rad, rad * 0.42, bandAngle, [
              [0, `rgba(95, 108, 148, ${0.075 + coreBoost * 0.06})`],
              [0.45, `rgba(58, 66, 98, ${0.045 + coreBoost * 0.04})`],
              [1, "rgba(0, 0, 0, 0)"],
            ]);
          }

          drawBandPuff(ow * 0.58, oh * 0.56, ow * 0.22, oh * 0.22, bandAngle, [
            [0, "rgba(232, 205, 178, 0.34)"],
            [0.32, "rgba(186, 152, 132, 0.20)"],
            [0.65, "rgba(96, 82, 108, 0.08)"],
            [1, "rgba(0, 0, 0, 0)"],
          ]);

          drawBandPuff(ow * 0.44, oh * 0.42, ow * 0.14, oh * 0.12, bandAngle, [
            [0, "rgba(188, 196, 224, 0.16)"],
            [0.5, "rgba(110, 120, 158, 0.08)"],
            [1, "rgba(0, 0, 0, 0)"],
          ]);

          drawBandPuff(ow * 0.78, oh * 0.78, ow * 0.16, oh * 0.13, bandAngle, [
            [0, "rgba(145, 158, 202, 0.14)"],
            [0.55, "rgba(72, 82, 122, 0.06)"],
            [1, "rgba(0, 0, 0, 0)"],
          ]);

          for (let i = 0; i < 900; i++) {
            const t = rand();
            const spread = (rand() - 0.5) * 0.18;
            const sx = ow * (0.12 + t * 0.82) + spread * ow * 0.65;
            const sy = oh * (0.02 + t * 0.94) - spread * oh * 0.65;
            const sr = 0.35 + rand() * 0.75;
            const warm = Math.abs(t - 0.58) < 0.18 && rand() < 0.55;
            const alpha = 0.15 + rand() * 0.55;
            octx.fillStyle = warm
              ? `rgba(245, 225, 202, ${alpha})`
              : `rgba(215, 225, 255, ${alpha})`;
            octx.beginPath();
            octx.arc(sx, sy, sr, 0, Math.PI * 2);
            octx.fill();
          }

          if (!transparentBg) {
            for (let i = 0; i < 24; i++) {
              const t = 0.15 + (i / 23) * 0.72;
              const rx = ow * (0.14 + t * 0.78) + (rand() - 0.5) * ow * 0.04;
              const ry = oh * (0.04 + t * 0.90) + (rand() - 0.5) * oh * 0.03;
              const dr = ow * (0.045 + rand() * 0.045);
              drawBandPuff(rx, ry, dr, dr * 0.36, bandAngle + (rand() - 0.5) * 0.25, [
                [0, "rgba(2, 2, 5, 0.86)"],
                [0.55, "rgba(4, 4, 9, 0.52)"],
                [1, "rgba(0, 0, 0, 0)"],
              ]);
            }
          }

          nebulaCanvas = off;
        }
      } else {
        nebulaCanvas = null;
      }

      stars = [];
      const palette = ["#ffffff", "#dce8ff", "#fff0dc", "#c7d8ff"];
      const skyHeight = h * skyClipRatio;
      const count = Math.min(750, Math.max(350, Math.floor((w * skyHeight) / 800)));
      for (let i = 0; i < count; i++) {
        const onBand = showMilkyWay && rand() < 0.62;
        let x: number;
        let y: number;
        if (onBand) {
          const t = rand();
          const spread = (rand() - 0.5) * 0.24;
          x = w * (0.10 + t * 0.85) + spread * w * 0.7;
          y = skyHeight * (0.0 + t * 0.98) - spread * skyHeight * 0.7;
        } else {
          x = rand() * w;
          y = rand() * skyHeight;
        }
        const bright = rand() < 0.08;
        stars.push({
          x,
          y,
          bx: x,
          by: y,
          r: bright ? 0.8 + rand() * 0.45 : 0.4 + rand() * 0.55,
          alpha: bright ? 0.75 + rand() * 0.25 : 0.25 + rand() * 0.55,
          depth: bright ? 0.55 + rand() * 0.45 : 0.15 + rand() * 0.45,
          color: palette[Math.floor(rand() * palette.length)],
          twinklePhase: rand() * Math.PI * 2,
          twinkleSpeed: 0.001 + rand() * 0.002,
          wx: 0,
          wy: 0,
          wvx: 0,
          wvy: 0,
        });
      }

      const dustCount = Math.min(2000, Math.max(700, Math.floor((w * skyHeight) / 450)));
      for (let i = 0; i < dustCount; i++) {
        const x = rand() * w;
        const y = rand() * skyHeight;
        stars.push({
          x,
          y,
          bx: x,
          by: y,
          r: 0.25 + rand() * 0.4,
          alpha: 0.15 + rand() * 0.4,
          depth: 0.1 + rand() * 0.3,
          color: palette[Math.floor(rand() * palette.length)],
          twinklePhase: rand() * Math.PI * 2,
          twinkleSpeed: 0.001 + rand() * 0.003,
          wx: 0,
          wy: 0,
          wvx: 0,
          wvy: 0,
        });
      }
    };

    buildScene();

    const onMove = (e: MouseEvent) => {
      lastMove = performance.now();
      const rect = canvas.getBoundingClientRect();
      const inside =
        e.clientX >= rect.left &&
        e.clientX <= rect.right &&
        e.clientY >= rect.top &&
        e.clientY <= rect.bottom;
      if (!inside) {
        if (mouse.active) {
          mouse.active = false;
          mouse.tx = 0.5;
          mouse.ty = 0.5;
        }
        return;
      }
      mouse.tx = (e.clientX - rect.left) / Math.max(1, rect.width);
      mouse.ty = (e.clientY - rect.top) / Math.max(1, rect.height);
      mouse.active = true;
    };

    const onLeave = () => {
      lastMove = 0;
      mouse.active = false;
      mouse.tx = 0.5;
      mouse.ty = 0.5;
    };

    if (followMouse) {
      window.addEventListener("mousemove", onMove, { passive: true });
      window.addEventListener("mouseleave", onLeave, { passive: true });
    }
    window.addEventListener("resize", buildScene);

    const tick = (now: number) => {
      if (followMouse) {
        mouse.x += (mouse.tx - mouse.x) * 0.06;
        mouse.y += (mouse.ty - mouse.y) * 0.06;
      }

      ctx.clearRect(0, 0, w, h);

      if (nebulaCanvas) {
        const ox = followMouse ? (mouse.x - 0.5) * -w * 0.04 : 0;
        const oy = followMouse ? (mouse.y - 0.5) * -h * 0.04 : 0;
        ctx.drawImage(nebulaCanvas, ox - w * 0.075, oy - h * 0.075, w * 1.15, h * 1.15);
      } else if (!transparentBg) {
        ctx.fillStyle = "#010103";
        ctx.fillRect(0, 0, w, h);
      }

      const mx = mouse.x * w;
      const my = mouse.y * h;
      const dxGlobal = followMouse ? (mouse.x - 0.5) * 34 : 0;
      const dyGlobal = followMouse ? (mouse.y - 0.5) * 26 : 0;

      const idleTarget =
        idleWander && !reducedMotion && (!followMouse || now - lastMove > 1200) ? 1 : 0;
      idleAmt += (idleTarget - idleAmt) * 0.02;

      for (let i = 0; i < stars.length; i++) {
        const s = stars[i];
        let targetX = s.bx + dxGlobal * s.depth;
        let targetY = s.by + dyGlobal * s.depth;

        if (idleWander && !reducedMotion) {
          s.wvx = (s.wvx + (Math.random() - 0.5) * 0.04) * 0.985 - s.wx * 0.001;
          s.wvy = (s.wvy + (Math.random() - 0.5) * 0.04) * 0.985 - s.wy * 0.001;
          s.wx += s.wvx;
          s.wy += s.wvy;
          const amp = 0.5 + s.depth;
          targetX += s.wx * amp * idleAmt;
          targetY += s.wy * amp * idleAmt;
        }

        if (autoDrift && !reducedMotion) {
          targetX += Math.sin(now * 0.00045 + s.twinklePhase) * 12 * s.depth;
          targetY += Math.cos(now * 0.00035 + s.twinklePhase * 1.3) * 9 * s.depth;
        }

        if (followMouse && !reducedMotion && mouse.active) {
          const dmx = mx - targetX;
          const dmy = my - targetY;
          const dist = Math.hypot(dmx, dmy);
          if (dist < 180 && dist > 1) {
            const pull = (1 - dist / 180) * 18 * s.depth;
            targetX += (dmx / dist) * pull;
            targetY += (dmy / dist) * pull;
          }
        }

        s.x += (targetX - s.x) * 0.09;
        s.y += (targetY - s.y) * 0.09;

        const maxY = h * skyClipRatio;
        if (s.y > maxY) continue;
        const fadeStart = maxY * 0.76;
        const skyFade =
          skyClipRatio < 1 && s.y > fadeStart
            ? Math.max(0, 1 - (s.y - fadeStart) / Math.max(1, maxY - fadeStart))
            : 1;

        const twinkle = reducedMotion
          ? 1
          : 0.78 + 0.22 * Math.sin(now * s.twinkleSpeed + s.twinklePhase);

        ctx.globalAlpha = s.alpha * twinkle * skyFade;
        ctx.fillStyle = s.color;
        ctx.beginPath();
        ctx.arc(s.x, s.y, s.r, 0, Math.PI * 2);
        ctx.fill();
      }

      ctx.globalAlpha = 1;
      raf = requestAnimationFrame(tick);
    };

    raf = requestAnimationFrame(tick);

    return () => {
      cancelAnimationFrame(raf);
      if (followMouse) {
        window.removeEventListener("mousemove", onMove);
        window.removeEventListener("mouseleave", onLeave);
      }
      window.removeEventListener("resize", buildScene);
    };
  }, [transparentBg, skyClipRatio, showMilkyWay, followMouse, autoDrift, idleWander]);

  const maskStyle =
    skyClipRatio < 1
      ? {
          opacity,
          maskImage: `linear-gradient(to bottom, black 0%, black ${Math.round(skyClipRatio * 74)}%, transparent ${Math.round(skyClipRatio * 100)}%)`,
          WebkitMaskImage: `linear-gradient(to bottom, black 0%, black ${Math.round(skyClipRatio * 74)}%, transparent ${Math.round(skyClipRatio * 100)}%)`,
        }
      : opacity < 1
        ? { opacity }
        : undefined;

  return (
    <canvas
      ref={canvasRef}
      aria-hidden="true"
      style={maskStyle}
      className="pointer-events-none absolute inset-0 h-full w-full"
    />
  );
}