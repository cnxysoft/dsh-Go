// Locked Android engine: verify the optional fail-open Symbol.for('bili.responses.beforeStringify')
// hook in @earendil-works/pi-ai/dist/api/openai-responses.js.
// Usage: DSH_PREFIX=<patched Android prefix> node --test runtime/tests/android-responses-before-stringify.test.mjs
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import test from 'node:test';

const rawPrefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
if (!rawPrefix) throw new Error('Set DSH_TEST_PREFIX or DSH_PREFIX to a patched Android runtime');
const prefix = resolve(rawPrefix);

const targetFile = join(prefix, 'node_modules/@earendil-works/pi-ai/dist/api/openai-responses.js');
const HOOK_KEY = Symbol.for('bili.responses.beforeStringify');

function extractRetryAttemptBody(source) {
  const start = source.indexOf('await retryProviderRequest(() => {');
  assert.notEqual(start, -1, 'missing patched retryProviderRequest hook block');
  const end = source.indexOf('return client.responses.create(attemptParams, requestOptions).withResponse();', start);
  assert.notEqual(end, -1, 'missing client.responses.create(attemptParams, ...) call');
  const blockEnd = source.indexOf('}, {', end);
  assert.notEqual(blockEnd, -1, 'missing retryProviderRequest callback closing');
  const fnStart = source.indexOf('() => {', start);
  return source.slice(fnStart, blockEnd + 1);
}

test('patched openai-responses.js passes node --check syntax validation', () => {
  const res = spawnSync(process.execPath, ['--check', targetFile], { encoding: 'utf8' });
  assert.equal(res.status, 0, `openai-responses.js syntax error: ${res.stderr}`);
});

test('bili.responses.beforeStringify hook transforms attemptParams safely, preserves origParams on retry, and fails open', async t => {
  const src = readFileSync(targetFile, 'utf8');
  const attemptFnSrc = extractRetryAttemptBody(src);
  const makeAttempt = new Function(
    'params', 'options', 'model', 'client', 'requestOptions',
    `return (${attemptFnSrc});`,
  );

  let unhandled = 0;
  const onUnhandled = () => { unhandled++; };
  process.on('unhandledRejection', onUnhandled);
  t.after(() => {
    delete globalThis[HOOK_KEY];
    process.off('unhandledRejection', onUnhandled);
  });

  // Unfrozen origParams / origInput verifies the patch itself prevents in-place hook mutation
  const origInput = [{ role: 'user', content: 'old' }, { role: 'user', content: 'new' }];
  const origParams = { model: 'deepseek/deepseek-v4.1-flash', input: origInput, stream: true };
  const options = { sessionId: 'session-test-1' };
  const model = { baseUrl: 'http://127.0.0.1:18787/bili/https://example.invalid/v1' };
  const sent = [];
  const client = {
    responses: {
      create(p) {
        sent.push(p);
        return { withResponse: () => ({ data: null, response: { status: 200 } }) };
      },
    },
  };
  const attempt = makeAttempt(origParams, options, model, client, { maxRetries: 0 });

  // 1. Unregistered hook passes original params untouched
  delete globalThis[HOOK_KEY];
  attempt();
  assert.equal(sent.at(-1), origParams);

  // 2. Missing or empty sessionId (e.g. Companion auxiliary/screen calls) skips hook completely
  let noSessionCalls = 0;
  globalThis[HOOK_KEY] = () => { noSessionCalls++; return { ...origParams, input: [] }; };
  makeAttempt(origParams, {}, model, client, { maxRetries: 0 })();
  assert.equal(sent.at(-1), origParams);
  makeAttempt(origParams, { sessionId: '' }, model, client, { maxRetries: 0 })();
  assert.equal(sent.at(-1), origParams);
  assert.equal(noSessionCalls, 0);

  // 3. Registered hook receives full contract fields (preserving element references) and returns shallow replacement
  const seen = [];
  globalThis[HOOK_KEY] = payload => {
    seen.push(payload);
    return { ...payload.params, input: payload.params.input.slice(-1) };
  };
  attempt();
  assert.equal(seen.length, 1);
  assert.equal(seen[0].sessionId, 'session-test-1');
  assert.equal(seen[0].baseUrl, 'http://127.0.0.1:18787/bili/https://example.invalid/v1');
  assert.equal(seen[0].model, 'deepseek/deepseek-v4.1-flash');
  assert.equal(seen[0].api, 'openai-responses');
  assert.equal(seen[0].params.input[0], origInput[0]);
  assert.equal(seen[0].params.input[1], origInput[1]);
  assert.equal(sent.at(-1).input.length, 1);
  assert.equal(origParams.input.length, 2);

  // 4. Retry attempt still sees untouched origParams (never double-sliced)
  attempt();
  assert.equal(seen.length, 2);
  assert.deepEqual(seen[1].params, origParams);
  assert.equal(sent.at(-1).input.length, 1);

  // 5. In-place mutation by hook fails fast into fail-open without corrupting origParams or origInput
  globalThis[HOOK_KEY] = payload => {
    payload.params.input.pop();
    return payload.params;
  };
  attempt();
  assert.equal(sent.at(-1), origParams);
  assert.equal(origParams.input.length, 2);

  // 6. Throwing hook fails open with original params
  globalThis[HOOK_KEY] = () => { throw new Error('hook boom'); };
  attempt();
  assert.equal(sent.at(-1), origParams);

  // 7. Async / thenable hooks fail open without replacing params or leaking unhandled rejections
  globalThis[HOOK_KEY] = async payload => ({ ...payload.params, input: [] });
  attempt();
  assert.equal(sent.at(-1), origParams);

  globalThis[HOOK_KEY] = async () => { throw new Error('async hook boom'); };
  attempt();
  assert.equal(sent.at(-1), origParams);

  globalThis[HOOK_KEY] = () => ({ then(_ok, rej) { rej?.(new Error('custom thenable')); } });
  attempt();
  assert.equal(sent.at(-1), origParams);

  await new Promise(resolve => setImmediate(resolve));
  assert.equal(unhandled, 0, 'rejected async hook must not trigger unhandledRejection');

  // 8. Invalid / non-plain / incomplete return types fail open with original params
  for (const bad of [
    undefined, null, 'str', 42, ['not', 'an', 'object'],
    new Date(), new Map(), new Set(), /re/,
    {}, { model: 'deepseek/deepseek-v4.1-flash' }, { input: [] },
  ]) {
    globalThis[HOOK_KEY] = () => bad;
    attempt();
    assert.equal(sent.at(-1), origParams);
  }
});
