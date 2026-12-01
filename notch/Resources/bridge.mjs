// Paseo bridge: JSON lines on stdin/stdout, on top of Paseo's own client library (loaded from the
// installed app, so it always matches the daemon). Runs inside Paseo's bundled runtime.
//   in : {id, method, params: [...]}     an allowed client method, or one of the bridge's own:
//          subscribe(topic) unsubscribe(topic)   topic: "agents" | "workspaces" | "timeline:<agentId>"
//          agentProfiles()                       launch profiles, five safe fields each
//   out: {id, result} | {id, error}      its answer
//        {event, data}                   connection | agents | workspaces | timeline
// It follows Paseo through restarts (new port, new credential) and ends when stdin closes.
// The sign-in is the same local one Paseo's command line uses. It is never printed.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { pathToFileURL } from "node:url";

// Nothing here can stop, restart, update, configure, pair, tunnel or plug into Paseo, and nothing
// merges, pushes, discards or deletes. Anything not listed is refused.
const ALLOWED = new Set([
  // read
  "fetchAgents", "fetchAgent", "fetchAgentHistory", "fetchAgentTimeline", "listProviderSubagents", "fetchProviderSubagentTimeline",
  "listAgentBackgroundWork", "fetchWorkspaces", "getCheckoutDiff", "listWorkspaceScripts", "listTerminals", "captureTerminal",
  "listAvailableProviders", "getProvidersSnapshot", "listUsageReports", "scheduleList", "scheduleInspect", "listCommands",
  // act
  "createAgent", "createWorkspace", "sendAgentMessage", "cancelAgent", "archiveAgent", "respondToPermissionAndWait",
  "setAgentMode", "setAgentModel", "setAgentThinkingOption", "updateAgent", "clearAgentAttention", "stopAgentBackgroundWork",
  "clearWorkspaceAttention", "markWorkspaceUnread", "setWorkspacePinned", "setWorkspaceTitle", "archiveWorkspace",
  "startWorkspaceScriptWithStatus", "stopWorkspaceScript",
  "scheduleCreate", "schedulePause", "scheduleResume", "scheduleRunOnce",
]);

const out = (o) => process.stdout.write(JSON.stringify(o, (_, v) => (typeof v === "bigint" ? String(v) : v)) + "\n");
const emit = (event, data) => out({ event, data });
const message = (e) => String(e?.message ?? e);
console.log = console.info = console.warn = console.error = console.debug = () => {};
process.stdout.on("error", () => process.exit(0));
process.on("unhandledRejection", () => {});

const home = process.env.PASEO_HOME || path.join(os.homedir(), ".paseo");
let createClient;
try {
  const root = process.env.PASEO_MODULES;
  ({ createLeanHostClient: createClient } = await import(pathToFileURL(path.join(root, "@getpaseo/client/dist/node/lean.js")).href));
} catch {
  // Missing, or being replaced by an update; the app starts this again later.
  emit("connection", { status: "notInstalled" });
  process.exit(1);
}

// ---- Connection -------------------------------------------------------------------------------

let client = null; // connected client, or null
const batch = Math.min(5000, Math.max(50, Number(process.env.RP_BATCH) || 120)); // ms
const topics = new Map(); // topic -> { release }, or null while disconnected

/** Where Paseo listens, as a loopback address. Throws "notRunning" when it does not. */
function address() {
  let pid;
  try {
    pid = JSON.parse(fs.readFileSync(path.join(home, "paseo.pid"), "utf8"));
    if (pid.pid) process.kill(pid.pid, 0);
  } catch {
    throw Object.assign(new Error("Paseo isn't running"), { status: "notRunning" });
  }
  const port = /^(?:127\.0\.0\.1|localhost|\[::1\]|0\.0\.0\.0):(\d+)$/.exec(pid.listen ?? "")?.[1];
  if (!port) throw new Error("Paseo isn't reachable on this Mac");
  return pid.listen.startsWith("[::1]") ? `[::1]:${port}` : `127.0.0.1:${port}`;
}

function password() {
  try {
    return fs.readFileSync(path.join(home, "local-credential"), "utf8").trim() || undefined;
  } catch {
    return undefined;
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const quiet = { debug() {}, info() {}, warn() {}, error() {} };

async function keepConnected() {
  let delay = 500;
  let last = "";
  let version;
  const report = (data) => {
    const key = JSON.stringify(data);
    if (key !== last) emit("connection", data);
    last = key;
  };
  for (;;) {
    let c;
    try {
      // Read again each time: a restarted Paseo may have a new port and credential.
      const secret = password();
      c = createClient(address(), { clientId: "resourcepill-notch", clientType: "cli", ...(secret ? { password: secret } : {}), reconnect: { enabled: false }, logger: quiet });
      const closed = new Promise((resolve) => c.subscribeConnectionStatus((s) => (s.status === "disconnected" || s.status === "disposed") && resolve()));
      await c.connect();
      const info = c.getLastServerInfoMessage();
      // Paseo was updated under us: leave, and be started again with its new library.
      if (version !== undefined && info?.version !== version) process.exit(0);
      version = info?.version;
      client = c;
      delay = 500;
      report({ status: "connected", serverId: info?.serverId ?? null, version: info?.version ?? null, canQueue: info?.features?.nonAgentMessageQueue === true });
      for (const topic of topics.keys()) start(topic);
      await closed;
      report({ status: "connecting" });
    } catch (e) {
      report(e?.status ? { status: e.status } : { status: "error", message: safe(e) });
    }
    client = null;
    for (const [topic, t] of topics) { t?.stop?.(); topics.set(topic, null); }
    await c?.close().catch(() => {});
    await sleep(delay);
    delay = Math.min(delay * 2, 15000);
  }
}

/** A connection error in plain words, never echoing what was sent. */
function safe(e) {
  return /auth|password|credential|unauthor/i.test(message(e)) ? "Paseo refused the sign-in" : "Couldn't connect to Paseo";
}

// ---- Live topics ------------------------------------------------------------------------------

function start(topic) {
  if (!client || topics.get(topic)) return;
  const t = topic === "agents" ? directory("agents") : topic === "workspaces" ? directory("workspaces") : timeline(topic.slice("timeline:".length));
  topics.set(topic, t);
}

function stopTopic(topic) {
  topics.get(topic)?.stop?.();
  topics.delete(topic);
}

const KIND = {
  agents: { observe: "observeAgents", fetch: "fetchAgents", sort: "updated_at", row: (e) => slimAgent(e.agent, e.project), update: "agent_update", change: (p) => (p.kind === "upsert" ? [p.agent.id, slimAgent(p.agent, p.project)] : [p.agentId, null]) },
  workspaces: { observe: "observeWorkspaces", fetch: "fetchWorkspaces", sort: "activity_at", row: slimWorkspace, update: "workspace_update", change: (p) => (p.kind === "upsert" ? [p.workspace.id, slimWorkspace(p.workspace)] : [p.id ?? p.workspaceId, null]) },
};

/** Whole list once, then changes, batched so a busy Paseo can't flood the app. */
function directory(name) {
  const kind = KIND[name];
  const c = client;
  const query = { sort: [{ key: kind.sort, direction: "desc" }], page: { limit: 200 } };
  const changed = new Map();
  let timer = null;
  let ready = false;
  let live = true;
  const flush = () => {
    timer = null;
    if (!ready || !live || !changed.size) return;
    const upsert = [], remove = [];
    for (const [id, row] of changed) row ? upsert.push(row) : remove.push(id);
    changed.clear();
    emit(name, { upsert, remove });
  };
  const queue = () => { timer ??= setTimeout(flush, batch); };
  const handle = c[kind.observe](query);
  handle.subscribe({
    snapshot: async (first) => {
      ready = false;
      try {
        const rows = first.entries.map(kind.row);
        let cursor = first.pageInfo?.nextCursor;
        while (cursor && rows.length < 2000) {
          const page = await c[kind.fetch]({ ...query, page: { limit: 200, cursor } });
          rows.push(...page.entries.map(kind.row));
          cursor = page.pageInfo?.nextCursor;
        }
        if (!live) return;
        emit(name, { reset: true, upsert: rows, remove: [] });
      } catch { /* the connection dropped; a new snapshot follows */ }
      ready = true;
      queue();
    },
    update: (m) => {
      if (m.type !== kind.update) return;
      const [id, row] = kind.change(m.payload);
      if (!id) return;
      changed.set(id, row);
      queue();
    },
    error: () => {},
  });
  return { stop() { live = false; clearTimeout(timer); handle.release().catch(() => {}); } };
}

/** One agent's conversation: its latest page, then every new piece, in order, with gaps refilled. */
function timeline(agentId) {
  const c = client;
  let live = true, loading = false, again = false;
  let epoch = null, seq = -1;
  let pending = []; // pieces waiting for the page, then for the next flush
  let timer = null;

  const flush = () => {
    timer = null;
    if (!live || loading || !pending.length) return;
    const items = [];
    for (const p of pending) {
      if (p.seq === undefined) { items.push(p); continue; }
      if (p.epoch !== epoch || p.seq > seq + 1) { pending = []; if (items.length) emit("timeline", { agentId, items }); load(); return; }
      if (p.seq <= seq) continue;
      seq = p.seq;
      items.push(p);
    }
    pending = [];
    if (items.length) emit("timeline", { agentId, items });
  };
  const queue = () => { timer ??= setTimeout(flush, 40); };
  async function load() {
    if (loading) { again = true; return; }
    loading = true;
    try {
      const page = await c.fetchAgentTimeline(agentId, { direction: "tail", limit: 60, projection: "projected", wholeTurns: true });
      if (!live) return;
      epoch = page.epoch;
      seq = page.endCursor?.seq ?? page.window?.maxSeq ?? -1;
      pending = pending.filter((p) => p.seq === undefined ? false : p.epoch === epoch && p.seq > seq);
      emit("timeline", { agentId, reset: true, ...slimTimeline(page) });
    } catch (e) {
      if (live) emit("timeline", { agentId, error: message(e) });
    } finally {
      loading = false;
      if (again) { again = false; load(); } else queue();
    }
  }

  const handle = c.observeTimeline([agentId]);
  handle.subscribe({
    snapshot: load,
    update: (m) => {
      if (m.payload?.agentId !== agentId) return;
      if (m.type === "agent.timeline.replacement") { pending = []; load(); return; }
      if (m.type !== "agent_stream") return;
      const { event, seq, epoch, timestamp } = m.payload;
      if (event.type === "timeline") pending.push({ kind: "item", item: slimItem(event.item), turnId: event.turnId, seq, epoch, timestamp });
      else if (event.type === "turn_failed") pending.push({ kind: "failed", error: event.error });
      else if (event.type === "turn_completed" || event.type === "turn_canceled") pending.push({ kind: "ended" });
      else return;
      queue();
    },
    error: (e) => live && emit("timeline", { agentId, error: message(e) }),
  });
  return { stop() { live = false; clearTimeout(timer); handle.release().catch(() => {}); } };
}

// ---- Only what the app shows ------------------------------------------------------------------

const cut = (s, n = 4000) => (typeof s === "string" && s.length > n ? s.slice(0, n) + "\n… (" + (s.length - n) + " more characters)" : s);
function cutDeep(v, n, depth = 0) {
  if (typeof v === "string") return cut(v, n);
  if (Array.isArray(v)) return depth > 5 ? [] : v.slice(0, 50).map((x) => cutDeep(x, n, depth + 1));
  if (v && typeof v === "object") return depth > 5 ? {} : Object.fromEntries(Object.entries(v).map(([k, x]) => [k, cutDeep(x, n, depth + 1)]));
  return v;
}

function slimPermission(p) {
  // Question inputs must come back unchanged, so they are left whole.
  return { id: p.id, name: p.name, kind: p.kind, title: p.title, description: cut(p.description), detail: p.detail ? slimDetail(p.detail) : undefined, actions: p.actions, questions: p.kind === "question" ? p.input?.questions : undefined, input: p.kind === "question" ? undefined : cut(JSON.stringify(p.input ?? {}), 2000) };
}

function slimAgent(a, project) {
  return {
    id: a.id, provider: a.provider, cwd: a.cwd, workspaceId: a.workspaceId, model: a.model ?? a.runtimeInfo?.model, thinking: a.effectiveThinkingOptionId ?? a.thinkingOptionId,
    mode: a.currentModeId, status: a.status, title: a.title, createdAt: a.createdAt, updatedAt: a.updatedAt, lastUserMessageAt: a.lastUserMessageAt, turnStartedAt: a.activeTurn?.startedAt,
    attention: a.requiresAttention ? a.attentionReason ?? "finished" : undefined, attentionAt: a.attentionTimestamp, archivedAt: a.archivedAt, lastError: cut(a.lastError, 600),
    permissions: (a.pendingPermissions ?? []).map(slimPermission), parentId: a.labels?.["paseo.parent-agent-id"], ask: a.labels?.["resourcepill.ask"],
    background: a.backgroundWork?.runningCount ?? a.backgroundWork?.count ?? 0, contextUsed: a.lastUsage?.contextWindowUsedTokens, contextMax: a.lastUsage?.contextWindowMaxTokens,
    ...(project ? { project: project.projectName, projectKey: project.projectKey, workspaceName: project.workspaceName, branch: project.checkout?.currentBranch } : {}),
  };
}

function slimWorkspace(w) {
  const pr = w.githubRuntime?.pullRequest;
  return {
    id: w.id, name: w.name, projectId: w.projectId, project: w.projectDisplayName, root: w.projectRootPath, directory: w.workspaceDirectory ?? w.projectRootPath, kind: w.workspaceKind, projectKind: w.projectKind,
    status: w.status, pinned: !!w.pinnedAt, activityAt: w.activityAt ?? w.lastUserMessageAt ?? w.createdAt, setupStatus: w.setupStatus, branch: w.gitRuntime?.currentBranch, dirty: w.gitRuntime?.isDirty,
    ahead: w.gitRuntime?.aheadOfOrigin ?? w.gitRuntime?.aheadBehind?.ahead, behind: w.gitRuntime?.behindOfOrigin ?? w.gitRuntime?.aheadBehind?.behind, additions: w.diffStat?.additions, deletions: w.diffStat?.deletions,
    scripts: (w.scripts ?? []).map(slimScript),
    pr: pr ? { number: pr.number, url: pr.url, title: pr.title, state: pr.state, merged: pr.isMerged, draft: pr.isDraft, checks: pr.checksStatus, review: pr.reviewDecision } : undefined,
  };
}
const slimScript = (s) => ({ name: s.scriptName, type: s.type, running: s.lifecycle === "running", health: s.health, port: s.port, url: s.localProxyUrl ?? s.proxyUrl, exitCode: s.exitCode });

function slimDetail(d) {
  return cutDeep({ ...d, log: d.type === "sub_agent" ? undefined : d.log, actions: undefined }, 4000);
}
function slimItem(i) {
  if (i.type === "tool_call") return { type: i.type, callId: i.callId, name: i.name, status: i.status, detail: slimDetail(i.detail ?? {}), error: i.error ? cut(typeof i.error === "string" ? i.error : i.error.message ?? JSON.stringify(i.error), 2000) : undefined };
  if (i.type === "user_message") return { type: i.type, text: cut(i.text, 20000), messageId: i.messageId ?? i.clientMessageId, images: i.images?.length };
  if (i.type === "plugin") return { type: i.type, id: i.pluginId + "/" + i.id, name: i.kind };
  return i;
}
function slimTimeline(p) {
  const rows = p.entries ?? p.rows ?? [];
  return {
    agentId: p.agentId, epoch: p.epoch, hasOlder: p.hasOlder, startSeq: p.startCursor?.seq ?? rows[0]?.seqStart ?? rows[0]?.seq,
    items: rows.map((r) => ({ kind: "item", item: slimItem(r.item), turnId: r.turnId, seq: r.seqStart ?? r.seq, timestamp: r.timestamp })),
  };
}

const SLIM = {
  fetchAgents: (r) => ({ entries: r.entries.map((e) => slimAgent(e.agent, e.project)), next: r.pageInfo?.nextCursor }),
  fetchAgentHistory: (r) => ({ entries: r.entries.map((e) => slimAgent(e.agent, e.project)), next: r.pageInfo?.nextCursor }),
  fetchAgent: (r) => r && slimAgent(r.agent, r.project),
  createAgent: (r) => slimAgent(r),
  fetchWorkspaces: (r) => ({ entries: r.entries.map(slimWorkspace), next: r.pageInfo?.nextCursor }),
  createWorkspace: (r) => ({ workspace: r.workspace && slimWorkspace(r.workspace), agent: r.agent && slimAgent(r.agent), error: r.error }),
  fetchAgentTimeline: slimTimeline,
  fetchProviderSubagentTimeline: slimTimeline,
  getProvidersSnapshot: (r) => (r.entries ?? []).filter((e) => e.enabled !== false && e.status === "ready").map((e) => ({
    id: e.provider, label: e.label ?? e.provider, defaultMode: e.defaultModeId,
    modes: (e.modes ?? []).map((m) => ({ id: m.id, label: m.label, tier: m.colorTier, detail: m.description })),
    models: (e.models ?? []).filter((m) => m.isSelectable !== false && !m.legacy).map((m) => ({ id: m.id, label: m.label, isDefault: !!m.isDefault, thinking: (m.thinkingOptions ?? []).map((t) => ({ id: t.id, label: t.label })), defaultThinking: m.defaultThinkingOptionId })),
  })),
  getCheckoutDiff: (r) => ({ error: r.error?.message ?? r.error?.code ?? null, files: (r.files ?? []).slice(0, 200).map((f) => ({ path: f.path, additions: f.additions, deletions: f.deletions, isNew: f.isNew, isDeleted: f.isDeleted, lines: f.hunks.flatMap((h) => h.lines).slice(0, 200).map((l) => ({ type: l.type, text: cut(l.content, 300) })) })) }),
  startWorkspaceScriptWithStatus: (r) => { if (r.error) throw new Error(r.error); return true; },
  stopWorkspaceScript: (r) => { if (r.error) throw new Error(r.error); return true; },
  listWorkspaceScripts: (r) => (r.scripts ?? []).map(slimScript),
};

/** Names and launch settings only. The rest of the configuration never leaves this function. */
async function agentProfiles() {
  const { config } = await client.getDaemonConfig();
  return (config?.agentProfiles ?? []).map((p) => ({ id: p.id, name: p.name, provider: p.provider, model: p.model, mode: p.modeId, thinking: p.thinkingOptionId }));
}

async function run(method, params) {
  if (method === "subscribe") { if (!topics.has(params[0])) topics.set(params[0], null); start(params[0]); return true; }
  if (method === "unsubscribe") { stopTopic(params[0]); return true; }
  if (method !== "agentProfiles" && !ALLOWED.has(method)) throw new Error(`"${method}" is not allowed`);
  if (!client) throw new Error("Paseo isn't connected");
  if (method === "agentProfiles") return agentProfiles();
  const result = await client[method](...params);
  if (typeof result?.error === "string" && result.error && method !== "createWorkspace") throw new Error(result.error);
  return SLIM[method] ? SLIM[method](result) : result;
}

keepConnected();

for await (const line of readline.createInterface({ input: process.stdin })) {
  let m;
  try { m = JSON.parse(line); } catch { continue; }
  if (typeof m?.method !== "string") continue;
  const params = Array.isArray(m.params) ? m.params : [];
  run(m.method, params).then((result) => out({ id: m.id, result: result ?? null }), (e) => out({ id: m.id, error: message(e) }));
}
for (const t of topics.values()) t?.stop?.();
await Promise.race([client?.close().catch(() => {}), sleep(300)]);
process.exit(0);
