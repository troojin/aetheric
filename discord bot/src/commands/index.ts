import { ChatInputCommandInteraction, SlashCommandOptionsOnlyBuilder } from 'discord.js';
import * as rules from './rules.js';
import * as update from './update.js';
import * as updateThing from './updateThing.js';
import * as crashreport from './crashreport.js';

export interface BotCommand {
  data: SlashCommandOptionsOnlyBuilder;
  execute: (interaction: ChatInputCommandInteraction) => Promise<void>;
}

export const commands: BotCommand[] = [update, rules, updateThing, crashreport];
