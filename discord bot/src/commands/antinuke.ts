import {
  ChannelType,
  ChatInputCommandInteraction,
  EmbedBuilder,
  PermissionFlagsBits,
  SlashCommandBuilder,
} from 'discord.js';
import { getGuildSecurity, NukePunishment, saveSecurityConfigs } from '../security/store.js';

export const data = new SlashCommandBuilder()
  .setName('antinuke')
  .setDescription('Configure and monitor Anti-Nuke protection')
  .setDefaultMemberPermissions(PermissionFlagsBits.Administrator)
  .addSubcommand((sub) => sub.setName('status').setDescription('Show Anti-Nuke settings and whitelist'))
  .addSubcommand((sub) =>
    sub
      .setName('toggle')
      .setDescription('Enable or disable Anti-Nuke')
      .addBooleanOption((opt) => opt.setName('enabled').setDescription('Enable Anti-Nuke').setRequired(true)),
  )
  .addSubcommand((sub) =>
    sub
      .setName('config')
      .setDescription('Update Anti-Nuke thresholds and punishment')
      .addIntegerOption((opt) =>
        opt.setName('threshold').setDescription('Max destructive actions before triggering (1-20)').setMinValue(1).setMaxValue(20),
      )
      .addIntegerOption((opt) =>
        opt.setName('window_seconds').setDescription('Sliding window in seconds (3-60)').setMinValue(3).setMaxValue(60),
      )
      .addStringOption((opt) =>
        opt
          .setName('punishment')
          .setDescription('Action taken against executor')
          .addChoices(
            { name: 'Strip dangerous roles', value: 'strip' },
            { name: 'Kick', value: 'kick' },
            { name: 'Ban', value: 'ban' },
          ),
      )
      .addChannelOption((opt) =>
        opt
          .setName('log_channel')
          .setDescription('Channel for security alerts')
          .addChannelTypes(ChannelType.GuildText, ChannelType.GuildAnnouncement),
      ),
  )
  .addSubcommand((sub) =>
    sub
      .setName('whitelist')
      .setDescription('Add or remove a trusted user/bot from Anti-Nuke')
      .addStringOption((opt) =>
        opt
          .setName('action')
          .setDescription('Add or remove user')
          .setRequired(true)
          .addChoices({ name: 'Add', value: 'add' }, { name: 'Remove', value: 'remove' }),
      )
      .addUserOption((opt) => opt.setName('user').setDescription('User or bot to whitelist').setRequired(true)),
  );

export async function execute(interaction: ChatInputCommandInteraction): Promise<void> {
  if (!interaction.guild || !interaction.memberPermissions?.has(PermissionFlagsBits.Administrator)) {
    await interaction.reply({ content: 'Administrator permission required.', ephemeral: true });
    return;
  }

  const cfg = getGuildSecurity(interaction.guild.id);
  const sub = interaction.options.getSubcommand();

  if (sub === 'toggle') {
    cfg.antiNuke.enabled = interaction.options.getBoolean('enabled', true);
    saveSecurityConfigs();
    await interaction.reply({
      content: `Anti-Nuke is now **${cfg.antiNuke.enabled ? 'enabled' : 'disabled'}**.`,
      ephemeral: true,
    });
    return;
  }

  if (sub === 'config') {
    const threshold = interaction.options.getInteger('threshold');
    const windowSec = interaction.options.getInteger('window_seconds');
    const punishment = interaction.options.getString('punishment') as NukePunishment | null;
    const logChannel = interaction.options.getChannel('log_channel');

    if (threshold !== null) cfg.antiNuke.threshold = threshold;
    if (windowSec !== null) cfg.antiNuke.windowMs = windowSec * 1000;
    if (punishment) cfg.antiNuke.punishment = punishment;
    if (logChannel) cfg.logChannelId = logChannel.id;

    saveSecurityConfigs();
    await interaction.reply({
      content: `Updated Anti-Nuke: threshold **${cfg.antiNuke.threshold}** in **${cfg.antiNuke.windowMs / 1000}s**, punishment **${cfg.antiNuke.punishment}**${cfg.logChannelId ? `, logs <#${cfg.logChannelId}>` : ''}.`,
      ephemeral: true,
    });
    return;
  }

  if (sub === 'whitelist') {
    const action = interaction.options.getString('action', true);
    const user = interaction.options.getUser('user', true);
    if (action === 'add') {
      if (!cfg.whitelistUserIds.includes(user.id)) cfg.whitelistUserIds.push(user.id);
      saveSecurityConfigs();
      await interaction.reply({ content: `Added <@${user.id}> to the security whitelist.`, ephemeral: true });
    } else {
      cfg.whitelistUserIds = cfg.whitelistUserIds.filter((id) => id !== user.id);
      saveSecurityConfigs();
      await interaction.reply({ content: `Removed <@${user.id}> from the security whitelist.`, ephemeral: true });
    }
    return;
  }

  const wl = cfg.whitelistUserIds.length ? cfg.whitelistUserIds.map((id) => `<@${id}>`).join(', ') : 'None (owner + bot only)';
  const embed = new EmbedBuilder()
    .setColor(cfg.antiNuke.enabled ? 0x22c55e : 0xef4444)
    .setTitle('Anti-Nuke Status')
    .addFields(
      { name: 'State', value: cfg.antiNuke.enabled ? 'Enabled' : 'Disabled', inline: true },
      { name: 'Threshold', value: `${cfg.antiNuke.threshold} actions / ${cfg.antiNuke.windowMs / 1000}s`, inline: true },
      { name: 'Punishment', value: cfg.antiNuke.punishment, inline: true },
      { name: 'Log Channel', value: cfg.logChannelId ? `<#${cfg.logChannelId}>` : 'DM Owner', inline: true },
      { name: 'Whitelist', value: wl, inline: false },
    );

  await interaction.reply({ embeds: [embed], ephemeral: true });
}
