// Locked Android engine: verify the optional fail-open Symbol.for('bili.messages.beforeStringify')
// hook in @deepseek-ai/dsh-llm-deepseek/lib/index.js.
// Usage: DSH_PREFIX=<patched Android prefix> node --test runtime/tests/android-messages-before-stringify.test.mjs
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';

const rawPrefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
if (!rawPrefix) throw new Error('Set DSH_TEST_PREFIX or DSH_PREFIX to a patched Android runtime');
const prefix = resolve(rawPrefix);

const targetFile = join(prefix, 'node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js');
const HOOK_KEY = Symbol.for('bili.messages.beforeStringify');

const { DeepSeekAdapter, DeepSeekFileStore, resolveAdapterOptions } = await import(pathToFileURL(targetFile));

const OK_SSE =
  'event: message_start\ndata: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"deepseek-reasoner","content":[],"usage":{"input_tokens":10,"output_tokens":0}}}\n\n' +
  'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}\n\n' +
  'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n' +
  'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n' +
  'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}\n\n' +
  'event: message_stop\ndata: {"type":"message_stop"}\n\n';

test('patched dsh-llm-deepseek/lib/index.js passes node --check syntax validation', () => {
  const res = spawnSync(process.execPath, ['--check', targetFile], { encoding: 'utf8' });
  assert.equal(res.status, 0, `dsh-llm-deepseek syntax error: ${res.stderr}`);
});

test('bili.messages.beforeStringify hook slices attempt payload safely, skips auxiliary/purpose, and fails open', async t => {
  const receivedBodies = [];
  const server = createServer((req, res) => {
    const chunks = [];
    req.on('data', c => chunks.push(c));
    req.on('end', () => {
      receivedBodies.push(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      res.writeHead(200, { 'content-type': 'text/event-stream', 'connection': 'close' });
      res.end(OK_SSE);
    });
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');

  let unhandled = 0;
  const onUnhandled = () => { unhandled++; };
  process.on('unhandledRejection', onUnhandled);
  t.after(async () => {
    delete globalThis[HOOK_KEY];
    process.off('unhandledRejection', onUnhandled);
    server.closeAllConnections?.();
    await new Promise(r => server.close(r));
  });

  const baseURL = `http://127.0.0.1:${server.address().port}/v1`;
  const connection = resolveAdapterOptions({
    baseURL,
    models: [{ id: 'deepseek-reasoner', inputModalities: ['text'] }],
    thinking: 'disabled',
    maxTokens: 64,
    streamIdleTimeoutMs: 5000,
  });

  let extFields = { dsh_ext_flag: true };
  let omittedCalls = 0;
  let acceptCalls = 0;
  const seenPrepareOptionKeys = [];
  const memIndex = { async get() {}, async commit(c) { return { record: c, accepted: true }; }, async remove() {}, async pruneExpired() {} };
  const adapter = new DeepSeekAdapter({
    options: () => connection,
    resolveFiles: () => new DeepSeekFileStore({ index: memIndex }),
    resolveAuth: async () => ({ headers: { 'x-api-key': 'test-only' } }),
    resolveUserId: () => 'test-user',
    prepareExtensions: async (input) => {
      seenPrepareOptionKeys.push(Object.keys(input).sort());
      return { fields: extFields, accept: async () => { acceptCalls++; } };
    },
    onExtensionsOmitted: () => { omittedCalls++; },
  });

  const freeze = v => {
    if (v && typeof v === 'object') {
      if (Array.isArray(v)) v.forEach(freeze);
      else Object.values(v).forEach(freeze);
      Object.freeze(v);
    }
    return v;
  };
  const u1 = freeze({ role: 'user', source: { kind: 'user' }, content: [{ type: 'text', text: 'first turn' }] });
  const a1 = freeze({ role: 'assistant', source: { kind: 'model', model: 'deepseek-reasoner' }, content: [{ type: 'text', text: 'reply one' }] });
  const u2 = freeze({ role: 'user', source: { kind: 'user' }, content: [{ type: 'text', text: 'second turn' }] });
  const messages = [u1, a1, u2];

  const run = async (opts = {}) => {
    for await (const _ of adapter.stream({
      provider: 'deepseek',
      model: 'deepseek-reasoner',
      messages,
      ...opts,
    })) {}
    return receivedBodies.at(-1);
  };

  // 1. Unregistered hook sends full payload untouched; prepareExtensions options must not gain leaked url/baseUrl
  delete globalThis[HOOK_KEY];
  const full = await run({ sessionId: 'sess-1' });
  assert.equal(full.messages.length, 3);
  assert.equal(full.dsh_ext_flag, true);
  assert.equal(seenPrepareOptionKeys.at(-1).includes('url'), false);
  assert.equal(seenPrepareOptionKeys.at(-1).includes('baseUrl'), false);

  // 2. Missing/empty sessionId, non-undefined purpose, and auxiliary calls skip hook completely
  let skippedCalls = 0;
  globalThis[HOOK_KEY] = () => { skippedCalls++; return { model: 'deepseek-reasoner', messages: [] }; };
  assert.equal((await run({})).messages.length, 3);
  assert.equal((await run({ sessionId: '' })).messages.length, 3);
  assert.equal((await run({ sessionId: 'sess-1', purpose: 'compaction' })).messages.length, 3);
  const aux = await adapter.prepareCompanionAuxiliaryCall('deepseek', 'deepseek-reasoner', undefined, { observe() {}, guard() {} });
  for await (const _ of aux.stream({ provider: 'deepseek', model: 'deepseek-reasoner', sessionId: 'sess-1', messages })) {}
  assert.equal(receivedBodies.at(-1).messages.length, 3);
  assert.equal(skippedCalls, 0);

  // 3. Registered hook receives full contract fields with frozen params & messages array and preserved frozen content refs
  const seen = [];
  const acceptBeforeSlice = acceptCalls;
  globalThis[HOOK_KEY] = payload => {
    seen.push(payload);
    assert.equal(Object.isFrozen(payload.params), true);
    assert.equal(Object.isFrozen(payload.params.messages), true);
    assert.equal(Object.isFrozen(payload.params.messages[0].content), true);
    return { ...payload.params, messages: payload.params.messages.slice(-1) };
  };
  const sliced = await run({ sessionId: 'sess-1' });
  assert.equal(seen.length, 1);
  assert.equal(seen[0].sessionId, 'sess-1');
  assert.equal(seen[0].baseUrl, baseURL);
  assert.equal(seen[0].url, `${baseURL}/messages`);
  assert.equal(seen[0].model, 'deepseek-reasoner');
  assert.equal(seen[0].api, 'deepseek-messages');
  assert.equal(sliced.messages.length, 1);
  assert.equal(sliced.messages[0].content[0].text, 'second turn');
  assert.equal(sliced.dsh_ext_flag, true);
  assert.equal(acceptCalls, acceptBeforeSlice + 1);

  // 3b. In-place mutation of params.messages throws on frozen copy and fails open cleanly to intact 3 messages
  globalThis[HOOK_KEY] = payload => {
    payload.params.messages.pop();
    return undefined;
  };
  const afterMutate = await run({ sessionId: 'sess-1' });
  assert.equal(afterMutate.messages.length, 3);

  // 4. Invalid return shapes, empty model, plain thenables, throwing getters, null-prototype objects, class instances, throws, and rejected Promises fail open
  class CustomPayload {
    constructor(m) { this.model = 'deepseek-reasoner'; this.messages = m; }
  }
  const throwingThenable = { model: 'deepseek-reasoner', messages: [] };
  Object.defineProperty(throwingThenable, 'then', { get() { throw new Error('getter boom'); } });
  const badReturns = [
    () => undefined,
    () => null,
    () => 'raw-string',
    () => [],
    () => Object.assign(Object.create(null), { model: 'deepseek-reasoner', messages: [] }),
    () => new CustomPayload([]),
    () => ({ model: 123, messages: [] }),
    () => ({ model: '', messages: [] }),
    () => ({ model: 'deepseek-reasoner', messages: 'not-array' }),
    () => ({ model: 'deepseek-reasoner', messages: [], then() {} }),
    () => throwingThenable,
    () => ({ model: 'deepseek-reasoner', messages: [], toJSON() { return undefined; } }),
    () => { throw new Error('boom'); },
    () => Promise.reject(new Error('async boom')),
  ];
  for (const fn of badReturns) {
    globalThis[HOOK_KEY] = fn;
    const body = await run({ sessionId: 'sess-1' });
    assert.equal(body.messages.length, 3);
    assert.equal(body.dsh_ext_flag, true);
  }
  await new Promise(r => setImmediate(r));
  assert.equal(unhandled, 0, 'rejected promise from hook must not trigger unhandledRejection');

  // 5. Non-serializable hook replacement fails open to mergedBody WITHOUT triggering onExtensionsOmitted
  globalThis[HOOK_KEY] = payload => ({ ...payload.params, messages: payload.params.messages.slice(-1), badBigInt: 1n });
  const afterBadJson = await run({ sessionId: 'sess-1' });
  assert.equal(afterBadJson.messages.length, 3);
  assert.equal(afterBadJson.dsh_ext_flag, true);
  assert.equal(omittedCalls, 0);

  // 6. Genuine non-serializable extension field omits extensions without calling hook a second time
  let hookCallsOnExtFail = 0;
  extFields = { broken_ext: 1n };
  globalThis[HOOK_KEY] = () => { hookCallsOnExtFail++; return undefined; };
  const omittedBody = await run({ sessionId: 'sess-1' });
  assert.equal(omittedBody.messages.length, 3);
  assert.equal('broken_ext' in omittedBody, false);
  assert.equal(omittedCalls, 1);
  assert.equal(hookCallsOnExtFail, 1);
});
