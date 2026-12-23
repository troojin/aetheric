import { createServer, IncomingMessage, ServerResponse } from 'node:http';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { APIEmbed, Client } from 'discord.js';

const MAX_BODY = 256 * 1024;
const MAX_STORED = 50;
const FILE = process.env.REPORT_STORE_PATH ?? 'data/reports.json';

export interface StoredReport {
  id: number;
  at: number;
  kind: 'crash' | 'exec';
  embeds: APIEmbed[];
}

let store: StoredReport[] = [];
let nextId = 1;
let lastSeen = 0;

try {
  if (existsSync(FILE)) {
    const saved = JSON.parse(readFileSync(FILE, 'utf8'));
    store = Array.isArray(saved.items) ? saved.items : [];
    lastSeen = Number(saved.lastSeen) || 0;
    nextId = store.reduce((m, r) => Math.max(m, r.id), 0) + 1;
  }
} catch (error) {
  console.error('Could not read report store:', error);
}

function save() {
  try {
    mkdirSync(FILE.includes('/') ? FILE.slice(0, FILE.lastIndexOf('/')) : '.', { recursive: true });
    writeFileSync(FILE, JSON.stringify({ items: store, lastSeen }));
  } catch (error) {
    console.error('Could not save report store:', error);
  }
}

function remember(kind: 'crash' | 'exec', embeds: APIEmbed[]) {
  store.push({ id: nextId++, at: Date.now(), kind, embeds });
  if (store.length > MAX_STORED) store = store.slice(-MAX_STORED);
  save();
}

export function takeNewReports(): StoredReport[] {
  const fresh = store.filter((r) => r.id > lastSeen);
  if (fresh.length) {
    lastSeen = fresh[fresh.length - 1].id;
    save();
  }
  return fresh;
}
const hits = new Map<string, number[]>();

function tooMany(ip: string) {
  const now = Date.now();
  const list = (hits.get(ip) ?? []).filter((t) => now - t < 60000);
  list.push(now);
  hits.set(ip, list);
  return list.length > 20;
}

setInterval(() => {
  const now = Date.now();
  for (const [ip, list] of hits) {
    if (!list.some((t) => now - t < 60000)) hits.delete(ip);
  }
}, 120000).unref();

function readBody(req: IncomingMessage) {
  return new Promise<string>((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on('data', (c: Buffer) => {
      size += c.length;
      if (size > MAX_BODY) {
        reject(new Error('too big'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

const cut = (v: unknown, n: number) => String(v ?? '').slice(0, n);
const httpsOnly = (v: unknown) => (typeof v === 'string' && v.startsWith('https://') ? v.slice(0, 512) : undefined);
const fence = (v: string) => '```\n' + v.replace(/```/g, "'''") + '\n```';

function cleanEmbed(e: any): APIEmbed {
  const out: APIEmbed = {};
  if (e?.title) out.title = cut(e.title, 256);
  if (e?.description) out.description = cut(e.description, 4000);
  if (Number.isInteger(e?.color)) out.color = e.color;
  if (Array.isArray(e?.fields)) {
    out.fields = e.fields.slice(0, 25).map((f: any) => ({
      name: cut(f?.name, 256) || '-',
      value: cut(f?.value, 1024) || '-',
      inline: !!f?.inline,
    }));
  }
  if (e?.author?.name) {
    out.author = { name: cut(e.author.name, 256), url: httpsOnly(e.author.url), icon_url: httpsOnly(e.author.icon_url) };
  }
  const thumb = httpsOnly(e?.thumbnail?.url);
  if (thumb) out.thumbnail = { url: thumb };
  out.timestamp = new Date().toISOString();
  return out;
}

async function deliver(client: Client, embeds: APIEmbed[]) {
  const hook = process.env.REPORT_WEBHOOK_URL;
  if (hook) {
    const res = await fetch(hook, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ embeds, allowed_mentions: { parse: [] } }),
    });
    if (!res.ok) throw new Error(`webhook ${res.status}`);
    return;
  }
  const id = process.env.REPORT_CHANNEL_ID;
  if (!id) throw new Error('REPORT_CHANNEL_ID not set');
  const channel = await client.channels.fetch(id);
  if (!channel || !channel.isTextBased() || !('send' in channel)) throw new Error('report channel not usable');
  await channel.send({ embeds, allowedMentions: { parse: [] } });
}

function crashEmbeds(body: any): APIEmbed[] {
  if (Array.isArray(body?.embeds) && body.embeds.length) {
    return body.embeds.slice(0, 10).map(cleanEmbed);
  }
  const text = cut(body?.report ?? body?.error, 3800);
  if (!text) return [];
  return [
    cleanEmbed({
      title: `Aetheric ${cut(body?.platform, 20) || 'Unknown'} Crash Report`,
      description: fence(text),
      color: 0xed4245,
      fields: [{ name: 'Aetheric', value: cut(body?.version, 32) || 'unknown', inline: true }],
    }),
  ];
}

function execEmbeds(body: any): APIEmbed[] {
  const err = cut(body?.error, 3500);
  if (!err) return [];
  const rbx = [body?.roblox_display, body?.roblox_username && `@${body.roblox_username}`, Number(body?.roblox_id) > 0 && `#${body.roblox_id}`]
    .filter(Boolean)
    .join(' ');
  const disc = [body?.discord_username && `@${body.discord_username}`, body?.discord_id && `(${body.discord_id})`].filter(Boolean).join(' ');
  const fields = [
    { name: 'Platform', value: cut(body?.platform, 20) || 'Unknown', inline: true },
    { name: 'Aetheric', value: cut(body?.version, 32) || 'unknown', inline: true },
    { name: 'Stage', value: cut(body?.kind, 32) || 'runtime', inline: true },
  ];
  if (rbx) fields.push({ name: 'Roblox', value: cut(rbx, 256), inline: true });
  if (disc) fields.push({ name: 'Discord', value: cut(disc, 256), inline: true });
  const preview = cut(body?.script_preview, 300);
  if (preview && preview !== 'none') fields.push({ name: 'Script', value: fence(preview), inline: false });
  return [cleanEmbed({ title: 'Execution Error', description: fence(err), color: 0xf59e0b, fields })];
}

function reply(res: ServerResponse, code: number, text: string) {
  res.writeHead(code, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ ok: code < 300, message: text }));
}

export function startReportServer(client: Client) {
  const port = Number(process.env.REPORT_PORT ?? 8787);
  const trustProxy = process.env.TRUST_PROXY === '1';

  const server = createServer(async (req, res) => {
    const url = (req.url ?? '').split('?')[0];
    if (req.method === 'GET' && url === '/health') return reply(res, 200, 'ok');
    if (req.method !== 'POST' || (url !== '/crash-report' && url !== '/exec-error')) return reply(res, 404, 'not found');

    const fwd = String(req.headers['x-forwarded-for'] ?? '').split(',')[0].trim();
    const ip = (trustProxy && fwd) || req.socket.remoteAddress || 'unknown';
    if (tooMany(ip)) return reply(res, 429, 'slow down');

    let body: any;
    try {
      body = JSON.parse(await readBody(req));
    } catch {
      return reply(res, 400, 'bad body');
    }

    const embeds = url === '/crash-report' ? crashEmbeds(body) : execEmbeds(body);
    if (!embeds.length) return reply(res, 400, 'nothing to report');

    remember(url === '/crash-report' ? 'crash' : 'exec', embeds);
    try {
      await deliver(client, embeds);
      reply(res, 200, 'sent');
    } catch (error) {
      console.error(`Failed to deliver ${url}:`, error);
      reply(res, 502, 'delivery failed');
    }
  });

  server.on('error', (error) => console.error('Report server error:', error));
  server.listen(port, () => console.log(`Report server listening on :${port}`));
  return server;
}
