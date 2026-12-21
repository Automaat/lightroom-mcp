// Run an unpacked server or compiled executable with a private home and two mock plug-in ports.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';

const root = new URL('../../', import.meta.url);
const { prompts } = JSON.parse(await readFile(new URL('mcpb/manifest.json', root), 'utf8'));
const checklist = await readFile(new URL('skills/references/library-writes.md', root), 'utf8');
const entry = resolve(process.argv[2]);
const js = entry.endsWith('.js');
const command = js ? process.execPath : entry;
const args = js ? [entry] : [];
const home = await mkdtemp(join(tmpdir(), 'skills-'));
const privateEnv = { HOME: home, USERPROFILE: home, APPDATA: home, TMPDIR: '.' };
const sockets = [];
async function mockPort() {
  const server = createServer(socket => socket.resume());
  sockets.push(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return String(server.address().port);
}

async function checkDelivery(text) {
  const example = /```json\n([\s\S]+?)\n```/.exec(text);
  assert.ok(example, 'Missing export quality example');
  const { expect, manifest } = JSON.parse(example[1]);
  assert.equal(expect.gps, false);
  // Never open paths from the example. Only the synthetic file exists here.
  const path = join(home, 'private-proof.jpg');
  await writeFile(path, 'proof', { flag: 'wx' });
  const rows = manifest.map(row => ({ ...row, path }));
  await writeFile(join(home, 'proof.json'), JSON.stringify({ expect, manifest: rows }), { flag: 'wx' });

  function verify() {
    const result = spawnSync(command, [...args, 'verify-export', 'proof.json'], {
      cwd: home, env: { ...privateEnv, PATH: home }, encoding: 'utf8',
    });
    assert.equal(result.status, 1, result.stderr);
    assert.doesNotMatch(result.stdout, /private|photo-1|GPSLatitude|sRGB/);
    const report = JSON.parse(result.stdout);
    assert.equal(report.ok, false);
    assert.deepEqual(report.results.slice(1), [
      { row: 2, status: 'not_checked', reason: 'failed' },
      { row: 3, status: 'not_checked', reason: 'uncertain' },
    ]);
    return report.results[0];
  }
  assert.equal(verify().status, 'exiftool_unavailable');
  if (process.platform !== 'win32') {
    const tags = {
      'File:FileType': 'JPEG', 'File:ImageWidth': 1800, 'File:ImageHeight': 1200,
      'ICC_Profile:ProfileDescription': 'sRGB IEC61966-2.1', 'IPTC:CopyrightNotice': 'private',
      'GPS:GPSLatitude': 42,
    };
    await writeFile(join(home, 'exiftool'),
      `#!${process.execPath}\nconsole.log(JSON.stringify(${JSON.stringify([tags])}));\n`,
      { flag: 'wx', mode: 0o700 });
    assert.deepEqual(verify(), {
      row: 1, status: 'mismatch', mismatches: ['gps'], bytes: 5, width: 1800, height: 1200,
      profile: true, rights: true, gps: true,
    });
  }
}

const client = new Client({ name: 'packaged-skills', version: '1' });
try {
  await client.connect(new StdioClientTransport({
    command, args,
    cwd: home,
    env: {
      // Keep fallback Unix socket paths short even in a deeply nested temporary directory.
      ...privateEnv,
      LIGHTROOM_MCP_TOOLSETS: 'core',
      LIGHTROOM_MCP_REQUEST_PORT: await mockPort(),
      LIGHTROOM_MCP_RESPONSE_PORT: await mockPort(),
      LIGHTROOM_MCP_READ_ONLY: 'true',
    },
  }));
  const listed = await client.listPrompts();
  assert.deepEqual(listed.prompts.map(p => p.name), prompts.map(p => p.name));
  const tools = (await client.listTools()).tools.map(tool => tool.name);
  assert.ok(!tools.includes('preview_favorites') && !tools.includes('export_photos'));
  assert.ok(!tools.includes('compare_edits') && !tools.includes('approve_batch'));
  for (const name of ['wedding-workflow', 'real-estate-editing', 'reference-style-matching']) {
    const { messages } = await client.getPrompt({ name });
    const instructions = messages[0].content.text;
    assert.match(instructions, /Lightroom Classic 14\.3\+/);
    assert.match(instructions, /On older versions[^.]*stop at a proposal/);
    assert.match(instructions, /explicit approval[^.]*batch/);
  }
  const proofing = await client.getPrompt({ name: 'client-proofing' });
  assert.match(proofing.messages[0].content.text, /LIGHTROOM_MCP_TOOLSETS/);
  const quality = await client.getPrompt({ name: 'export-quality-control' });
  await checkDelivery(quality.messages[0].content.text);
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
