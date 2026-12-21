export const comparisonApp = String.raw`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<title>Compare Develop edits</title>
<style>
:root { color-scheme:light dark; font:14px/1.5 system-ui; --line:color-mix(in srgb,CanvasText 18%,transparent);
  --accent:light-dark(#006857,#72ddc6); --muted:light-dark(#4e5965,#b6c0cd) }
body { margin:0; overflow-wrap:anywhere; font-variant-numeric:tabular-nums }
article { max-width:760px; margin:auto; padding:16px }
header, footer, .legend { display:flex; gap:8px; align-items:center; justify-content:space-between; flex-wrap:wrap }
h1 { margin:0; font-size:19px; letter-spacing:-.02em }
p { margin:6px 0 }
small, .legend { color:var(--muted); font-size:13px }
label { font-weight:600; min-width:0; max-width:100% }
select, button { font:inherit; border:1px solid var(--line); padding:8px; border-radius:7px; max-width:100% }
select { display:block; width:clamp(170px,32vw,260px); background:Canvas; color:CanvasText }
button { padding:9px 16px; font-weight:600; color:white; background:#006452; cursor:pointer }
button:disabled { color:var(--muted); background:Canvas; cursor:default }
:focus-visible { outline:3px solid var(--accent); outline-offset:3px }
#issues { border-left:3px solid #c68023; padding-left:10px }
#issues:empty { display:none }
.legend { margin:12px 0 6px }
#stage { position:relative; margin:auto; border-radius:8px; --split:50%; background:#1b2025 }
img { display:block; width:100%; border-radius:inherit }
#after { position:absolute; inset:0; clip-path:inset(0 0 0 var(--split)) }
#stage::after { content:""; position:absolute; inset:0 auto 0 var(--split); width:2px; background:white;
  box-shadow:0 0 3px #111; pointer-events:none; transform:translateX(-1px) }
input { position:absolute; inset:0; width:100%; height:100%; margin:0; cursor:ew-resize; opacity:0; appearance:none }
input::-webkit-slider-thumb { appearance:none; width:1px; height:100% }
input::-moz-range-thumb { width:1px; border:0 }
#stage:focus-within { outline:3px solid var(--accent); outline-offset:3px }
#handle { position:absolute; left:var(--split); top:50%; transform:translate(-50%,-50%); pointer-events:none;
  background:white; color:#19242c; border-radius:50%; width:32px; text-align:center; line-height:32px;
  box-shadow:0 1px 5px #0007; font-size:18px; z-index:1 }
#plots { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:16px; margin:14px 0 }
figure { margin:0; color:var(--muted) }
figure+figure { color:var(--accent) }
figcaption, caption { font-weight:600; text-align:left }
canvas { display:block; width:100%; height:60px; border-bottom:1px solid var(--line); margin:4px 0 }
table { width:100%; border-collapse:collapse; text-align:left; table-layout:fixed }
td, th { padding:6px 6px 6px 0; border-bottom:1px solid var(--line); vertical-align:top }
thead { color:var(--muted); font-size:13px }
thead th:first-child { width:40% }
tbody th { font-weight:400 }
td:last-child { color:var(--accent); font-weight:600 }
footer { margin-top:10px }
[role=status] { flex:1 1 200px }
@media(max-width:420px) { article { padding:12px } #plots { gap:8px } label, select { width:100% } }
</style></head>
<body><article>
<header><div><h1>Compare edits</h1><small id="source"></small></div>
<label hidden>Variant<select></select></label></header>
<div id="issues" role="alert"></div>
<main hidden>
<div class="legend"><span>Before</span><output for="split"></output><strong></strong></div>
<div id="stage"><img id="before" alt="Baseline"><img id="after" alt="Variant">
<span id="handle" aria-hidden="true">↔</span>
<input id="split" type="range" min="0" max="100" value="50" aria-label="Before and after split"></div>
<div id="plots" aria-label="Luma histograms"></div>
<table><caption>Develop settings</caption>
<thead><tr><th>Setting</th><th>Before</th><th>After</th></tr></thead><tbody></tbody></table>
</main>
<footer><p role="status">Waiting for exports…</p><button disabled hidden>Approve and apply</button></footer>
</article><script>
const $ = selector => document.querySelector(selector);
const picker = $("select"), approve = $("button"), split = $("input"), statusLine = $("[role=status]");
let ready = false, tools = false, serial = 0, review, pending, input;
function send(message) { parent.postMessage({ jsonrpc:"2.0", ...message }, "*"); }
function add(parent, tag, value) {
  const node = document.createElement(tag);
  node.textContent = value;
  parent.append(node);
  return node;
}
function data(result) {
  if (!result || result.isError) throw Error();
  return result.structuredContent ?? JSON.parse(result.content[0].text);
}
function samePatch(a, b) {
  return Object.keys(a).length === Object.keys(b).length &&
    Object.keys(a).every(key => JSON.stringify(a[key]) === JSON.stringify(b[key]));
}
function clear(message) {
  serial++;
  review = undefined;
  approve.disabled = approve.hidden = $("main").hidden = $("label").hidden = true;
  picker.replaceChildren();
  $("#source").textContent = $("#issues").textContent = "";
  $("#before").removeAttribute("src");
  $("#after").removeAttribute("src");
  $("#plots").replaceChildren();
  $("tbody").replaceChildren();
  statusLine.textContent = message;
}
split.oninput = () => {
  const value = split.value + "%";
  $("#stage").style.setProperty("--split", value);
  $("output").textContent = value + " before";
  split.setAttribute("aria-valuetext", value + " before, " + (100 - split.value) + "% after");
};
function plot(title, stats, peak) {
  const figure = add($("#plots"), "figure", "");
  add(figure, "figcaption", title);
  const canvas = add(figure, "canvas", "");
  canvas.width = 512;
  canvas.height = 120;
  canvas.setAttribute("role", "img");
  const bin = stats.histogram.indexOf(Math.max(...stats.histogram));
  canvas.setAttribute("aria-label", title + " luma histogram, peak at " + bin*4 + "–" + (bin*4+3));
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = getComputedStyle(figure).color;
  stats.histogram.forEach((v,i) => ctx.fillRect(i*8,120,7,-120*v/peak));
  const percent = n => (n*100).toFixed(1) + "%";
  add(figure, "small", "Mean luma " + stats.mean_luminance.toFixed(1) + " / 255");
  add(add(figure, "div", ""), "small",
    "Shadows " + percent(stats.shadow_fraction) + " · Highlights " + percent(stats.highlight_fraction));
}
function select() {
  const { report, frames, writable } = review;
  const index = Number(picker.value), frame = frames[index];
  approve.disabled = true;
  review.selected = undefined;
  if (!frame?.data || !index) return;
  const before = report.tiles[0].stats, after = report.tiles[index].stats;
  $("#stage").style.maxWidth = Math.min(720, 410 * before.width / before.height) + "px";
  $("#before").src = frames[0].src;
  $("#after").src = frame.src;
  $("#after").alt = $(".legend strong").textContent = frame.label;
  split.oninput();
  $("#plots").replaceChildren();
  const peak = Math.max(...before.histogram, ...after.histogram);
  plot("Before", before, peak);
  plot(frame.label, after, peak);
  $("tbody").replaceChildren();
  for (const [key, value] of Object.entries(frame.settings)) {
    const row = add($("tbody"), "tr", "");
    add(row, "th", key).scope = "row";
    add(row, "td", JSON.stringify(report.baseline_settings?.[key]) ?? "Unavailable");
    add(row, "td", JSON.stringify(value));
  }
  $("main").hidden = approve.hidden = false;
  approve.textContent = "Approve and apply “" + frame.label + "”";
  statusLine.textContent = writable ? "Creates a snapshot first. Skips a changed source." : "Preview only. Approval unavailable.";
  review.selected = frame;
  approve.disabled = !writable;
}
picker.onchange = select;
async function decode(frame, tile, report, index) {
  if (frame.error) return frame;
  const stats = tile.stats;
  if (tile.tile !== index+1 || tile.error || tile.requested_id !== frame.label || tile.label !== frame.label ||
      tile.photo_id !== report.photo_id || tile.revision !== report.revision || frame.copy_id !== tile.copy_id ||
      tile.rendered_by !== "export" || tile.freshness !== "at_render" ||
      (index && !samePatch(frame.settings, tile.settings)) ||
      !Array.isArray(stats?.histogram) || stats.histogram.length !== 64 ||
      stats.width !== report.tiles[0].stats.width || stats.height !== report.tiles[0].stats.height) throw Error();
  const image = new Image();
  image.src = "data:image/jpeg;base64," + frame.data;
  try { await image.decode(); } catch { return { label:frame.label, error:"Cannot decode export" }; }
  if (image.naturalWidth !== stats.width || image.naturalHeight !== stats.height)
    return { label:frame.label, error:"Export dimensions changed" };
  return { ...frame, src:image.src };
}
async function show(result, token) {
  if (result?.isError) {
    statusLine.textContent = result.content?.find(block => block.type === "text")?.text || "Comparison failed.";
    return;
  }
  const report = data(result);
  const c = result._meta?.comparison;
  if (!c) {
    statusLine.textContent = report.error || (report.proposal ? "Render the proposed settings as a variant to compare them."
      : "No verified pair. Check the comparison report and plug-in version.");
    return;
  }
  if (c.photo_id !== report.photo_id || c.catalog_id !== report.catalog_id || c.uuid !== report.uuid ||
      c.revision !== report.revision || !/^[a-f0-9]{64}$/i.test(c.revision) ||
      c.frames.length !== report.tiles.length || c.frames[0].label !== "Baseline" ||
      (input && (input.photo_id !== c.requested.photo_id ||
        input.variants?.length !== c.frames.length - 1 ||
        input.variants.some((v,i) => v.label !== c.frames[i+1].label ||
          !samePatch(v.settings, c.requested.variants[i].settings))))) throw Error();
  const frames = await Promise.all(c.frames.map((frame,i) => decode(frame, report.tiles[i], report, i)));
  if (token !== serial) return;
  $("#source").textContent = "Photo " + c.photo_id + " · 8-bit JPEG exports · HDR headroom unknown";
  if (!c.verified) add($("#issues"), "p", report.error || "Incomplete comparison. Check cleanup and view restoration.");
  frames.forEach((frame,i) => {
    if (frame.error) add($("#issues"), "p", frame.label + " · " + frame.error);
    if (!i) return;
    const option = add(picker, "option", frame.label + (frame.error ? " (unavailable)" : ""));
    option.value = i;
    option.disabled = !!frame.error;
  });
  const first = frames.findIndex((f,i) => i > 0 && !f.error);
  if (frames[0].error || first < 1) {
    statusLine.textContent = "No aligned pair. Compare again.";
    return;
  }
  const { width, height } = report.tiles[0].stats;
  $("#source").textContent += " · " + width + " × " + height;
  const writable = tools && result._meta.canApprove === true && c.verified === true &&
    report.complete === true && report.view_restored === true && !frames.some(f => f.error);
  review = { frames, report, writable };
  $("label").hidden = false;
  picker.value = first;
  split.value = 50;
  select();
}
approve.onclick = event => {
  if (!event.isTrusted || !review?.writable || pending || approve.disabled) return;
  const { report, frames, selected:frame } = review;
  if (!frame?.settings || frame !== frames[Number(picker.value)]) return;
  pending = { id:"apply-" + (++serial), report, frame };
  review = undefined;
  picker.disabled = approve.disabled = true;
  statusLine.textContent = "Checking the source and applying…";
  send({ id:pending.id, method:"tools/call", params:{ name:"set_develop_settings", arguments:{
    photo_id:report.photo_id, settings:frame.settings, expected_revision:report.revision,
    pre_edit_snapshot:true, verify:true
  } } });
};
function finish(msg) {
  const { report, frame } = pending;
  pending = undefined;
  picker.disabled = false;
  approve.hidden = true;
  $("label").hidden = true;
  try {
    const result = data(msg.result), row = result.results[0];
    if (result.catalog_id !== report.catalog_id || result.results.length !== 1 ||
        row.photo_id !== report.photo_id || result.dry_run !== false) throw Error();
    // Busy photos are skipped before the plug-in reads their UUID.
    if (row.state === "conflict" && !row.applied && result.applied === 0 &&
        (row.uuid === undefined || row.uuid === report.uuid)) {
      statusLine.textContent = "Source changed or busy. No edit applied. Compare again.";
    } else if (row.uuid !== report.uuid) {
      throw Error();
    } else if (result.success && row.state === "unchanged") {
      statusLine.textContent = "Already matches this variant. No edit needed.";
    } else if (result.success && row.state === "verified" && row.applied && result.applied === 1 &&
        Object.entries(frame.settings).every(([key,v]) => JSON.stringify(row.settings[key].requested) === JSON.stringify(v))) {
      statusLine.textContent = "Applied and verified “" + frame.label + "”." +
        (row.snapshot_id ? " Snapshot " + row.snapshot_id : "");
    } else throw Error();
  } catch {
    statusLine.textContent = "Edit unconfirmed. Inspect Lightroom History before retrying.";
  }
}
window.addEventListener("message", event => {
  const msg = event.data;
  if (event.source !== parent || msg?.jsonrpc !== "2.0") return;
  if (!ready) {
    if (msg.id !== "init" || msg.result?.protocolVersion !== "2026-01-26") return;
    ready = true;
    tools = !!msg.result.hostCapabilities?.serverTools;
    send({ method:"ui/notifications/initialized", params:{} });
  } else if (msg.method === "ui/resource-teardown") {
    ready = false;
    pending = input = undefined;
    clear("Closed");
    send({ id:msg.id, result:{} });
  } else if (pending) {
    if (msg.id === pending.id && !msg.method) finish(msg);
  } else if (msg.method === "ui/notifications/tool-result") {
    clear("Checking exports…");
    const token = serial;
    show(msg.params, token).catch(() => {
      if (token === serial) clear("Comparison mismatch. Compare again.");
    });
  } else if (["ui/notifications/tool-input","ui/notifications/tool-input-partial","ui/notifications/tool-cancelled"].includes(msg.method)) {
    input = msg.method === "ui/notifications/tool-input" ? msg.params?.arguments : undefined;
    clear(input ? "Waiting for exports…" : "No active comparison.");
  }
});
new ResizeObserver(() => {
  if (ready) send({ method:"ui/notifications/size-changed", params:{ height:$("article").offsetHeight } });
}).observe($("article"));
send({ id:"init", method:"ui/initialize", params:{
  protocolVersion:"2026-01-26", appInfo:{ name:"Lightroom edit comparison", version:"1.0.0" }, appCapabilities:{}
} });
</script></body></html>`;
