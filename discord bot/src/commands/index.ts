import {
  ChatInputCommandInteraction,
  RESTPostAPIChatInputApplicationCommandsJSONBody,
} from 'discord.js';
import * as rules from './rules.js';
import * as update from './update.js';
import * as updateThing from './updateThing.js';
import * as crashreport from './crashreport.js';
import * as antinuke from './antinuke.js';

export interface BotCommand {
  data: {
    name: string;
    toJSON: () => RESTPostAPIChatInputApplicationCommandsJSONBody;
  };
  execute: (interaction: ChatInputCommandInteraction) => Promise<void>;
}

export const commands: BotCommand[] = [update, rules, updateThing, crashreport, antinuke];
