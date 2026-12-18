import {
  ChatInputCommandInteraction,
  EmbedBuilder,
  PermissionFlagsBits,
  SlashCommandBuilder,
} from 'discord.js';

export const data = new SlashCommandBuilder()
  .setName('update')
  .setDescription('Post a version update notice in this channel')
  .setDefaultMemberPermissions(PermissionFlagsBits.Administrator)
  .addStringOption((option) =>
    option
      .setName('platform')
      .setDescription('Select the platform')
      .setRequired(true)
      .addChoices(
        { name: 'Windows', value: 'Windows' },
        { name: 'Android', value: 'Android' },
        { name: 'iOS', value: 'iOS' }
      )
  )
  .addStringOption((option) =>
    option
      .setName('version')
      .setDescription('The version number (e.g. 1.0.0)')
      .setRequired(true)
  );

export async function execute(interaction: ChatInputCommandInteraction): Promise<void> {
  if (!interaction.memberPermissions?.has(PermissionFlagsBits.Administrator)) {
    await interaction.reply({
      content: 'You do not have permission to use this command.',
      ephemeral: true,
    });
    return;
  }

  const platform = interaction.options.getString('platform', true);
  const version = interaction.options.getString('version', true);

  const embed = new EmbedBuilder()
    .setColor(0xffffff)
    .setDescription(`**${platform}** updated to version **${version}**`);

  await interaction.reply({
    content: '@everyone',
    embeds: [embed],
    allowedMentions: { parse: ['everyone'] },
  });
}
