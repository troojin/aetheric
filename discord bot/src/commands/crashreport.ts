import {
  ChatInputCommandInteraction,
  EmbedBuilder,
  PermissionFlagsBits,
  SlashCommandBuilder,
} from 'discord.js';
import { takeNewReports } from '../reports.js';

export const data = new SlashCommandBuilder()
  .setName('crashreport')
  .setDescription('Show crashes and script errors reported since the last time this was used')
  .setDefaultMemberPermissions(PermissionFlagsBits.Administrator);

export async function execute(interaction: ChatInputCommandInteraction): Promise<void> {
  if (!interaction.memberPermissions?.has(PermissionFlagsBits.Administrator)) {
    await interaction.reply({ content: 'You do not have permission to use this command.', ephemeral: true });
    return;
  }

  const fresh = takeNewReports();
  if (!fresh.length) {
    await interaction.reply('No recent errors.');
    return;
  }

  const crashes = fresh.filter((r) => r.kind === 'crash').length;
  const errors = fresh.length - crashes;
  const shown = fresh.slice(-9).reverse();
  const embeds = shown.map((r) => {
    const e = EmbedBuilder.from(r.embeds[0]);
    e.setFooter({ text: `#${r.id} • ${r.kind === 'crash' ? 'Crash' : 'Script error'}` });
    e.setTimestamp(r.at);
    return e;
  });

  const hidden = fresh.length - shown.length;
  const head = `**${fresh.length} new report${fresh.length === 1 ? '' : 's'}** (${crashes} crash${crashes === 1 ? '' : 'es'}, ${errors} script error${errors === 1 ? '' : 's'})${hidden > 0 ? `, showing the latest ${shown.length}` : ''}`;
  await interaction.reply({ content: head, embeds });
}
