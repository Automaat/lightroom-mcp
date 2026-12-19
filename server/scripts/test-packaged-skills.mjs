// Run an unpacked server or compiled executable with a private home and two mock plug-in ports.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';

const root = new URL('../../', import.meta.url);
const { prompts } = JSON.parse(await readFile(new URL('mcpb/manifest.json', root), 'utf8'));
const checklist = await readFile(new URL('skills/references/library-writes.md', root), 'utf8');
const entry = resolve(process.argv[2]);
const home = await mkdtemp(join(tmpdir(), 'skills-'));
const sockets = [];
async function mockPort() {
  const server = createServer(socket => socket.resume());
  sockets.push(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return String(server.address().port);
}

const client = new Client({ name: 'packaged-skills', version: '1' });
try {
  const js = entry.endsWith('.js');
  await client.connect(new StdioClientTransport({
    command: js ? process.execPath : entry,
    args: js ? [entry] : [],
    cwd: home,
    env: {
      // Keep fallback Unix socket paths short even in a deeply nested temporary directory.
      HOME: home, USERPROFILE: home, APPDATA: home, TMPDIR: '.',
      LIGHTROOM_MCP_REQUEST_PORT: await mockPort(),
      LIGHTROOM_MCP_RESPONSE_PORT: await mockPort(),
      LIGHTROOM_MCP_READ_ONLY: 'true',
    },
  }));
  const listed = await client.listPrompts();
  assert.deepEqual(listed.prompts.map(p => p.name), prompts.map(p => p.name));
  for (const { name, description, text } of prompts) {
    const result = await client.getPrompt({ name });
    assert.equal(result.description, description);
    assert.deepEqual(result.messages, [{ role: 'user', content: { type: 'text', text } }]);
  }
  const uri = 'lightroom://skills/library-writes';
  assert.ok((await client.listResources()).resources.some(r => r.uri === uri));
  const result = await client.readResource({ uri });
  assert.equal(result.contents[0].text, checklist.replace(/\r\n/g, '\n'));
  console.log(`Verified ${prompts.length} prompts and the shared checklist in ${entry}`);
} finally {
  await client.close();
  for (const server of sockets) server.close();
  await rm(home, { recursive: true, force: true });
}
