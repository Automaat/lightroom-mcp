import { describe, it, expect } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import fs from 'node:fs';
import path from 'node:path';
import { createMcpServer } from '../src/create-server.js';
import { validateToolArgs } from '../src/validate-args.js';

interface ManifestPrompt {
  name: string;
  description?: string;
  arguments?: string[];
  text: string;
}

function readManifestPrompts(): ManifestPrompt[] {
  const manifestPath = path.resolve(process.cwd(), '..', 'mcpb', 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { prompts?: ManifestPrompt[] };
  return manifest.prompts ?? [];
}

async function connect(): Promise<Client> {
  const server = createMcpServer({
    isReady: () => false,
    dispatcher: { call: async () => ({ id: 'x', result: null }) },
  });
  const client = new Client({ name: 'test-client', version: '1.0.0' });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  return client;
}

describe('served prompts vs mcpb manifest', () => {
  it.each([
    ['wedding-workflow', 'compare_edits'],
    ['real-estate-editing', 'set_upright_guides'],
    ['reference-style-matching', 'compare_edits'],
  ])('serves a valid %s example without a plug-in', async (name, tool) => {
    const client = await connect();
    try {
      const { messages } = await client.getPrompt({ name });
      const content = messages[0].content;
      if (content.type !== 'text') throw new Error('Expected editing instructions');
      const json = /```json\n([\s\S]+?)\n```/.exec(content.text)?.[1];
      if (!json) throw new Error('Missing workflow example');
      expect(validateToolArgs(tool, JSON.parse(json) as Record<string, unknown>)).toBeNull();
    } finally {
      await client.close();
    }
  });

  it('serves a valid favorites example with an unmatched name even without delivery tools', async () => {
    const client = await connect();
    try {
      const { messages } = await client.getPrompt({ name: 'client-proofing' });
      const content = messages[0].content;
      if (content.type !== 'text') throw new Error('Expected proofing instructions');
      const json = /```json\n([\s\S]+?)\n```/.exec(content.text)?.[1];
      if (!json) throw new Error('Missing favorites example');
      const args = JSON.parse(json) as { filenames: string; manifest: { path: string }[] };
      expect(validateToolArgs('preview_favorites', args)).toBeNull();
      const proofs = args.manifest.map(row => path.basename(row.path));
      expect(args.filenames.split(',').filter(name => !proofs.includes(name))).toEqual(['unlisted.jpg']);
      expect(content.text).toContain('unlisted.jpg as missing');
    } finally {
      await client.close();
    }
  });

  it('declares exactly the prompts the server lists', async () => {
    const client = await connect();
    const { prompts } = await client.listPrompts();
    await client.close();

    expect(readManifestPrompts().map((prompt) => [prompt.name, prompt.description]))
      .toEqual(prompts.map((prompt) => [prompt.name, prompt.description]));
  });

  it('serves the shared checklist on demand without UI support or a plug-in', async () => {
    const client = await connect();
    try {
      const uri = 'lightroom://skills/library-writes';
      const checklist = fs.readFileSync(path.resolve('..', 'skills/references/library-writes.md'), 'utf8')
        .replace(/\r\n/g, '\n');
      expect((await client.listResources()).resources).toContainEqual(
        expect.objectContaining({ uri, mimeType: 'text/markdown' }),
      );
      expect((await client.readResource({ uri })).contents).toEqual([
        { uri, mimeType: 'text/markdown', text: checklist },
      ]);
      await expect(client.readResource({ uri: uri + '/missing' })).rejects.toThrow();
      for (const name of ['photo-culling', 'catalog-cleanup', 'photo-keywording']) {
        const { messages } = await client.getPrompt({ name });
        const content = messages[0].content;
        expect(content).toMatchObject({ type: 'text', text: expect.stringContaining(uri) });
        if (content.type === 'text') {
          expect(content.text).not.toContain(checklist.trim());
          expect(content.text).not.toContain('../references/');
        }
      }
    } finally {
      await client.close();
    }
  });

  it('declares the joined, trimmed text Claude Desktop compares with each served prompt', async () => {
    const client = await connect();
    const declared = readManifestPrompts();
    const served = await Promise.all(declared.map(async (prompt) => {
      const { messages } = await client.getPrompt({ name: prompt.name });
      return messages.map((message) => (message.content.type === 'text' ? message.content.text : ''))
        .join('\n').trim();
    }));
    await client.close();

    expect(declared.length).toBeGreaterThan(0);
    for (const [index, prompt] of declared.entries()) {
      expect(prompt.arguments).toBeUndefined();
      expect(prompt.text).not.toMatch(/\$\{arguments\.\w+\}/);
      expect(prompt.text).toBe(served[index]);
    }
  });
});
