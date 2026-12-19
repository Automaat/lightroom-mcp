import type { Server, Tool } from "@modelcontextprotocol/server";

const resource = {
  uri: "ui://lightroom/culling-board-v1.html",
  name: "Lightroom culling board",
  mimeType: "text/html;profile=mcp-app",
};
const ui = { csp: { connectDomains: [], resourceDomains: [] } };

export function registerCullingBoard(server: Server, tools: Tool[]) {
  function supported() {
    const extension = server.getClientCapabilities()?.extensions?.["io.modelcontextprotocol/ui"];
    return typeof extension === "object" && extension !== null && "mimeTypes" in extension
      && Array.isArray(extension.mimeTypes) && extension.mimeTypes.includes(resource.mimeType);
  }

  server.setRequestHandler("tools/list", async () => ({
    tools: supported() ? tools.map(tool => tool.name === "get_culling_board"
      ? { ...tool, _meta: { ui: { resourceUri: resource.uri } } } : tool) : tools,
  }));
  server.setRequestHandler("resources/list", async () => ({
    resources: supported() ? [{ ...resource, _meta: { ui } }] : [],
  }));
  server.setRequestHandler("resources/read", async ({ params }) => {
    if (!supported() || params.uri !== resource.uri) throw new Error("Unknown UI resource");
    return { contents: [{ ...resource, text: html, _meta: { ui } }] };
  });
  return supported;
}

// Static resource. All photo data arrives after initialization through the host.
const html = String.raw`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<title>Culling board</title>
<style>
:root { color-scheme:light dark; font:14px/1.5 system-ui; --line:color-mix(in srgb, CanvasText 22%, transparent) }
body { margin:12px }
header, footer { display:flex; flex-wrap:wrap; align-items:center; gap:8px }
strong { font-size:17px; margin-right:auto }
button, select { font:inherit; border:1px solid var(--line); background:Canvas; color:CanvasText; padding:6px 12px; border-radius:8px }
button:enabled, label { cursor:pointer }
button:disabled { opacity:.55 }
#approve:enabled { color:white; background:#126451 }
main { display:grid; grid-template-columns:repeat(auto-fit,minmax(min(150px,100%),1fr)); gap:10px; margin:12px 0 }
main.pair { grid-template-columns:repeat(2,minmax(0,1fr)) }
label { border:2px solid var(--line); border-radius:10px; padding:6px; min-width:0; overflow-wrap:anywhere }
label:has(:checked) { border-color:#189477; background:color-mix(in srgb,#189477 12%,Canvas) }
canvas { display:block; width:100%; border-radius:5px; background:#202020; margin-bottom:6px }
input { accent-color:#126451; vertical-align:middle }
small { display:block; margin:4px; font-size:13px }
b { color:light-dark(#116551,#82dfc4) }
footer { position:sticky; bottom:0; background:Canvas; padding:8px 0; border-top:1px solid var(--line) }
[hidden] { display:none }
</style></head>
<body>
<header><strong>Culling board</strong><button id="compare" disabled>Compare two</button></header>
<p id="info">Waiting for previews…</p>
<main></main>
<footer hidden>
  <select aria-label="Flag selected photos"><option value="pick">Pick</option><option value="reject">Reject</option><option value="none">Clear flag</option></select>
  <button id="approve" disabled>Approve</button>
</footer>
<div role="status" id="status"></div>
<script>
const grid = document.querySelector("main");
const compare = document.querySelector("#compare");
const approve = document.querySelector("#approve");
const flag = document.querySelector("select");
const info = document.querySelector("#info");
const statusLine = document.querySelector("#status");
const footer = document.querySelector("footer");
const flags = { pick: 1, none: 0, reject: -1 };
const names = ["Rejected", "Unflagged", "Picked"];
let initialized = false, serverTools = false, generation = 0, pending, entries = [];
function send(message) {
  window.parent.postMessage({ jsonrpc:"2.0", ...message }, "*");
}
function reset(message) {
  generation++;
  entries = [];
  pending = undefined;
  grid.replaceChildren();
  grid.className = "";
  compare.disabled = true;
  compare.textContent = "Compare two";
  footer.hidden = true;
  approve.disabled = true;
  flag.value = "pick";
  statusLine.textContent = "";
  info.textContent = message;
}
function selected() {
  return entries.filter(({ box }) => box.checked && grid.contains(box) && !box.disabled);
}
function changes() {
  const unique = new Map();
  for (const { tile } of selected()) {
    if (tile.pickStatus !== flags[flag.value]) unique.set(tile.photo_id, tile);
  }
  return [...unique.values()];
}
function update() {
  compare.disabled = !grid.className && selected().length !== 2;
  const count = changes().length;
  approve.disabled = footer.hidden || !count || pending !== undefined;
  approve.textContent = "Approve " + count + (count === 1 ? " change" : " changes");
}
flag.onchange = update;
compare.onclick = () => {
  const pair = !grid.className;
  const shown = pair ? selected() : entries;
  grid.className = pair ? "pair" : "";
  compare.textContent = pair ? "Show all" : "Compare two";
  grid.replaceChildren(...shown.map(entry => entry.card));
  update();
};
approve.onclick = () => {
  const approved = changes();
  if (footer.hidden || approve.disabled || !approved.length || pending !== undefined) return;
  pending = "flags-" + generation;
  for (const { box } of entries) box.disabled = true;
  approve.disabled = compare.disabled = flag.disabled = true;
  statusLine.textContent = "Waiting for Lightroom…";
  send({ id:pending, method:"tools/call", params:{ name:"set_rating_and_flag", arguments:{
    photo_ids:approved.map(t => t.photo_id), flag:flag.value,
    flag_revisions:approved.map(t => t.flag_revision)
  } } });
};
function show(result) {
  reset("Preview unavailable. Request the board again.");
  if (result.isError) return;
  const page = result.structuredContent || JSON.parse(result.content[0].text);
  const image = result.content[1];
  if (!Array.isArray(page.tiles) || image?.type !== "image" || image.mimeType !== "image/jpeg") return;
  const ticket = generation;
  const sheet = new Image();
  sheet.onload = () => {
    if (ticket !== generation || sheet.naturalWidth !== page.width || sheet.naturalHeight !== page.height) return;
    const w = page.width / page.columns, h = page.height / page.rows;
    page.tiles.forEach((tile, index) => {
      if (tile.error || tile.tile !== index + 1 || !Number.isSafeInteger(tile.photo_id)
        || tile.photo_id < 1 || !tile.flag_revision || ![-1,0,1].includes(tile.pickStatus)) return;
      const card = document.createElement("label");
      const canvas = document.createElement("canvas");
      canvas.width = w;
      canvas.height = h;
      canvas.getContext("2d").drawImage(sheet, index % page.columns * w, Math.floor(index / page.columns) * h, w,h,0,0,w,h);
      const box = document.createElement("input");
      box.type = "checkbox";
      box.onchange = update;
      const caption = document.createElement("small");
      caption.textContent = names[tile.pickStatus + 1];
      if (tile.suggested_keeper) {
        const badge = document.createElement("b");
        badge.textContent = " · Suggested keeper";
        caption.append(badge);
      }
      card.append(canvas, box, " Photo " + tile.photo_id, caption);
      entries.push({ card, box, tile });
      grid.append(card);
    });
    const tail = page.remaining_ids?.length || 0;
    info.textContent = entries.length + " of " + page.tiles.length + " cached previews. "
      + (tail ? tail + " pending. Request remaining IDs separately. " : "")
      + "Select two to compare.";
    footer.hidden = !entries.length || !serverTools || result._meta?.canFlag !== true;
    if (footer.hidden) statusLine.textContent = "Review only. Flag changes are unavailable.";
    flag.disabled = false;
    update();
  };
  sheet.src = "data:image/jpeg;base64," + image.data;
}
window.addEventListener("message", event => {
  const msg = event.data;
  if (event.source !== window.parent || msg?.jsonrpc !== "2.0") return;
  if (!initialized) {
    if (msg.id !== "init" || msg.result?.protocolVersion !== "2026-01-26") return;
    initialized = true;
    serverTools = !!msg.result.hostCapabilities?.serverTools;
    send({ method:"ui/notifications/initialized", params:{} });
    return;
  }
  if (msg.method === "ui/resource-teardown") {
    reset("Closed");
    initialized = false;
    send({ id:msg.id, result:{} });
  } else if (msg.method === "ui/notifications/tool-result") {
    try { show(msg.params); } catch { reset("Invalid preview result."); }
  } else if (["ui/notifications/tool-input","ui/notifications/tool-input-partial","ui/notifications/tool-cancelled"].includes(msg.method)) {
    reset("Waiting for previews…");
  } else if (pending !== undefined && msg.id === pending) {
    pending = undefined;
    footer.hidden = true;
    const result = msg.result;
    let summary;
    try { summary = result?.structuredContent || JSON.parse(result.content[0].text); } catch {}
    statusLine.textContent = !msg.error && !result?.isError && summary?.success
      ? "Updated " + summary.updated + " photos. Refresh the board to continue."
      : "Flags unconfirmed. Refresh the board and check Lightroom before retrying.";
  }
});
if (typeof ResizeObserver !== "undefined") new ResizeObserver(() => {
  if (initialized) send({ method:"ui/notifications/size-changed", params:{ height:document.body.offsetHeight + 24 } });
}).observe(document.body);
send({ id:"init", method:"ui/initialize", params:{
  protocolVersion:"2026-01-26", appInfo:{ name:"Lightroom culling board", version:"1.0.0" }, appCapabilities:{}
} });
</script></body></html>`;
