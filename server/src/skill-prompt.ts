import { ProtocolError, ProtocolErrorCode } from '@modelcontextprotocol/server';
import { SKILLS } from './skill-content.js';

export const SKILL_PROMPTS = SKILLS.map(({ name, title, description }) => ({ name, title, description }));

export function getSkillPrompt(name: string) {
  const prompt = SKILLS.find(skill => skill.name === name);
  if (!prompt) {
    throw new ProtocolError(ProtocolErrorCode.InvalidParams, `Unknown prompt: ${name}`);
  }
  return {
    description: prompt.description,
    messages: [{ role: 'user' as const, content: { type: 'text' as const, text: prompt.text } }],
  };
}
