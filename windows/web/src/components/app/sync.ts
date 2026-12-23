import { API } from "./store";

const MAP: Record<string, string> = { scripts: "aetheric-menu-scripts", tabs: "aetheric-exec-tabs" };
const tok = () => localStorage.getItem("aetheric-auth-token");
const get = (k: string, d: unknown) => {
  try {
    return JSON.parse(localStorage.getItem(k) || "null") ?? d;
  } catch {
    return d;
  }
};
const put = (k: string, v: unknown) => localStorage.setItem(k, JSON.stringify(v));
const call = (m: string, p: string, body?: unknown) =>
  fetch(API + p, { method: m, headers: { Authorization: "Bearer " + tok(), "Content-Type": "application/json" }, body: body ? JSON.stringify(body) : undefined })
    .then((r) => (r.ok ? r.json() : null))
    .catch(() => null);

const timers: Record<string, ReturnType<typeof setTimeout>> = {};

async function push(k: string) {
  const r = await call("PUT", "/sync/" + k, { value: get(MAP[k], []) });
  if (r?.updated_at) {
    put("aetheric-sync-dirty-" + k, false);
    put("aetheric-sync-at-" + k, r.updated_at);
  }
}

export function mark(k: "scripts" | "tabs") {
  const t0 = tok();
  if (!t0) return;
  put("aetheric-sync-dirty-" + k, true);
  clearTimeout(timers[k]);
  timers[k] = setTimeout(() => tok() === t0 && push(k), 1500);
}

export async function pull(onChange: (k: string, v: unknown) => void) {
  if (!tok()) return;
  const r = await call("GET", "/sync");
  if (!r?.items) return;
  const prev = localStorage.getItem("aetheric-sync-user");
  if (r.user_id) localStorage.setItem("aetheric-sync-user", r.user_id);
  const fresh = !!prev && !!r.user_id && prev !== r.user_id;
  for (const k of Object.keys(MAP)) {
    const s = r.items[k];
    const local = get(MAP[k], []) as { id?: string; name: string; code: string }[];
    const seen = get("aetheric-sync-at-" + k, "");
    if (fresh) {
      const v = s ? s.value : k === "tabs" ? [{ id: 1, name: "Script 1", code: "" }] : [];
      put(MAP[k], v);
      put("aetheric-sync-dirty-" + k, false);
      put("aetheric-sync-at-" + k, s ? s.updated_at : "");
      onChange(k, v);
      continue;
    }
    const dirty = get("aetheric-sync-dirty-" + k, false) || (!seen && local.length > 0);
    if (!s) {
      if (local.length) await push(k);
      continue;
    }
    if (dirty) {
      if (k === "scripts" && s.updated_at !== seen) {
        const key = (x: { id?: string; name: string; code: string }) => x.id || x.name + "\0" + x.code;
        const have = new Set(local.map(key));
        const merged = local.concat((s.value as typeof local).filter((x) => !have.has(key(x))));
        put(MAP[k], merged);
        onChange(k, merged);
      }
      await push(k);
    } else if (s.updated_at !== seen) {
      put(MAP[k], s.value);
      put("aetheric-sync-at-" + k, s.updated_at);
      onChange(k, s.value);
    }
  }
}
