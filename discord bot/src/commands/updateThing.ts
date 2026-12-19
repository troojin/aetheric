import {
  ChatInputCommandInteraction,
  MessageFlags,
  PermissionFlagsBits,
  SlashCommandBuilder,
} from 'discord.js';
import { VERIFY_EMOJI, VERIFY_MESSAGE } from '../verify.js';

export const data = new SlashCommandBuilder()
  .setName('update-thing')
  .setDescription('Post the verification message')
  .setDefaultMemberPermissions(PermissionFlagsBits.Administrator);

export async function execute(interaction: ChatInputCommandInteraction): Promise<void> {
  if (!interaction.memberPermissions?.has(PermissionFlagsBits.Administrator)) {
    await interaction.reply({
      content: 'You do not have permission to use this command.',
      flags: MessageFlags.Ephemeral,
    });
    return;
  }

  if (!interaction.channel?.isSendable()) {
    await interaction.reply({
      content: "I can't send messages in this channel.",
      flags: MessageFlags.Ephemeral,
    });
    return;
  }

  const message = await interaction.channel.send(VERIFY_MESSAGE);
  await message.react(VERIFY_EMOJI);

  await interaction.reply({
    content: 'Verification message posted.',
    flags: MessageFlags.Ephemeral,
  });
}
