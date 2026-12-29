import {
  AuditLogEvent,
  Client,
  EmbedBuilder,
  Events,
  Guild,
  PermissionFlagsBits,
  TextBasedChannel,
} from 'discord.js';
import { getGuildSecurity, isWhitelisted, NukePunishment } from './store.js';

const DANGEROUS_PERMS = [
  PermissionFlagsBits.Administrator,
  PermissionFlagsBits.ManageGuild,
  PermissionFlagsBits.ManageRoles,
  PermissionFlagsBits.ManageChannels,
  PermissionFlagsBits.BanMembers,
  PermissionFlagsBits.KickMembers,
  PermissionFlagsBits.ManageWebhooks,
  PermissionFlagsBits.MentionEveryone,
];

const actionHits = new Map<string, number[]>();
const recentlyPunished = new Map<string, number>();

export async function sendSecurityAlert(
  guild: Guild,
  title: string,
  description: string,
  color = 0xef4444,
): Promise<void> {
  const cfg = getGuildSecurity(guild.id);
  const embed = new EmbedBuilder()
    .setColor(color)
    .setTitle(title)
    .setDescription(description)
    .setTimestamp();

  if (cfg.logChannelId) {
    try {
      const ch = await guild.channels.fetch(cfg.logChannelId);
      if (ch && ch.isTextBased()) {
        await (ch as TextBasedChannel & { send: (opts: { embeds: EmbedBuilder[] }) => Promise<unknown> }).send({
          embeds: [embed],
        });
        return;
      }
    } catch (error) {
      console.error('Failed to send security alert to log channel:', error);
    }
  }

  try {
    const owner = await guild.fetchOwner();
    await owner.send({ embeds: [embed] });
  } catch (error) {
    console.error('Failed to DM guild owner security alert:', error);
  }
}

async function fetchExecutor(
  guild: Guild,
  type: AuditLogEvent,
  targetId?: string,
): Promise<string | null> {
  try {
    const logs = await guild.fetchAuditLogs({ type, limit: 5 });
    const now = Date.now();
    for (const entry of logs.entries.values()) {
      if (now - entry.createdTimestamp > 8_000) continue;
      if (targetId && entry.targetId && entry.targetId !== targetId) continue;
      if (entry.executorId) return entry.executorId;
    }
  } catch (error) {
    console.error('Failed to fetch audit logs:', error);
  }
  return null;
}

async function punishExecutor(
  guild: Guild,
  executorId: string,
  punishment: NukePunishment,
  reason: string,
): Promise<string> {
  const member = await guild.members.fetch(executorId).catch(() => null);

  if (punishment === 'ban') {
    try {
      await guild.members.ban(executorId, { reason });
      return 'Banned';
    } catch {}
  }

  if (punishment === 'kick' && member?.kickable) {
    try {
      await member.kick(reason);
      return 'Kicked';
    } catch {}
  }

  if (member) {
    const rolesToRemove = member.roles.cache.filter(
      (role) => role.id !== guild.id && !role.managed && role.editable && DANGEROUS_PERMS.some((p) => role.permissions.has(p)),
    );
    if (rolesToRemove.size > 0) {
      try {
        await member.roles.remove(rolesToRemove, reason);
        return `Stripped ${rolesToRemove.size} role(s)`;
      } catch {}
    }
    if (member.kickable) {
      try {
        await member.kick(reason);
        return 'Kicked (role strip fallback)';
      } catch {}
    }
  }

  return 'Failed to punish (check bot role position)';
}

async function recordNukeEvent(
  guild: Guild,
  executorId: string,
  label: string,
  instant = false,
): Promise<void> {
  const botId = guild.client.user?.id ?? '';
  if (isWhitelisted(guild.id, guild.ownerId, botId, executorId)) return;

  const cfg = getGuildSecurity(guild.id);
  if (!cfg.antiNuke.enabled) return;

  const key = `${guild.id}:${executorId}`;
  const now = Date.now();
  const prev = (actionHits.get(key) ?? []).filter((t) => now - t <= cfg.antiNuke.windowMs);
  prev.push(now);
  actionHits.set(key, prev);

  if (!instant && prev.length < cfg.antiNuke.threshold) return;

  const lastPunished = recentlyPunished.get(key) ?? 0;
  if (now - lastPunished < 5_000) return;
  recentlyPunished.set(key, now);
  actionHits.delete(key);

  const outcome = await punishExecutor(
    guild,
    executorId,
    cfg.antiNuke.punishment,
    `Anti-Nuke triggered: ${label} (${prev.length}x)`,
  );

  await sendSecurityAlert(
    guild,
    'Anti-Nuke Triggered',
    [
      `**Executor:** <@${executorId}> (\`${executorId}\`)`,
      `**Trigger:** ${label} (${prev.length} action(s) in ${Math.round(cfg.antiNuke.windowMs / 1000)}s)`,
      `**Action:** ${outcome}`,
    ].join('\n'),
  );
}

export function registerAntiNuke(client: Client): void {
  client.on(Events.ChannelDelete, async (channel) => {
    if (!('guild' in channel) || !channel.guild) return;
    const executorId = await fetchExecutor(channel.guild, AuditLogEvent.ChannelDelete, channel.id);
    if (executorId) await recordNukeEvent(channel.guild, executorId, 'Channel Delete');
  });

  client.on(Events.ChannelCreate, async (channel) => {
    if (!channel.guild) return;
    const executorId = await fetchExecutor(channel.guild, AuditLogEvent.ChannelCreate, channel.id);
    if (executorId) await recordNukeEvent(channel.guild, executorId, 'Mass Channel Create');
  });

  client.on(Events.GuildRoleDelete, async (role) => {
    const executorId = await fetchExecutor(role.guild, AuditLogEvent.RoleDelete, role.id);
    if (executorId) await recordNukeEvent(role.guild, executorId, 'Role Delete');
  });

  client.on(Events.GuildRoleUpdate, async (oldRole, newRole) => {
    const addedDangerous = DANGEROUS_PERMS.some(
      (p) => !oldRole.permissions.has(p) && newRole.permissions.has(p),
    );
    if (!addedDangerous) return;
    const executorId = await fetchExecutor(newRole.guild, AuditLogEvent.RoleUpdate, newRole.id);
    if (!executorId) return;

    const botId = newRole.client.user?.id ?? '';
    if (isWhitelisted(newRole.guild.id, newRole.guild.ownerId, botId, executorId)) return;
    const cfg = getGuildSecurity(newRole.guild.id);
    if (!cfg.antiNuke.enabled) return;

    try {
      await newRole.setPermissions(oldRole.permissions, 'Anti-Nuke: reverted dangerous role escalation');
    } catch {}

    await recordNukeEvent(newRole.guild, executorId, `Dangerous permission added to @${newRole.name}`, true);
  });

  client.on(Events.GuildBanAdd, async (ban) => {
    const executorId = await fetchExecutor(ban.guild, AuditLogEvent.MemberBanAdd, ban.user.id);
    if (executorId) await recordNukeEvent(ban.guild, executorId, 'Mass Ban');
  });

  client.on(Events.GuildMemberRemove, async (member) => {
    const executorId = await fetchExecutor(member.guild, AuditLogEvent.MemberKick, member.id);
    if (executorId) await recordNukeEvent(member.guild, executorId, 'Mass Kick');
  });

  client.on(Events.WebhooksUpdate, async (channel) => {
    const executorId = await fetchExecutor(channel.guild, AuditLogEvent.WebhookCreate);
    if (executorId) await recordNukeEvent(channel.guild, executorId, 'Webhook Create');
  });

  client.on(Events.GuildMemberAdd, async (member) => {
    if (!member.user.bot) return;
    const cfg = getGuildSecurity(member.guild.id);
    if (!cfg.antiNuke.enabled) return;

    const executorId = await fetchExecutor(member.guild, AuditLogEvent.BotAdd, member.id);
    const botId = member.client.user?.id ?? '';
    if (executorId && isWhitelisted(member.guild.id, member.guild.ownerId, botId, executorId)) return;

    try {
      if (member.kickable) {
        await member.kick('Anti-Nuke: unauthorized bot added');
      }
    } catch {}

    if (executorId) {
      await recordNukeEvent(member.guild, executorId, `Unauthorized Bot Add (<@${member.id}>)`, true);
    }
  });
}
