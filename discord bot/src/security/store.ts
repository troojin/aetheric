import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

export type NukePunishment = 'strip' | 'kick' | 'ban';

export interface GuildSecurityConfig {
  logChannelId?: string;
  whitelistUserIds: string[];
  antiNuke: {
    enabled: boolean;
    threshold: number;
    windowMs: number;
    punishment: NukePunishment;
  };
}

const CONFIG_PATH = process.env.SECURITY_CONFIG_PATH ?? 'data/security.json';
const configs = new Map<string, GuildSecurityConfig>();

function defaultConfig(): GuildSecurityConfig {
  return {
    whitelistUserIds: [],
    antiNuke: {
      enabled: true,
      threshold: 3,
      windowMs: 10_000,
      punishment: 'strip',
    },
  };
}

function loadAll() {
  try {
    if (!existsSync(CONFIG_PATH)) return;
    const raw = JSON.parse(readFileSync(CONFIG_PATH, 'utf8')) as Record<string, GuildSecurityConfig>;
    for (const [guildId, cfg] of Object.entries(raw)) {
      const base = defaultConfig();
      configs.set(guildId, {
        logChannelId: cfg.logChannelId,
        whitelistUserIds: Array.isArray(cfg.whitelistUserIds) ? cfg.whitelistUserIds : [],
        antiNuke: { ...base.antiNuke, ...(cfg.antiNuke ?? {}) },
      });
    }
  } catch (error) {
    console.error('Failed to load security config:', error);
  }
}

loadAll();

export function saveSecurityConfigs(): void {
  try {
    mkdirSync(dirname(CONFIG_PATH), { recursive: true });
    const obj: Record<string, GuildSecurityConfig> = {};
    for (const [k, v] of configs.entries()) {
      obj[k] = v;
    }
    writeFileSync(CONFIG_PATH, JSON.stringify(obj, null, 2));
  } catch (error) {
    console.error('Failed to save security config:', error);
  }
}

export function getGuildSecurity(guildId: string): GuildSecurityConfig {
  let cfg = configs.get(guildId);
  if (!cfg) {
    cfg = defaultConfig();
    configs.set(guildId, cfg);
    saveSecurityConfigs();
  }
  return cfg;
}

export function isWhitelisted(guildId: string, ownerId: string, botId: string, userId: string): boolean {
  if (userId === ownerId || userId === botId) return true;
  const cfg = getGuildSecurity(guildId);
  return cfg.whitelistUserIds.includes(userId);
}
