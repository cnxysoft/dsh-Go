// Locked Android engine: verify WeakMap/WeakSet long-session history caching across
// pi-ai (adapter + sanitize-unicode + transform-messages + openai-responses-shared)
// and DeepSeek Messages (dsh-llm-deepseek) produces bit-for-bit identical payloads.
// Usage: DSH_PREFIX=<patched Android prefix> node --test runtime/tests/android-long-session-history-cache.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';

const rawPrefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
if (!rawPrefix) throw new Error('Set DSH_TEST_PREFIX or DSH_PREFIX to a patched Android runtime');
const prefix = resolve(rawPrefix);

const fileOf = rel => join(prefix, ...rel.split('/'));
const importOf = rel => import(pathToFileURL(fileOf(rel)));

const { sanitizeSurrogates } = await importOf('node_modules/@earendil-works/pi-ai/dist/utils/sanitize-unicode.js');
const { transformMessages } = await importOf('node_modules/@earendil-works/pi-ai/dist/api/transform-messages.js');
const { convertResponsesMessages } = await importOf('node_modules/@earendil-works/pi-ai/dist/api/openai-responses-shared.js');
const {
  LlmRuntime,
  freezeMessage,
  createMessage,
  projectFilesToText,
  projectImagesForTextModel,
} = await importOf('node_modules/@deepseek-ai/dsh-llm/lib/index.js');

function extractRegion(source, startMarker, endMarker = '//#endregion') {
  const start = source.indexOf(startMarker);
  assert.notEqual(start, -1, `missing region ${startMarker}`);
  const end = source.indexOf(endMarker, start);
  assert.notEqual(end, -1, `missing end of region ${startMarker}`);
  return source.slice(start, end);
}

test('all 6 patched JS modules pass node --check syntax validation', () => {
  for (const rel of [
    'node_modules/@deepseek-ai/dsh-llm/lib/index.js',
    'node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js',
    'node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js',
    'node_modules/@earendil-works/pi-ai/dist/utils/sanitize-unicode.js',
    'node_modules/@earendil-works/pi-ai/dist/api/transform-messages.js',
    'node_modules/@earendil-works/pi-ai/dist/api/openai-responses-shared.js',
  ]) {
    const res = spawnSync(process.execPath, ['--check', fileOf(rel)], { encoding: 'utf8' });
    assert.equal(res.status, 0, `${rel} syntax error: ${res.stderr}`);
  }
});

test('sanitizeSurrogates preserves valid text/emoji via isWellFormed fast path and strips lone surrogates', () => {
  assert.equal(sanitizeSurrogates('Hello 🙈 世界'), 'Hello 🙈 世界');
  assert.equal(sanitizeSurrogates(`a\uD83Db`), 'ab');
  assert.equal(sanitizeSurrogates(`a\uDC00b`), 'ab');
  assert.equal(sanitizeSurrogates(`ok \uD83D\uDE48 \uD83D end`), 'ok 🙈  end');
});

test('pi-ai transformMessages & convertResponsesMessages preserve frozen refs and avoid index-dependent mis-caching', () => {
  const modelA = { id: 'gpt-5.4', provider: 'openai', api: 'openai-responses', input: ['text', 'image'] };
  const modelB = { id: 'gpt-5.3', provider: 'openai', api: 'openai-responses', input: ['text', 'image'] };
  const allowed = new Set(['openai']);

  const signedAssistant = Object.freeze({
    role: 'assistant',
    provider: 'openai',
    api: 'openai-responses',
    model: 'gpt-5.4',
    stopReason: 'toolUse',
    content: Object.freeze([
      Object.freeze({
        type: 'thinking',
        thinking: '',
        thinkingSignature: JSON.stringify({ type: 'reasoning', id: 'rs_1', summary: [] }),
      }),
      Object.freeze({
        type: 'text',
        text: 'working',
        textSignature: JSON.stringify({ v: 1, id: 'msg_signed_1' }),
      }),
      Object.freeze({
        type: 'toolCall',
        id: 'call_1|fc_1',
        name: 'bash',
        arguments: Object.freeze({ cmd: 'ls' }),
      }),
    ]),
  });

  const unsignedAssistant = Object.freeze({
    role: 'assistant',
    provider: 'openai',
    api: 'openai-responses',
    model: 'gpt-5.4',
    stopReason: 'stop',
    content: Object.freeze([Object.freeze({ type: 'text', text: 'no signature' })]),
  });

  const toolResult = {
    role: 'toolResult',
    toolCallId: 'call_1|fc_1',
    toolName: 'bash',
    content: [{ type: 'text', text: 'ok \uD83D end' }],
    isError: false,
  };
  const whitespaceToolResult = {
    role: 'toolResult',
    toolCallId: 'call_2|fc_2',
    toolName: 'bash',
    content: [{ type: 'text', text: '   \n\t  ' }],
    isError: false,
  };

  // Same-model transform preserves frozen reference on warm turns
  const t1 = transformMessages([signedAssistant, toolResult], modelA);
  const t2 = transformMessages([signedAssistant, toolResult], modelA);
  assert.equal(t1[0], signedAssistant);
  assert.equal(t2[0], signedAssistant);

  // Cross-model transform drops thinking and never returns the cached same-model reference
  const tCross = transformMessages([signedAssistant], modelB);
  assert.notEqual(tCross[0], signedAssistant);
  assert.equal(tCross[0].content.some(b => b.type === 'thinking'), false);

  // Responses conversion: warm turn is bit-for-bit identical; lone surrogate stripped; whitespace tool result matches 1.5.0
  const r1 = convertResponsesMessages(modelA, { messages: [signedAssistant, toolResult, whitespaceToolResult] }, allowed);
  const r2 = convertResponsesMessages(modelA, { messages: [signedAssistant, toolResult, whitespaceToolResult] }, allowed);
  assert.equal(JSON.stringify(r1), JSON.stringify(r2));
  assert.equal(r1[3].output, 'ok  end');
  assert.equal(r1[4].output, '(no tool output)');

  // Unsigned assistant uses msgIndex fallback id and must NOT return stale msg_pi_0 after index shift
  const u1 = convertResponsesMessages(modelA, { messages: [unsignedAssistant] }, allowed);
  const u2 = convertResponsesMessages(modelA, { messages: [{ role: 'user', content: 'prefix' }, unsignedAssistant] }, allowed);
  assert.equal(u1[0].id, 'msg_pi_0');
  assert.equal(u2[1].id, 'msg_pi_1');

  // Cached Responses items are frozen (preventing in-place mutation) and keyed by allowedToolCallProviders membership
  assert.equal(Object.isFrozen(r1[0]), true);
  assert.equal(Object.isFrozen(r1[2]), true);
  assert.equal(r1[0], r2[0]);
  const rDisallowed = convertResponsesMessages(modelA, { messages: [signedAssistant] }, new Set());
  assert.notEqual(rDisallowed[0], r1[0]);
  assert.equal(Object.isFrozen(rDisallowed[0]), true);
});

test('dsh-llm-pi-ai toPiAssistant caches frozen valid messages and never caches unfrozen or degraded ones', () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js'), 'utf8');
  const region = extractRegion(src, '//#region lib/types/replay.js');
  class LlmError extends Error {
    constructor(msg, code) { super(msg); this.code = code; }
  }
  const { toPiAssistant } = new Function('LlmError', region + '\nreturn { toPiAssistant };')(LlmError);

  const frozenMsg = Object.freeze({
    role: 'assistant',
    content: Object.freeze([
      Object.freeze({ type: 'text', text: 'hello' }),
      Object.freeze({ type: 'tool-call', id: 'call_1|fc_1', name: 'read', arguments: '{"path":"a.txt"}' }),
    ]),
    source: Object.freeze({
      kind: 'model',
      provider: 'openai',
      model: 'gpt-5.4',
      replayState: Object.freeze({
        response: Object.freeze({
          kind: 'pi-ai',
          version: 2,
          api: 'openai-responses',
          provider: 'openai',
          model: 'gpt-5.4',
          stopReason: 'toolUse',
          prefixDigest: 'synthetic-prefix',
        }),
        blocks: Object.freeze([
          Object.freeze({ type: 'text', textSignature: '{"v":1,"id":"msg_1"}' }),
          Object.freeze({ type: 'tool-call' }),
        ]),
      }),
    }),
  });

  const a1 = toPiAssistant(frozenMsg);
  const digests = new WeakMap();
  const a2 = toPiAssistant(frozenMsg, undefined, digests);
  assert.equal(digests.get(a2), 'synthetic-prefix');
  assert.equal(a1, a2);
  assert.equal(Object.isFrozen(a1), true);
  assert.equal(Object.isFrozen(a1.content), true);

  // Unfrozen message must not be cached
  const unfrozenMsg = {
    role: 'assistant',
    content: [{ type: 'text', text: 'hi' }],
    source: { kind: 'model', provider: 'openai', model: 'gpt-5.4' },
  };
  assert.notEqual(toPiAssistant(unfrozenMsg), toPiAssistant(unfrozenMsg));

  // Degraded replay must still invoke onDegrade every time
  const badReplay = Object.freeze({
    role: 'assistant',
    content: Object.freeze([Object.freeze({ type: 'text', text: 'x' })]),
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ bad: true }) }),
  });
  let degrades = 0;
  toPiAssistant(badReplay, () => degrades++);
  toPiAssistant(badReplay, () => degrades++);
  assert.equal(degrades, 2);

  // Assistant containing an empty tool-call name must NOT be cached (empty-tool-name-replay mutates name on openai-completions)
  const emptyToolMsg = Object.freeze({
    role: 'assistant',
    content: Object.freeze([
      Object.freeze({ type: 'tool-call', id: 'call_empty', name: '', arguments: '{}' }),
    ]),
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4' }),
  });
  const e1 = toPiAssistant(emptyToolMsg);
  e1.content[0].name = 'unknown';
  const e2 = toPiAssistant(emptyToolMsg);
  assert.notEqual(e1, e2);
  assert.equal(e2.content[0].name, '');
});

test('dsh-llm-deepseek serialize caches frozen assistant/user blocks safely across consecutive merges and model switches', () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js'), 'utf8');
  const replayRegion = extractRegion(src, '//#region lib/types/replay.js');
  const serializeRegion = extractRegion(src, '//#region lib/types/serialize.js');
  class LlmError extends Error {
    constructor(msg, code) { super(msg); this.code = code; }
  }
  const { serialize } = new Function(
    'LlmError', 'requestImageHandleText',
    replayRegion + '\n' + serializeRegion + '\nreturn { serialize };',
  )(LlmError, () => '');

  const connection = {
    models: [{ id: 'deepseek-chat' }, { id: 'deepseek-reasoner' }],
    defaults: { thinking: 'enabled', reasoningEffort: 'high' },
    maxTokens: 8192,
  };
  const user1 = Object.freeze({ role: 'user', content: Object.freeze([Object.freeze({ type: 'text', text: 'u1' })]) });
  const user2 = Object.freeze({ role: 'user', content: Object.freeze([Object.freeze({ type: 'text', text: 'u2' })]) });
  const asst = Object.freeze({
    role: 'assistant',
    content: Object.freeze([
      Object.freeze({ type: 'reasoning', text: 'think' }),
      Object.freeze({ type: 'text', text: 'answer' }),
      Object.freeze({ type: 'tool-call', id: 'tc_1', name: 'bash', arguments: '{"cmd":"pwd"}' }),
    ]),
    source: Object.freeze({
      kind: 'model',
      model: 'deepseek-reasoner',
      replayState: Object.freeze({
        response: Object.freeze({ kind: 'deepseek-messages', version: 1, model: 'deepseek-reasoner' }),
        blocks: Object.freeze([
          Object.freeze({ type: 'reasoning', signature: 'sig_abc' }),
          Object.freeze({ type: 'text' }),
          Object.freeze({ type: 'tool-call' }),
        ]),
      }),
    }),
  });
  const toolRes = Object.freeze({
    role: 'tool',
    toolCallId: 'tc_1',
    content: Object.freeze([Object.freeze({ type: 'text', text: '/tmp' })]),
  });

  // Consecutive user messages merge via previous.content.push(...content); cached arrays must never be mutated!
  const b1 = serialize({ model: 'deepseek-reasoner', system: 'sys' }, connection, [user1, user2, asst, toolRes], new Map(), () => '');
  const b2 = serialize({ model: 'deepseek-reasoner', system: 'sys' }, connection, [user1, user2, asst, toolRes], new Map(), () => '');
  assert.equal(JSON.stringify(b1), JSON.stringify(b2));
  assert.equal(b1.messages[0].content.length, 2);
  assert.equal(b2.messages[0].content.length, 2);
  assert.equal(b1.messages[1].content[0].signature, 'sig_abc');

  // Switching target model must NOT leak the deepseek-reasoner thinking signature into deepseek-chat
  const bCross = serialize({ model: 'deepseek-chat', system: 'sys' }, connection, [user1, asst, toolRes], new Map(), () => '');
  assert.equal('signature' in bCross.messages[1].content[0], false);

  // Degraded replay must still invoke onReplayDegrade on every call
  const badAsst = Object.freeze({
    role: 'assistant',
    content: Object.freeze([Object.freeze({ type: 'text', text: 'ok' })]),
    source: Object.freeze({ kind: 'model', model: 'deepseek-reasoner', replayState: Object.freeze({ broken: true }) }),
  });
  let degrades = 0;
  serialize({ model: 'deepseek-reasoner' }, connection, [user1, badAsst], new Map(), () => '', () => degrades++);
  serialize({ model: 'deepseek-reasoner' }, connection, [user1, badAsst], new Map(), () => '', () => degrades++);
  assert.equal(degrades, 2);
});

test('dsh-llm-deepseek Phase 1 zero-alloc tool pairing, copy-on-write merges, and non-frozen guard', () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js'), 'utf8');
  const replayRegion = extractRegion(src, '//#region lib/types/replay.js');
  const serializeRegion = extractRegion(src, '//#region lib/types/serialize.js');
  class LlmError extends Error {
    constructor(msg, code) { super(msg); this.code = code; }
  }
  const { serialize } = new Function(
    'LlmError', 'requestImageHandleText',
    replayRegion + '\n' + serializeRegion + '\nreturn { serialize };',
  )(LlmError, () => '');

  const connection = {
    models: [{ id: 'deepseek-reasoner' }],
    defaults: { thinking: 'enabled', reasoningEffort: 'high' },
    maxTokens: 8192,
  };
  const freeze = (v) => {
    if (v && typeof v === 'object') {
      if (Array.isArray(v)) v.forEach(freeze);
      else Object.values(v).forEach(freeze);
      Object.freeze(v);
    }
    return v;
  };

  // Parallel tool_use (2 calls -> Set promotion) + consecutive frozen tool results + trailing user text (reordering)
  const u0 = freeze({ role: 'user', content: [{ type: 'text', text: 'start' }] });
  const aParallel = freeze({
    role: 'assistant',
    content: [
      { type: 'tool-call', id: 'tc_a', name: 'read_file', arguments: '{"p":"a","nested":{"list":[1,2]}}' },
      { type: 'tool-call', id: 'tc_b', name: 'read_file', arguments: '{"p":"b"}' },
    ],
    source: { kind: 'model', model: 'deepseek-reasoner' },
  });
  const tA = freeze({ role: 'tool', toolCallId: 'tc_a', isError: false, content: [{ type: 'text', text: 'res_a' }] });
  const tB = freeze({ role: 'tool', toolCallId: 'tc_b', isError: true, content: [{ type: 'text', text: 'res_b' }] });
  const uMid = freeze({ role: 'user', content: [{ type: 'text', text: 'interleaved' }] });

  // Order [uMid, tB, tA] merges into one user turn and must reorder tool_results before text without mutating caches
  const p1 = serialize({ model: 'deepseek-reasoner' }, connection, [u0, aParallel, uMid, tB, tA], new Map(), () => '');
  const p2 = serialize({ model: 'deepseek-reasoner' }, connection, [u0, aParallel, uMid, tB, tA], new Map(), () => '');
  assert.equal(JSON.stringify(p1), JSON.stringify(p2));
  assert.equal(Object.isFrozen(p1.messages[1].content), true);
  assert.equal(Object.isFrozen(p1.messages[1].content[0]), true);
  assert.equal(Object.isFrozen(p1.messages[1].content[0].input), true);
  assert.equal(Object.isFrozen(p1.messages[1].content[0].input.nested), true);
  assert.equal(Object.isFrozen(p1.messages[1].content[0].input.nested.list), true);
  assert.deepEqual(p1.messages[2].content.map(b => b.type), ['tool_result', 'tool_result', 'text']);
  assert.deepEqual(p1.messages[2].content.slice(0, 2).map(b => b.tool_use_id), ['tc_b', 'tc_a']);
  assert.equal(p1.messages[2].content[1].is_error, false);
  assert.equal(p1.messages[2].content[0].is_error, true);

  // Error cases must preserve exact messages
  const aDup = freeze({
    role: 'assistant',
    content: [
      { type: 'tool-call', id: 'dup', name: 'bash', arguments: '{}' },
      { type: 'tool-call', id: 'dup', name: 'bash', arguments: '{}' },
    ],
    source: { kind: 'model', model: 'deepseek-reasoner' },
  });
  assert.throws(
    () => serialize({ model: 'deepseek-reasoner' }, connection, [u0, aDup], new Map(), () => ''),
    /duplicate tool call id/,
  );
  assert.throws(
    () => serialize({ model: 'deepseek-reasoner' }, connection, [u0, tA], new Map(), () => ''),
    /tool result has no matching call/,
  );
  assert.throws(
    () => serialize({ model: 'deepseek-reasoner' }, connection, [u0, aParallel, tA, uMid], new Map(), () => ''),
    /tool calls need immediate results/,
  );
  assert.throws(
    () => serialize({ model: 'deepseek-reasoner' }, connection, [u0, aParallel], new Map(), () => ''),
    /history ends with unresolved tools/,
  );

  // Shallow-frozen blocks array with a mutable inner block must NOT be cached in __dshDeepSeekSafeNonDevBlocks / TextInputCache
  const mutableInner = { type: 'text', text: 'v1' };
  const shallowFrozenMsg = Object.freeze({ role: 'user', content: Object.freeze([mutableInner]) });
  const m1 = serialize({ model: 'deepseek-reasoner' }, connection, [shallowFrozenMsg], new Map(), () => '');
  assert.equal(m1.messages[0].content[0].text, 'v1');
  mutableInner.text = 'v2';
  const m2 = serialize({ model: 'deepseek-reasoner' }, connection, [shallowFrozenMsg], new Map(), () => '');
  assert.equal(m2.messages[0].content[0].text, 'v2');
  mutableInner.type = 'tool-addition';
  assert.throws(
    () => serialize({ model: 'deepseek-reasoner' }, connection, [shallowFrozenMsg], new Map(), () => ''),
    /tool-change blocks outside developer/,
  );
});

test('dsh-llm-deepseek prepareImages fast path handles mixed offloaded+retained images and developer tool-changes beta', async () => {
  const { once } = await import('node:events');
  const { createServer } = await import('node:http');
  const { DeepSeekAdapter, DeepSeekFileStore, resolveAdapterOptions } = await importOf('node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js');

  const receivedHeaders = [];
  const receivedBodies = [];
  let allowFilesUpload = false;
  const server = createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      if (req.url?.endsWith('/files')) {
        if (!allowFilesUpload) {
          res.writeHead(404, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ error: { message: 'no files api' } }));
          return;
        }
        const raw = Buffer.concat(chunks);
        const pngStart = raw.indexOf(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
        const iendIdx = pngStart >= 0 ? raw.indexOf(Buffer.from('IEND', 'ascii'), pngStart) : -1;
        const sizeBytes = (pngStart >= 0 && iendIdx >= 0) ? (iendIdx + 8 - pngStart) : raw.length;
        res.writeHead(200, { 'content-type': 'application/json', 'connection': 'close' });
        res.end(JSON.stringify({
          id: 'file_diag_1',
          type: 'file',
          mime_type: 'image/png',
          size_bytes: sizeBytes,
          created_at: new Date().toISOString(),
          filename: 'new.png',
        }));
        return;
      }
      receivedHeaders.push(req.headers['anthropic-beta'] ?? '');
      receivedBodies.push(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      res.writeHead(200, { 'content-type': 'text/event-stream', 'connection': 'close' });
      res.end(
        'event: message_start\ndata: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"deepseek-reasoner","content":[],"usage":{"input_tokens":10,"output_tokens":0}}}\n\n' +
        'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}\n\n' +
        'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n' +
        'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n' +
        'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}\n\n' +
        'event: message_stop\ndata: {"type":"message_stop"}\n\n',
      );
    });
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  try {
    const connection = resolveAdapterOptions({
      baseURL: `http://127.0.0.1:${server.address().port}/v1`,
      models: [{ id: 'deepseek-reasoner', inputModalities: ['text', 'image'] }],
      thinking: 'disabled',
      maxTokens: 64,
      fileUploadMaxRetries: 0,
    });
    const memIndex = { async get() {}, async commit(c) { return { record: c, accepted: true }; }, async remove() {}, async pruneExpired() {} };
    const pngBytes = new Uint8Array([
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
      0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89,
      0x00, 0x00, 0x00, 0x0d, 0x49, 0x44, 0x41, 0x54,
      0x78, 0x9c, 0x63, 0x60, 0xf8, 0xcf, 0x00, 0x00,
      0x00, 0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4,
      0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
    ]);
    const refOffloaded = Object.freeze({ attachmentId: 'sha256:off1', name: 'old.png', mediaType: 'image/png', width: 1, height: 1, bytes: pngBytes.length });
    const refRetained = Object.freeze({ attachmentId: 'sha256:ret1', name: 'new.png', mediaType: 'image/png', width: 1, height: 1, bytes: pngBytes.length });
    const attachments = {
      async readImageRequest(ref) {
        return { attachment: ref, variantId: `v_${ref.attachmentId}`, mediaType: 'image/png', width: 1, height: 1, bytes: pngBytes.length, data: pngBytes };
      },
    };
    const adapterWithImg = new DeepSeekAdapter({
      options: () => connection,
      resolveFiles: () => new DeepSeekFileStore({ index: memIndex }),
      resolveAttachments: () => attachments,
      resolveAuth: async () => ({ headers: { 'x-api-key': 'test-only' } }),
      resolveUserId: () => 'test-user',
      prepareExtensions: async () => ({ fields: {}, accept: async () => {} }),
    });
    const u1 = Object.freeze({ role: 'user', source: Object.freeze({ kind: 'user' }), content: Object.freeze([Object.freeze({ type: 'text', text: 'hi' })]) });
    const devAdd = Object.freeze({
      role: 'developer',
      source: Object.freeze({ kind: 'system' }),
      content: Object.freeze([Object.freeze({ type: 'tool-addition', toolName: 'extra_tool' })]),
    });
    const uMixedImg = Object.freeze({
      role: 'user',
      source: Object.freeze({ kind: 'user' }),
      content: Object.freeze([
        Object.freeze({ type: 'image', attachment: refOffloaded, offloaded: true }),
        Object.freeze({ type: 'image', attachment: refRetained }),
      ]),
    });
    const aBadImg = Object.freeze({
      role: 'assistant',
      source: Object.freeze({ kind: 'model', model: 'deepseek-reasoner' }),
      content: Object.freeze([Object.freeze({ type: 'image', attachment: refRetained })]),
    });
    const aOffloadedOnly = Object.freeze({
      role: 'assistant',
      source: Object.freeze({ kind: 'model', model: 'deepseek-reasoner' }),
      content: Object.freeze([Object.freeze({ type: 'image', attachment: refOffloaded, offloaded: true })]),
    });
    for await (const _ of adapterWithImg.stream({ provider: 'deepseek', model: 'deepseek-reasoner', messages: [u1] })) {}
    for await (const _ of adapterWithImg.stream({ provider: 'deepseek', model: 'deepseek-reasoner', messages: [u1, devAdd] })) {}
    // Mixed offloaded + retained image in one message (warm prefix u1 hits __dshDeepSeekPlainImageBlocks)
    for await (const _ of adapterWithImg.stream({ provider: 'deepseek', model: 'deepseek-reasoner', messages: [u1, aOffloadedOnly, uMixedImg] })) {}
    // Verify mixed wire payload has offloaded placeholder text + inline base64 retained image
    const mixedBody = receivedBodies[2];
    assert.equal(mixedBody.messages.length, 3);
    assert.equal(mixedBody.messages[1].content[0].type, 'text');
    assert.equal(mixedBody.messages[2].content[0].type, 'text');
    assert.equal(mixedBody.messages[2].content.some(b => b.type === 'image' && b.source?.type === 'base64'), true);

    // Enable /files upload and verify file-backed wire payload after warm plain-prefix skip
    allowFilesUpload = true;
    for await (const _ of adapterWithImg.stream({ provider: 'deepseek', model: 'deepseek-reasoner', messages: [u1, aOffloadedOnly, uMixedImg] })) {}
    const filesBody = receivedBodies[3];
    assert.equal(filesBody.messages[2].content.some(b => b.type === 'image' && b.source?.type === 'file' && b.source?.file_id === 'file_diag_1'), true);
    assert.match(receivedHeaders[3], /files/i);

    await assert.rejects(
      async () => {
        for await (const _ of adapterWithImg.stream({ provider: 'deepseek', model: 'deepseek-reasoner', messages: [u1, aBadImg] })) {}
      },
      /supports images only in user messages and tool results/,
    );
    assert.equal(receivedHeaders[0], '');
    assert.match(receivedHeaders[1], /tool-changes|tool/i);
    assert.equal(receivedHeaders.length, 4);
  } finally {
    server.closeAllConnections?.();
    await new Promise(r => server.close(r));
  }
});

test('dsh-llm-pi-ai toPiContextWithImages fast path skips frozen plain prefix and preserves offloaded/retained images', async () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js'), 'utf8');
  assert.match(src, /const __dshPiPlainImageBlocks = \/\* @__PURE__ \*\/ new WeakSet\(\);/);
  const { PiAiAdapter } = await importOf('node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js');
  assert.equal(typeof PiAiAdapter, 'function');
  // Exercise toPiContextWithImages directly from the patched context region with a minimal mock harness
  const ctxRegion = extractRegion(src, '//#region lib/types/context.js');
  const { toPiContext } = new Function(
    'LlmError', 'contentHasImage', 'offloadedImageText', 'projectOffloadedImages',
    'requestImageHandleText', 'textOnlyImageText', 'uniqueRequestImageRefs', 'requestImageBudgetFailure',
    'toPiAssistant', 'requestImageDimensions', 'longEdgeDimensions',
    '__dshValidHistoryCache', '__dshPlainUserContentCache', '__dshPiPlainImageBlocks',
    ctxRegion + '\nreturn { toPiContext };',
  )(
    class LlmError extends Error { constructor(m, c) { super(m); this.code = c; } static fromFailure(f) { return new Error(f.message); } },
    (blocks) => blocks.some((b) => b.type === 'image'),
    (ref) => `[offloaded:${ref.name}]`,
    (msgs, ph) => msgs.map((m) => ({
      ...m,
      content: m.content.map((b) => (b.type === 'image' && b.offloaded === true ? { type: 'text', text: ph(b.attachment) } : b)),
    })),
    (ref) => `[img:${ref.name}]`,
    (ref) => `[textonly:${ref.name}]`,
    () => { throw new Error('should not call uniqueRequestImageRefs when fast path is active'); },
    (imgMsgs, versions, budget) => (imgMsgs.length > (budget.maxImages ?? 99) ? { message: 'over budget' } : undefined),
    (m) => ({ role: 'assistant', content: [{ type: 'text', text: m.content[0].text }], timestamp: 0 }),
    (w, h) => ({ width: w, height: h }),
    (w, h) => ({ width: w, height: h }),
    new WeakSet(),
    new WeakMap(),
    new WeakSet(),
  );
  const png = new Uint8Array([1, 2, 3, 4]);
  const refOff = Object.freeze({ attachmentId: 'off', name: 'old.png', mediaType: 'image/png', width: 1, height: 1, bytes: 4 });
  const refRet = Object.freeze({ attachmentId: 'ret', name: 'new.png', mediaType: 'image/png', width: 1, height: 1, bytes: 4 });
  const uPlain = Object.freeze({ role: 'user', content: Object.freeze([Object.freeze({ type: 'text', text: 'hello' })]) });
  const uMixed = Object.freeze({
    role: 'user',
    content: Object.freeze([
      Object.freeze({ type: 'image', attachment: refOff, offloaded: true }),
      Object.freeze({ type: 'image', attachment: refRet }),
    ]),
  });
  let reads = 0;
  const imagesOpt = {
    attachments: { async readImageRequest(ref) { reads++; return { attachment: ref, mediaType: 'image/png', width: 1, height: 1, bytes: 4, data: png }; } },
    resolveImageAccess: () => undefined,
    maxRequestImages: 4,
  };
  const c1 = await toPiContext({ messages: [uPlain, uMixed] }, imagesOpt);
  const c2 = await toPiContext({ messages: [uPlain, uMixed] }, imagesOpt);
  assert.equal(reads, 2);
  assert.equal(JSON.stringify(c1), JSON.stringify(c2));
  assert.equal(c1.messages[1].content[0].text, '[offloaded:old.png]');
  assert.equal(c1.messages[1].content.some((b) => b.type === 'image'), true);
});

test('dsh-llm forAdapter caches stripped frozen foreign-adapter messages, deep-freezes safely, and avoids stale mutable caches', () => {
  const openaiAdapter = { name: 'openai' };
  const deepseekAdapter = { name: 'deepseek' };
  const runtimeStub = {
    adapters: new Map([
      ['openai', { adapter: openaiAdapter }],
      ['deepseek', { adapter: deepseekAdapter }],
    ]),
  };
  const callForAdapter = (opts, adapter) => LlmRuntime.prototype.forAdapter.call(runtimeStub, opts, adapter);

  const userMsg = createMessage({
    role: 'user',
    content: [{ type: 'text', text: 'hello' }],
    source: { kind: 'user' },
  });
  const foreignAssistant = createMessage({
    role: 'assistant',
    content: [{ type: 'text', text: 'from responses' }],
    source: {
      kind: 'model',
      provider: 'openai',
      model: 'gpt-5.4',
      replayState: { items: [{ type: 'reasoning', id: 'rs_1' }] },
    },
  });
  const ownAssistant = freezeMessage({
    id: 'msg_own',
    role: 'assistant',
    content: [{ type: 'text', text: 'from deepseek' }],
    source: {
      kind: 'model',
      provider: 'deepseek',
      model: 'deepseek-reasoner',
      replayState: { thinking: 'sig' },
    },
  });

  // Same-adapter messages return options unchanged without copying
  const ownOpts = Object.freeze({
    provider: 'deepseek',
    model: 'deepseek-reasoner',
    messages: Object.freeze([userMsg, ownAssistant]),
  });
  assert.equal(callForAdapter(ownOpts, deepseekAdapter), ownOpts);

  // Foreign-adapter frozen assistant strips replayState and reuses exact frozen message ref across turns
  const ac = new AbortController();
  const mutableMeta = { nested: { flag: 1 } };
  const opts1 = Object.freeze({
    provider: 'deepseek',
    model: 'deepseek-reasoner',
    signal: ac.signal,
    meta: Object.freeze(mutableMeta), // shallow-frozen outer with mutable inner child
    messages: Object.freeze([userMsg, foreignAssistant, ownAssistant]),
  });
  const opts2 = Object.freeze({
    provider: 'deepseek',
    model: 'deepseek-reasoner',
    signal: ac.signal,
    messages: Object.freeze([userMsg, foreignAssistant, ownAssistant]),
  });

  const res1 = callForAdapter(opts1, deepseekAdapter);
  const res2 = callForAdapter(opts2, deepseekAdapter);

  assert.notEqual(res1, opts1);
  assert.equal(res1.messages[0], userMsg);
  assert.equal(res1.messages[2], ownAssistant);
  assert.equal(res1.messages[1].source.replayState, undefined);
  assert.deepEqual(res1.messages[1].source, { kind: 'model', provider: 'openai', model: 'gpt-5.4' });
  assert.equal(res1.messages[1], res2.messages[1], 'stripped foreign-adapter frozen message must reuse identical ref');
  assert.equal(Object.isFrozen(res1), true);
  assert.equal(Object.isFrozen(res1.messages), true);
  assert.equal(Object.isFrozen(res1.messages[1]), true);
  assert.equal(Object.isFrozen(res1.messages[1].source), true);
  // Shallow-frozen outer with mutable inner child must still get inner child frozen by __dshDeepFreezeOnce
  assert.equal(Object.isFrozen(mutableMeta.nested), true);
  // AbortSignal must not be frozen or broken
  assert.equal(res1.signal, ac.signal);
  assert.equal(Object.isFrozen(ac.signal), false);

  // Shallow-frozen foreign assistant with mutable inner content must NOT be cached
  const mutableBlock = { type: 'text', text: 'v1' };
  const shallowForeign = Object.freeze({
    id: 'msg_shallow',
    role: 'assistant',
    content: Object.freeze([mutableBlock]),
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ x: 1 }) }),
  });
  const s1 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [shallowForeign] }, deepseekAdapter);
  mutableBlock.text = 'v2';
  const s2 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [shallowForeign] }, deepseekAdapter);
  assert.equal(s1.messages[0].content[0].text, 'v1');
  assert.equal(s2.messages[0].content[0].text, 'v2');
  assert.notEqual(s1.messages[0], s2.messages[0]);

  // Non-plain frozen object (Map) inside message must NOT be treated as immutable plain data
  const bag = Object.freeze(new Map([['k', 'v1']]));
  const mapForeign = Object.freeze({
    id: 'msg_map',
    role: 'assistant',
    content: Object.freeze([Object.freeze({ type: 'text', text: 'hi' })]),
    extra: bag,
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ x: 1 }) }),
  });
  const m1 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [mapForeign] }, deepseekAdapter);
  bag.set('k', 'v2');
  const m2 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [mapForeign] }, deepseekAdapter);
  assert.equal(m1.messages[0].extra.get('k'), 'v1');
  assert.equal(m2.messages[0].extra.get('k'), 'v2');

  // Array subclass, Proxy, and non-enumerable mutable property must NEVER be cached as immutable plain data
  class TaggedArray extends Array {}
  const subArr = Object.freeze(TaggedArray.from([Object.freeze({ type: 'text', text: 'sub' })]));
  const subForeign = Object.freeze({
    id: 'msg_sub',
    role: 'assistant',
    content: subArr,
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ x: 1 }) }),
  });
  const sub1 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [subForeign] }, deepseekAdapter);
  const sub2 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [subForeign] }, deepseekAdapter);
  assert.notEqual(sub1.messages[0], sub2.messages[0]);

  let proxyText = 'p1';
  const proxyTarget = Object.freeze({
    id: 'msg_proxy',
    role: 'assistant',
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ x: 1 }) }),
  });
  const proxyForeign = new Proxy(proxyTarget, {
    get(target, prop, receiver) {
      if (prop === 'content') return Object.freeze([Object.freeze({ type: 'text', text: proxyText })]);
      return Reflect.get(target, prop, receiver);
    },
  });
  const pr1 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [proxyForeign] }, deepseekAdapter);
  proxyText = 'p2';
  const pr2 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [proxyForeign] }, deepseekAdapter);
  assert.notEqual(pr1.messages[0], pr2.messages[0]);
  assert.equal(pr1.messages[0].source.replayState, undefined);
  assert.equal(pr2.messages[0].source.replayState, undefined);

  const nonEnumInner = { type: 'text', text: 'ne1' };
  const nonEnumForeign = {
    id: 'msg_ne',
    role: 'assistant',
    source: Object.freeze({ kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: Object.freeze({ x: 1 }) }),
  };
  Object.defineProperty(nonEnumForeign, 'content', {
    value: Object.freeze([nonEnumInner]),
    enumerable: false,
    writable: false,
    configurable: false,
  });
  Object.freeze(nonEnumForeign);
  const ne1 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [nonEnumForeign] }, deepseekAdapter);
  nonEnumInner.text = 'ne2';
  const ne2 = callForAdapter({ provider: 'deepseek', model: 'deepseek-chat', messages: [nonEnumForeign] }, deepseekAdapter);
  assert.notEqual(ne1.messages[0], ne2.messages[0]);

  // freezeMessage must deep-freeze array non-index own properties, handle Date/cyclic/sparse safely
  const arrWithExtra = [{ type: 'text', text: 'hi' }];
  arrWithExtra.extra = { mutable: 'v1' };
  const frozenExtra = freezeMessage({
    id: 'msg_extra',
    role: 'assistant',
    content: arrWithExtra,
    source: { kind: 'model', provider: 'openai', model: 'gpt-5.4', replayState: { x: 1 } },
  });
  assert.equal(Object.isFrozen(frozenExtra.content.extra), true);
  assert.throws(() => { frozenExtra.content.extra.mutable = 'v2'; }, TypeError);

  const sparse = [];
  sparse[100_000] = { type: 'text', text: 'sparse' };
  const cyclic = { id: 'msg_cyc', role: 'user', content: [{ type: 'text', text: 'ok' }], when: new Date(0), sparse };
  cyclic.self = cyclic;
  const frozenCyclic = freezeMessage(cyclic);
  assert.equal(Object.isFrozen(frozenCyclic), true);
  assert.equal(Object.isFrozen(frozenCyclic.sparse[100_000]), true);
  assert.equal(frozenCyclic.self, frozenCyclic);

  // Throwing getter on frozen options must propagate without poisoning deepFreeze cache
  let boom = true;
  const getterObj = {};
  Object.defineProperty(getterObj, 'evil', {
    enumerable: true,
    get() {
      if (boom) throw new Error('getter-boom');
      return { ok: true };
    },
  });
  const optsThrow = Object.freeze({
    provider: 'deepseek',
    model: 'deepseek-chat',
    trap: getterObj,
    messages: Object.freeze([foreignAssistant]),
  });
  assert.throws(() => callForAdapter(optsThrow, deepseekAdapter), /getter-boom/);
  boom = false;
  const resAfterThrow = callForAdapter(optsThrow, deepseekAdapter);
  assert.equal(resAfterThrow.messages[0], res1.messages[1]);
});

test('dsh-llm public projections preserve unfrozen contract, guard inherited type, and adapterStream caches frozen projections', async () => {
  const plainMsg = createMessage({
    role: 'user',
    content: [{ type: 'text', text: 'plain' }],
    source: { kind: 'user' },
  });
  const plainList = Object.freeze([plainMsg]);
  assert.equal(projectFilesToText(plainList, () => '/x'), plainList);
  assert.equal(projectImagesForTextModel(plainList), plainList);

  // Inherited `type` from mutable prototype must NEVER enter negative WeakSets
  const proto = { type: 'text' };
  const protoBlock = Object.freeze(Object.create(proto));
  const protoMsg = Object.freeze({
    id: 'msg_proto',
    role: 'user',
    content: Object.freeze([protoBlock]),
    source: Object.freeze({ kind: 'user' }),
  });
  assert.equal(projectFilesToText([protoMsg], () => '/p')[0], protoMsg);
  assert.equal(projectImagesForTextModel([protoMsg])[0], protoMsg);
  proto.type = 'file';
  proto.attachment = Object.freeze({ attachmentId: 'sha256:1234567890abcdef', name: 'x.txt', bytes: 1 });
  const protoFileOut = projectFilesToText([protoMsg], () => '/p');
  assert.notEqual(protoFileOut[0], protoMsg);
  assert.match(protoFileOut[0].content[0].text, /\/p/);
  proto.type = 'image';
  const protoImgOut = projectImagesForTextModel([protoMsg]);
  assert.notEqual(protoImgOut[0], protoMsg);
  assert.equal(protoImgOut[0].content[0].type, 'text');

  // Public projectFilesToText / projectImagesForTextModel keep upstream unfrozen return contract
  const fileMsg = createMessage({
    role: 'user',
    content: [
      { type: 'text', text: 'see files' },
      { type: 'file', attachment: { attachmentId: 'sha256:1234567890abcdef', name: 'doc1.txt', bytes: 42 } },
      { type: 'file', attachment: { attachmentId: 'sha256:abcdef0123456789', name: 'doc2.txt', bytes: 84 } },
    ],
    source: { kind: 'user' },
  });
  const imgMsg = createMessage({
    role: 'user',
    content: [
      { type: 'text', text: 'pic' },
      { type: 'image', attachment: { attachmentId: 'sha256:abcdef1234567890', name: 'a.png', mediaType: 'image/png', width: 100, height: 100, bytes: 123 } },
    ],
    source: { kind: 'user' },
  });
  const pubFile = projectFilesToText([plainMsg, fileMsg], (ref) => `/pub/${ref.name}`);
  assert.equal(Object.isFrozen(pubFile[1]), false);
  assert.equal(Object.isFrozen(pubFile[1].content), false);
  const pubImg = projectImagesForTextModel([plainMsg, imgMsg]);
  assert.equal(Object.isFrozen(pubImg[1]), false);
  assert.equal(Object.isFrozen(pubImg[1].content), false);

  // Exercise LlmRuntime.prototype.adapterStream end-to-end with frozen & unfrozen options
  const foreignAssistant = createMessage({
    role: 'assistant',
    content: [{ type: 'text', text: 'from responses' }],
    source: {
      kind: 'model',
      provider: 'openai',
      model: 'gpt-5.4',
      replayState: { items: [{ type: 'reasoning', id: 'rs_9' }] },
    },
  });
  const openaiAdapter = { name: 'openai' };
  const deepseekAdapter = { name: 'deepseek' };
  let currentDir = '/work';
  let throwResolve = false;
  let resolveCalls = 0;
  const dispatched = [];
  const runtimeStub = {
    ctx: { get: () => undefined },
    adapters: new Map([
      ['openai', { adapter: openaiAdapter }],
      ['deepseek', { adapter: deepseekAdapter }],
    ]),
    forAdapter: LlmRuntime.prototype.forAdapter,
    fileReadPath(ref) {
      resolveCalls++;
      if (throwResolve) throw new Error('fs-boom');
      return currentDir === undefined ? undefined : `${currentDir}/${ref.name}`;
    },
  };
  const makePrepared = (config) => ({
    registration: { adapter: deepseekAdapter },
    config,
    modelInfo: { id: config.model, inputModalities: ['text'], toolUpdate: 'none' },
    dispatch(adapterOpts) {
      dispatched.push(adapterOpts);
      return (async function* () {
        yield { type: 'finish', reason: { kind: 'stop' } };
      })();
    },
  });
  const drain = async (opts, prepared) => {
    const chunks = [];
    for await (const c of LlmRuntime.prototype.adapterStream.call(runtimeStub, opts, prepared)) chunks.push(c);
    return chunks;
  };

  const baseConfig = { provider: 'deepseek', model: 'deepseek-chat', maxTokens: 1024 };
  const frozenOpts1 = Object.freeze({
    ...baseConfig,
    messages: Object.freeze([plainMsg, foreignAssistant, fileMsg, imgMsg]),
  });
  const frozenOpts2 = Object.freeze({
    ...baseConfig,
    messages: Object.freeze([plainMsg, foreignAssistant, fileMsg, imgMsg]),
  });
  await drain(frozenOpts1, makePrepared(baseConfig));
  await drain(frozenOpts2, makePrepared(baseConfig));
  assert.equal(resolveCalls, 4, '2 file blocks x 2 turns = 4 resolvePath calls');
  assert.equal(dispatched.length, 2);
  assert.equal(dispatched[0].messages[0], plainMsg);
  assert.equal(dispatched[0].messages[1], dispatched[1].messages[1], 'foreign assistant stripped ref reused');
  assert.equal(dispatched[0].messages[2], dispatched[1].messages[2], 'frozen multi-file projected ref reused');
  assert.equal(dispatched[0].messages[3], dispatched[1].messages[3], 'frozen text-only image projected ref reused');
  assert.equal(Object.isFrozen(dispatched[0].messages[2]), true);
  assert.equal(Object.isFrozen(dispatched[0].messages[3]), true);
  assert.match(dispatched[0].messages[2].content[1].text, /\/work\/doc1\.txt/);
  assert.match(dispatched[0].messages[2].content[2].text, /\/work\/doc2\.txt/);

  // Changing resolved path invalidates file cache immediately
  currentDir = '/moved';
  await drain(frozenOpts2, makePrepared(baseConfig));
  assert.notEqual(dispatched[2].messages[2], dispatched[0].messages[2]);
  assert.match(dispatched[2].messages[2].content[1].text, /\/moved\/doc1\.txt/);
  assert.equal(dispatched[2].messages[3], dispatched[0].messages[3], 'image cache unaffected by file path change');

  // Changing to undefined path invalidates file cache cleanly
  currentDir = undefined;
  await drain(frozenOpts2, makePrepared(baseConfig));
  assert.notEqual(dispatched[3].messages[2], dispatched[2].messages[2]);
  assert.match(dispatched[3].messages[2].content[1].text, /cannot access a readable path/);

  // Throwing resolvePath yields adapter failure chunk without poisoning cache
  throwResolve = true;
  const errChunks = await drain(frozenOpts2, makePrepared(baseConfig));
  assert.equal(errChunks[0].type, 'finish');
  assert.equal(errChunks[0].reason.kind, 'error');
  throwResolve = false;
  currentDir = '/moved';
  await drain(frozenOpts2, makePrepared(baseConfig));
  assert.match(dispatched[4].messages[2].content[1].text, /\/moved\/doc1\.txt/);

  // Unfrozen options passed to adapterStream must keep projected messages unfrozen
  const unfrozenOpts = {
    ...baseConfig,
    messages: [plainMsg, fileMsg, imgMsg],
  };
  await drain(unfrozenOpts, makePrepared(baseConfig));
  assert.equal(Object.isFrozen(dispatched[5]), false);
  assert.equal(Object.isFrozen(dispatched[5].messages[1]), false);
  assert.equal(Object.isFrozen(dispatched[5].messages[2]), false);

  // Message with non-enumerable mutable content frozen via __dshDeepFreezeOnce must NOT poison __dshImmutablePlainNodes
  const hiddenAtt = { attachmentId: 'sha256:1234567890abcdef', name: 'hidden_v1.txt', bytes: 10 };
  const hiddenMsg = { id: 'msg_hidden_file', role: 'user', source: Object.freeze({ kind: 'user' }) };
  Object.defineProperty(hiddenMsg, 'content', {
    value: [{ type: 'file', attachment: hiddenAtt }],
    enumerable: false,
    writable: false,
    configurable: false,
  });
  Object.freeze(hiddenMsg);
  currentDir = '/work';
  const hiddenOpts = Object.freeze({
    ...baseConfig,
    messages: Object.freeze([hiddenMsg, foreignAssistant]),
  });
  runtimeStub.forAdapter(hiddenOpts, deepseekAdapter);
  await drain(hiddenOpts, makePrepared(baseConfig));
  hiddenAtt.name = 'hidden_v2.txt';
  await drain(hiddenOpts, makePrepared(baseConfig));
  assert.match(dispatched[6].messages[0].content[0].text, /hidden_v1\.txt/);
  assert.match(dispatched[7].messages[0].content[0].text, /hidden_v2\.txt/);
});
