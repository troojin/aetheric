import 'dotenv/config';
import {
  Client,
  Collection,
  Events,
  GatewayIntentBits,
  Partials,
  REST,
  Routes,
} from 'discord.js';
import { BotCommand, commands } from './commands/index.js';
import { startReportServer } from './reports.js';
import { handleReactionVerify, JOIN_ROLE_ID } from './verify.js';
import { registerAntiNuke } from './security/antiNuke.js';

const token = process.env.DISCORD_TOKEN;
if (!token) {
  throw new Error('DISCORD_TOKEN is not set in .env');
}

const commandMap = new Collection<string, BotCommand>();
for (const command of commands) {
  commandMap.set(command.data.name, command);
}

const client = new Client({
  intents: [
    GatewayIntentBits.Guilds,
    GatewayIntentBits.GuildMembers,
    GatewayIntentBits.GuildModeration,
    GatewayIntentBits.GuildMessages,
    GatewayIntentBits.GuildMessageReactions,
  ],
  partials: [Partials.Message, Partials.Channel, Partials.Reaction],
});

registerAntiNuke(client);

client.once(Events.ClientReady, async (readyClient) => {
  const rest = new REST().setToken(token);
  await rest.put(Routes.applicationCommands(readyClient.user.id), {
    body: commands.map((command) => command.data.toJSON()),
  });
  console.log(`Logged in as ${readyClient.user.tag} (synced ${commands.length} commands)`);
  startReportServer(client);
});

client.on(Events.Error, (error) => {
  console.error('Discord client error:', error);
});

client.on(Events.GuildMemberAdd, async (member) => {
  try {
    await member.roles.add(JOIN_ROLE_ID, 'Joined server');
  } catch (error) {
    console.error('Failed to add join role:', error);
  }
});

client.on(Events.MessageReactionAdd, async (reaction, user) => {
  try {
    await handleReactionVerify(reaction, user);
  } catch (error) {
    console.error('Reaction verify error:', error);
  }
});

client.on(Events.InteractionCreate, async (interaction) => {
  if (!interaction.isChatInputCommand()) return;

  const command = commandMap.get(interaction.commandName);
  if (!command) return;

  try {
    await command.execute(interaction);
  } catch (error) {
    console.error(`Error executing /${interaction.commandName}:`, error);
  }
});

client.login(token);
