import {
  ChatInputCommandInteraction,
  EmbedBuilder,
  PermissionFlagsBits,
  SlashCommandBuilder,
} from 'discord.js';

export const data = new SlashCommandBuilder()
  .setName('rules')
  .setDescription('Post the server rules in this channel')
  .setDefaultMemberPermissions(PermissionFlagsBits.Administrator);

export async function execute(interaction: ChatInputCommandInteraction): Promise<void> {
  if (!interaction.memberPermissions?.has(PermissionFlagsBits.Administrator)) {
    await interaction.reply({
      content: 'You do not have permission to use this command.',
      ephemeral: true,
    });
    return;
  }
  const embed = new EmbedBuilder()
    .setColor(0xffffff)
    .setTitle('Server Rules')
    .setDescription(
      [
        '**1. Be Respectful**',
        'Treat people here like real human beings. Friendly banter and jokes are completely fine, just do not cross the line into harassment, bullying, hate speech, or targeted personal attacks. Slurs are allowed only if they are not targeted at anyone. If someone tells you to chill out or stop, respect that boundary and move on without turning it into drama.',
        '',
        '**2. No Spam or Flooding**',
        'Do not flood the chat with giant walls of text, repeated messages, emoji or sticker spam, copypastas, or unnecessary mass pings. Keep conversations readable so other people can actually talk, and avoid derailing active discussions.',
        '',
        '**3. No Unsolicited Self-Promotion**',
        'Do not drop server invites, social media links, referral codes, or random ads in chat or in peoples DMs unless a staff member gave you permission first. Nobody wants unsolicited promo in their feed or inbox.',
        '',
        '**4. Stay On-Topic**',
        'Use the right channels for what you are talking about so things do not get messy. If you are not sure where a topic belongs, check the channel description or pinned messages before posting.',
        '',
        '**5. Keep It SFW**',
        'No NSFW, gore, shock media, or overly explicit content anywhere in the server. This applies to text, images, videos, links, profile pictures, banners, and usernames. Keep things clean for everyone.',
        '',
        '**6. No Scams, Phishing, or Malware**',
        'Do not post sketchy links, fake giveaways, cracked or tampered files, token grabbers, or anything meant to steal accounts or damage peoples devices. Posting anything malicious will get you banned on the spot.',
        '',
        '**7. No Ratting People**',
        'No scams, phishing, or malware of any kind, and do not rat or try to compromise anyone inside or outside the server. If you try to mess with someone elses account or PC, you are getting permanently banned.',
        '',
        '**8. Respect Privacy**',
        'Do not share other peoples personal info, real names, addresses, phone numbers, IP addresses, private DMs, or photos without their clear permission. What stays private should stay private.',
        '',
        '**9. No Ban Evasion or Alts**',
        'If you get muted, timed out, or banned, do not hop on an alt to get around your punishment. Any alts caught evading moderation will be permanently banned along with the main account.',
        '',
        '**10. No Impersonation or Misinformation**',
        'Do not pretend to be staff, bots, developers, or other members of the community. Also avoid intentionally spreading false announcements or misleading info to bait or confuse people.',
        '',
        '**11. Voice Channel Etiquette**',
        'Keep voice channels enjoyable for everyone. Avoid earrape, loud soundboard spam, voice changers used to troll, or talking over people nonstop. Use push-to-talk if you have heavy background noise.',
        '',
        '**12. Listen to Staff & Follow Discord ToS**',
        'Staff are here to keep the place running smoothly, so listen when they ask you to stop doing something or move to another channel. Follow Discord Terms of Service and Community Guidelines at all times, and keep in mind that staff can step in if something feels off even if it is not listed word for word here.',
      ].join('\n')
    );

  await interaction.reply({ embeds: [embed] });
}
