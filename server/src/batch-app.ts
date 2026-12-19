export const batchApp = String.raw`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>Review batch changes</title>
<style>
:root { color-scheme:light dark; font:14px/1.5 system-ui; --line:color-mix(in srgb, CanvasText 18%, transparent) }
body { margin:14px; overflow-wrap:anywhere }
h1 { font-size:19px; margin:0 }
p { margin:6px 0 }
section { padding:10px 0; border-top:1px solid var(--line) }
small { display:block; font-size:13px; opacity:.85 }
aside { border-left:3px solid #bc8126; padding-left:10px; margin:12px 0 }
footer { position:sticky; bottom:0; background:Canvas; padding:10px 0; border-top:1px solid var(--line) }
button { font:inherit; border:1px solid var(--line); background:Canvas; color:CanvasText; padding:6px 12px; border-radius:8px; cursor:pointer }
#approve { background:#126451; color:white }
progress { width:100%; accent-color:#126451 }
</style></head>
<body><h1>Review batch changes</h1><main></main>
<footer><progress hidden></progress><p role="status">Waiting for a proposal…</p>
<button id="approve" hidden>Approve</button> <button id="cancel" hidden>Cancel</button>
<button id="next" hidden>Review latest proposal</button></footer>
<script>
const main = document.querySelector("main"), statusLine = document.querySelector("[role=status]");
const approve = document.querySelector("#approve"), cancel = document.querySelector("#cancel");
const progress = document.querySelector("progress");
const next = document.querySelector("#next");
let initialized = false, tools = false, current, pending, serial = 0, queued, showingOutcome = false;
function send(message) { window.parent.postMessage({ jsonrpc:"2.0", ...message }, "*"); }
function add(parent, tag, text) {
  const node = document.createElement(tag);
  node.textContent = text;
  parent.append(node);
  return node;
}
function clear(message) {
  main.replaceChildren();
  approve.hidden = cancel.hidden = progress.hidden = true;
  current = pending = undefined;
  statusLine.textContent = message;
}
function data(result) {
  if (!result || result.isError) throw Error();
  return result.structuredContent || JSON.parse(result.content[0].text);
}
function show(result) {
  clear("");
  const { proposal: p, proposal_id } = data(result);
  const ai = p.action === "update_ai_settings";
  if ((!ai && p.action !== "set_develop_settings") || p.pre_edit_snapshot !== true ||
      !Array.isArray(p.changes) || !Array.isArray(p.excluded) || !Array.isArray(p.warnings)) throw Error();
  add(main, "strong", (ai ? "Update AI settings" : "Develop settings") + " · " + p.changes.length + " photos");
  add(main, "small", "Catalog " + p.catalog_id);
  const notes = add(main, "aside", "Create a snapshot before each edit.");
  for (const warning of p.warnings) add(notes, "p", warning);
  for (const row of p.changes) {
    const card = add(main, "section", "");
    add(card, "strong", "Photo " + row.photo_id);
    add(card, "small", row.uuid);
    if (ai) add(card, "p", "Update AI settings · " + row.ai_components + " mask components");
    else for (const [key, field] of Object.entries(row.settings)) {
      add(card, "p", key + " · " + (JSON.stringify(field.before) ?? "unavailable") + " → " +
        JSON.stringify(field.requested) + (field.status === "unchanged" ? " (unchanged)" : ""));
    }
  }
  for (const row of p.excluded) add(main, "small", "Excluded " + row.photo_id + " · " + row.reason);
  if (!p.changes.length) { statusLine.textContent = "No eligible changes."; return; }
  if (!tools || !proposal_id || result._meta?.canApprove !== true) {
    statusLine.textContent = "Preview only. Approval is unavailable here.";
    return;
  }
  current = { proposal:p, proposal_id };
  approve.textContent = "Approve " + p.changes.length + (p.changes.length === 1 ? " photo" : " photos");
  cancel.textContent = "Cancel";
  approve.hidden = cancel.hidden = false;
}
function decide(decision) {
  if (!current) return;
  const id = "batch-" + (++serial);
  pending = { id, operation:current.proposal_id, decision };
  approve.hidden = true;
  cancel.hidden = decision === "cancel";
  cancel.textContent = "Stop";
  progress.hidden = cancel.hidden;
  progress.removeAttribute("value");
  statusLine.textContent = cancel.hidden ? "Discarding…" : "Applying edits · Operation " + pending.operation;
  send({ id, method:"tools/call", params:{ name:"approve_batch", arguments:{ ...current, decision },
    _meta:{ progressToken:id } } });
  current = undefined;
}
function receive(result) {
  // Host notifications can start a different preview before our tools/call
  // returns. Keep Stop and the outcome tied to the original operation.
  if (pending || showingOutcome) {
    queued = result;
    next.hidden = !queued;
    next.disabled = !!pending;
    return;
  }
  if (!result) return clear("Waiting for a proposal…");
  try { show(result); } catch { clear("Invalid proposal. Preview again."); }
}
next.onclick = () => {
  if (pending || !queued) return;
  const result = queued;
  queued = undefined;
  next.hidden = true;
  showingOutcome = false;
  receive(result);
};
approve.onclick = () => decide("approve");
cancel.onclick = () => {
  if (!pending) return decide("cancel");
  cancel.hidden = true;
  send({ method:"notifications/cancelled", params:{ requestId:pending.id, reason:"Stop batch" } });
  statusLine.textContent = "Stop requested. Check get_operation_status with " + pending.operation + " before retrying.";
};
function finish(msg) {
  const { operation, decision } = pending;
  pending = undefined;
  showingOutcome = true;
  next.disabled = false;
  progress.hidden = cancel.hidden = true;
  try {
    const result = data(msg.result);
    if (decision === "cancel" && result.cancelled) { clear("Discarded. No edits made."); return; }
    const report = add(main, "section", "");
    add(report, "strong", "Results");
    for (const row of result.results) {
      add(report, "p", "Photo " + row.photo_id + " · " + row.state +
        (row.snapshot_id ? " · Snapshot " + row.snapshot_id : "") + (row.reason ? " · " + row.reason : ""));
    }
    for (const key of ["remaining_ids","ai_updated_ids","ai_failed_ids","pending_ai_ids"]) {
      if (result[key]?.length) add(report, "p", key + " · " + result[key].join(", "));
    }
    add(report, "p", result.recovery);
    statusLine.textContent = (result.success ? "Complete" : "Incomplete") + " · " + result.applied + " applied";
  } catch {
    statusLine.textContent = "Unconfirmed. Check get_operation_status with " + operation + " and inspect History before retrying.";
  }
}
window.addEventListener("message", event => {
  const msg = event.data;
  if (event.source !== window.parent || msg?.jsonrpc !== "2.0") return;
  if (!initialized) {
    if (msg.id !== "init" || msg.result?.protocolVersion !== "2026-01-26") return;
    tools = !!msg.result.hostCapabilities?.serverTools;
    initialized = true;
    send({ method:"ui/notifications/initialized", params:{} });
  } else if (msg.method === "ui/resource-teardown") {
    queued = undefined;
    next.hidden = true;
    showingOutcome = false;
    clear("Closed");
    initialized = false;
    send({ id:msg.id, result:{} });
  } else if (msg.method === "ui/notifications/tool-result") {
    receive(msg.params);
  } else if (["ui/notifications/tool-input","ui/notifications/tool-input-partial","ui/notifications/tool-cancelled"].includes(msg.method)) {
    receive(undefined);
  } else if (pending && msg.method === "notifications/progress" && msg.params?.progressToken === pending.id) {
    if (msg.params.total > 0) {
      progress.max = msg.params.total;
      progress.value = msg.params.progress;
      statusLine.textContent = progress.value + " of " + progress.max + " · Operation " + pending.operation;
    }
  } else if (pending && msg.id === pending.id) finish(msg);
});
new ResizeObserver(() => {
  if (initialized) send({ method:"ui/notifications/size-changed", params:{ height:document.body.offsetHeight + 28 } });
}).observe(document.body);
send({ id:"init", method:"ui/initialize", params:{
  protocolVersion:"2026-01-26", appInfo:{ name:"Lightroom batch review", version:"1.0.0" }, appCapabilities:{}
} });
</script></body></html>`;
