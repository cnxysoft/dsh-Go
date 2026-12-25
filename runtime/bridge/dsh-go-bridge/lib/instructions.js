import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { isAndroidPhoneHost } from './agents/phone-mcp.js';

const PLUGIN = '@deepseek-ai/dsh-agent-instructions';
const FILE = 'AGENTS.md';
const MAX_SOURCE_BYTES = 1024 * 1024; // dsh-agent-instructions' default per-source limit
const FIELDS = {
  read: ['workspaceId'],
  write: ['workspaceId', 'text', 'version'],
  preview: ['workspaceId', 'globalDraft', 'workspaceDraft'],
};

function fail(code) {
  throw Object.assign(new Error(code), { code });
}

function validate(action, body) {
  if (!body || typeof body !== 'object' || Array.isArray(body) ||
      Object.keys(body).some(key => !FIELDS[action].includes(key))) fail('invalid-request');
  if (action !== 'preview' || body.workspaceDraft !== undefined || body.workspaceId !== undefined) {
    if (typeof body.workspaceId !== 'string' || !body.workspaceId) fail('invalid-request');
  }
  if (action === 'write' && (typeof body.text !== 'string' ||
      (body.version !== null && typeof body.version !== 'string'))) fail('invalid-request');
  for (const value of [body.text, body.globalDraft, body.workspaceDraft]) {
    if (value === undefined) continue;
    if (typeof value !== 'string') fail('invalid-request');
    if (Buffer.byteLength(value) > MAX_SOURCE_BYTES) fail('too-large');
  }
}

async function workspace(ctx, files, id, signal) {
  const registry = ctx.get('workspaceRegistry');
  if (!registry) fail('unavailable');
  const entry = registry.get(id);
  if (!entry) fail('workspace-not-found');
  // Registry paths are canonical guest paths. The live local provider handles
  // Direct's mounts; a directory replaced by a link is no longer that workspace.
  const root = await files.resolve(entry.path, { signal });
  if (root.targetKey !== root.displayPath) fail('forbidden');
  if ((await files.stat(root, signal))?.type !== 'directory') fail('workspace-not-found');
  return { cwd: entry.path, root: root.targetKey };
}

async function workspaceFile(files, { cwd, root }, body, signal) {
  const path = join(cwd, FILE);
  const info = await files.lstat(path, {}, signal);
  if (info && info.type !== 'file') fail('forbidden');
  if (info?.size > MAX_SOURCE_BYTES) fail('too-large');
  const target = await files.resolve(path, { signal });
  if (target.targetKey !== join(root, FILE)) fail('forbidden');
  if (body.text === undefined) {
    if (!info) return { text: '', version: null };
    const bytes = await files.readBytes(target, signal, MAX_SOURCE_BYTES);
    if ((await files.stat(target, signal))?.version !== info.version) fail('conflict');
    const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
    return { text, version: info.version };
  }
  // Share the engine's target lock, stale check and atomic publication with its file tools.
  if (files.sandboxMode === 'read-only') fail('forbidden');
  const expected = body.version === null ? { kind: 'createIfAbsent' }
    : { kind: 'replaceIfVersion', version: body.version };
  const { version } = await files.writeText(target, body.text, expected, signal,
    { mode: 'workspace-write', workspaceRoot: root });
  return { text: body.text, version };
}

async function instructionConfig(ctx, plugin, scopeOf) {
  const presets = ctx.get('agentPresets');
  if (!presets) {
    const entry = Array.from(ctx.get('loader')?.entries() ?? [])
      .find(row => row.options.name === PLUGIN && !row.disabled && row.fiber?.state === 2);
    return entry?.fiber.effectiveConfig ?? entry?.fiber.config;
  }
  // The web profile disables the root row. PresetTree is separate from the
  // host Loader, and its inventory exposes state but not evaluated config.
  const lease = await presets.acquireScope();
  try {
    for (const fiber of ctx.registry.get(plugin)?.fibers ?? []) {
      if (fiber.state === 2 && scopeOf(fiber.ctx) === lease.key) return fiber.effectiveConfig;
    }
  } finally {
    await lease[Symbol.asyncDispose]();
  }
}

async function preview(ctx, files, cwd, body, signal) {
  const anchor = ctx.get('profileContext')?.installAnchor;
  if (!anchor) fail('unsupported');
  const require = createRequire(anchor);
  const load = name => import(pathToFileURL(require.resolve(name)).href);
  const [plugin, { resolveAgentsHome, resolveDshHome }, { scopeOf }] =
    await Promise.all([load(PLUGIN), load('@deepseek-ai/dsh-home-paths'), load('@deepseek-ai/dsh-scope')]);
  const config = await instructionConfig(ctx, plugin, scopeOf);
  if (!config) fail('unsupported');

  const agentsHome = resolveAgentsHome(), dshHome = resolveDshHome();
  const drafts = new Map();
  if (body.globalDraft !== undefined) drafts.set(join(agentsHome, FILE), body.globalDraft.trim() ? body.globalDraft : null);
  if (body.workspaceDraft !== undefined) drafts.set(join(cwd, FILE), body.workspaceDraft);

  const sources = [];
  const globals = new Set([join(agentsHome, FILE), join(dshHome, FILE)]);
  const seen = new Set();
  let group;
  const provider = {
    async resolve(path, options) {
      return { path, target: drafts.has(path) ? undefined : await files.resolve(path, options) };
    },
    stat({ path, target }, signal) {
      if (target) return target.targetKey === target.displayPath ? files.stat(target, signal) : undefined;
      const text = drafts.get(path);
      return text === null ? undefined : { type: 'file', size: Buffer.byteLength(text) };
    },
    async *streamText({ path, target }, signal) {
      const chunks = target ? await files.streamText(target, signal) : [drafts.get(path)];
      let text = '';
      for await (const chunk of chunks) {
        text += chunk;
        yield chunk;
      }
      // The public renderer only lists omitted/truncated paths. Track completed
      // sources by candidate group, never parse headings from untrusted Markdown.
      const next = globals.has(path) ? globals : dirname(path);
      if (group !== next) { group = next; seen.clear(); }
      const key = text.trim();
      if (!seen.has(key)) sources.push(path);
      seen.add(key);
    },
  };
  const hosts = ctx.get('toolExecHosts');
  const rendered = await plugin.loadBaselineInstructions({
    cwd: cwd ?? agentsHome, dshHome, agentsHome, signal,
    maxBytes: config.maxBytes, maxSourceBytes: config.maxSourceBytes,
    projectRootMarkers: config.projectRootMarkers,
    instructionFileCandidates: cwd ? config.instructionFileCandidates : [],
    localInstructionFileCandidates: cwd ? config.localInstructionFileCandidates : [],
    projectRoot: cwd ? undefined : agentsHome,
    hosts: hosts?.allowHostSwitch ? { userGlobal: hosts.localAlias, project: hosts.localAlias } : undefined,
  }, provider);
  if (!rendered) return { text: '', sources: [], omitted: [], truncated: [] };
  const omitted = new Set(rendered.omitted.map(file => file.absolutePath));
  const direct = globalThis[Symbol.for('dsh.go.direct')];
  return {
    text: rendered.text,
    sources: sources.filter(path => !omitted.has(path)).map(path => direct?.toGuest(path) ?? path),
    omitted: rendered.omitted.map(file => file.displayPath),
    truncated: rendered.truncated.map(file => file.displayPath),
  };
}

export async function handleInstructions(ctx, req, res, action, { readBody, send, app, signal }) {
  const reject = (status, code) => {
    req.resume();
    send(res, status, { error: { code: 'instructions/' + code, message: 'Local instructions: ' + code } });
  };
  if (!app || !isAndroidPhoneHost() || !Object.hasOwn(FIELDS, action)) return reject(404, 'unsupported');
  if (!['127.0.0.1', '::1', '::ffff:127.0.0.1'].includes(req.socket.remoteAddress)) return reject(403, 'forbidden');
  if (req.method !== 'POST') return reject(405, 'invalid-request');
  if (String(req.headers['content-type']).split(';', 1)[0].trim().toLowerCase() !== 'application/json') {
    return reject(415, 'invalid-request');
  }
  let body;
  try {
    body = JSON.parse((await readBody(req, 2 * MAX_SOURCE_BYTES + 4096)).toString('utf8'));
  } catch (error) {
    return error.status === 413 ? reject(413, 'too-large') : reject(400, 'invalid-request');
  }
  try {
    validate(action, body);
    const files = ctx.get('fs');
    if (!files) fail('unavailable');
    const scope = body.workspaceId ? await workspace(ctx, files, body.workspaceId, signal) : undefined;
    const result = action === 'preview' ? await preview(ctx, files, scope?.cwd, body, signal)
      : await workspaceFile(files, scope, body, signal);
    send(res, 200, result);
  } catch (error) {
    switch (error.code) {
      case 'invalid-request': return reject(400, error.code);
      case 'workspace-not-found': case 'unsupported': return reject(404, error.code);
      case 'forbidden': case 'FS_PERMISSION_DENIED': case 'FS_SANDBOX_DENIED': return reject(403, 'forbidden');
      case 'too-large': case 'FS_TOO_LARGE': return reject(413, 'too-large');
      case 'conflict': case 'FS_STALE_VERSION': case 'FS_NOT_OBSERVED': return reject(409, 'conflict');
      default: return reject(503, 'unavailable');
    }
  }
}
