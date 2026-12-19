import {
  MessageReaction,
  PartialMessageReaction,
  PartialUser,
  User,
} from 'discord.js';

export const JOIN_ROLE_ID = '1583954150121807882';
export const VERIFIED_ROLE_ID = '1579419900429209751';
export const VERIFY_EMOJI = '✅';
export const VERIFY_MESSAGE = 'ent\nClick ✅ to verify';

export async function handleReactionVerify(
  reaction: MessageReaction | PartialMessageReaction,
  user: User | PartialUser,
) {
  if (user.bot) return;

  const fullReaction = reaction.partial ? await reaction.fetch() : reaction;
  if (fullReaction.emoji.name !== VERIFY_EMOJI) return;

  const message = fullReaction.message.partial
    ? await fullReaction.message.fetch()
    : fullReaction.message;

  if (message.author?.id !== message.client.user.id) return;
  if (message.content !== VERIFY_MESSAGE) return;
  if (!message.guild) return;

  const member = await message.guild.members.fetch(user.id);
  if (member.roles.cache.has(VERIFIED_ROLE_ID)) return;

  await member.roles.add(VERIFIED_ROLE_ID, 'Verified');
  if (member.roles.cache.has(JOIN_ROLE_ID)) {
    await member.roles.remove(JOIN_ROLE_ID, 'Verified');
  }
}
