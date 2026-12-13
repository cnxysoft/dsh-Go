// Locked Android engine: verify bounded in-memory LRU caching for request images in
// LocalAttachmentStore and WeakMap base64 reuse in dsh-llm-pi-ai & dsh-llm-deepseek.
// Usage: DSH_PREFIX=<patched Android prefix> node --test runtime/tests/android-request-image-lru.test.mjs
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import test from 'node:test';

const rawPrefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
if (!rawPrefix) throw new Error('Set DSH_TEST_PREFIX or DSH_PREFIX to a patched Android runtime');
const prefix = resolve(rawPrefix);

const fileOf = rel => join(prefix, ...rel.split('/'));

function extractRegion(source, startMarker, endMarker = '//#endregion') {
  const start = source.indexOf(startMarker);
  assert.notEqual(start, -1, `missing region ${startMarker}`);
  const end = source.indexOf(endMarker, start);
  assert.notEqual(end, -1, `missing end of region ${startMarker}`);
  return source.slice(start, end);
}

test('all 3 patched JS modules pass node --check syntax validation', () => {
  for (const rel of [
    'node_modules/@deepseek-ai/dsh-attachment-local/lib/index.js',
    'node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js',
    'node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js',
  ]) {
    const res = spawnSync(process.execPath, ['--check', fileOf(rel)], { encoding: 'utf8' });
    assert.equal(res.status, 0, `${rel} syntax error: ${res.stderr}`);
  }
});

test('LocalAttachmentStore requestVersion caches verified images with LRU eviction and strict ref/abort checks', async () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-attachment-local/lib/index.js'), 'utf8');
  const region = extractRegion(src, '//#region lib/types/index.js');

  let readImageCalls = 0;
  let readRequestCalls = 0;
  let failNextRequest = false;

  class AttachmentStore {
    constructor(ctx) { this.ctx = ctx; }
  }
  class CompressionLimiter {
    run(task) { return Promise.resolve().then(task); }
  }
  const z = {
    object: () => ({}),
    string: () => ({}),
    number: () => ({
      min: () => ({ max: () => ({ default: () => ({}) }) }),
      step: () => ({
        min: () => ({
          default: () => ({}),
          max: () => ({ default: () => ({}) }),
        }),
      }),
    }),
  };

  const { LocalAttachmentStore } = new Function(
    'AttachmentStore',
    'CompressionLimiter',
    'z',
    'resolveDshHome',
    'join',
    'dshCachePath',
    'compressionFailure',
    'requestImageVariantId',
    'readRequestImageFile',
    'readImageFile',
    'normalizedImagePath',
    'saveFileVerbatim',
    'saveFileStreamVerbatim',
    'readFileStreamVerbatim',
    'storedFilePath',
    'validateImageFile',
    'prepareImageFile',
    'commitPreparedImageFile',
    region + '\nreturn { LocalAttachmentStore };',
  )(
    AttachmentStore,
    CompressionLimiter,
    z,
    v => v,
    (...parts) => parts.join('/'),
    () => '/tmp/cache',
    err => (err instanceof Error ? err : new Error(String(err))),
    (ref, target) => `sha256:${ref.attachmentId}:${target.width}x${target.height}:${target.maxImageBytes}:${target.imageTargetBytes}`,
    async (_cacheRoot, stored, target) => {
      readRequestCalls++;
      if (failNextRequest) {
        failNextRequest = false;
        throw new Error('transient decode failure');
      }
      return {
        variantId: `sha256:${stored.ref.attachmentId}:${target.width}x${target.height}:${target.maxImageBytes}:${target.imageTargetBytes}`,
        attachment: stored.ref,
        data: stored.data,
        mediaType: 'image/jpeg',
        bytes: stored.data.byteLength,
        width: stored.ref.width,
        height: stored.ref.height,
        depth: 'uchar',
        space: 'srgb',
        hasAlpha: false,
      };
    },
    async (_root, ref) => {
      readImageCalls++;
      if (ref.bytes !== ref._expectedBytes) {
        const err = new Error('Stored attachment metadata does not match its reference.');
        err.code = 'ATTACHMENT_CORRUPT';
        throw err;
      }
      return { ref, data: new Uint8Array(ref._payload) };
    },
    () => '',
    async () => ({}),
    async () => ({}),
    async function* () {},
    () => '',
    async () => {},
    async () => ({}),
    async () => ({}),
  );

  const store = new LocalAttachmentStore({}, { dshHome: '/tmp/dsh-home' });
  const target = { width: 1600, height: 900, maxImageBytes: 1024 * 1024, imageTargetBytes: 1024 * 1024 };
  const ref1 = Object.freeze({
    attachmentId: 'sha256:' + 'a'.repeat(64),
    mediaType: 'image/png',
    width: 800,
    height: 600,
    bytes: 4,
    name: 'shot1.png',
    _expectedBytes: 4,
    _payload: [1, 2, 3, 4],
  });

  // Cold miss populates cache; warm hit skips readImage & readRequestImageFile and returns identical object ref
  const r1 = await store.readImageRequest(ref1, target);
  const r2 = await store.readImageRequest(ref1, target);
  assert.equal(readImageCalls, 1);
  assert.equal(readRequestCalls, 1);
  assert.equal(r2, r1);
  assert.equal(r2.data, r1.data);

  // Same attachmentId + intrinsic fields with a different display name returns a shallow copy preserving caller ref
  const ref1Renamed = Object.freeze({ ...ref1, name: 'alias.png' });
  const r3 = await store.readImageRequest(ref1Renamed, target);
  assert.equal(readImageCalls, 1);
  assert.equal(r3.attachment, ref1Renamed);
  assert.equal(r3.data, r1.data);

  // Mismatched intrinsic ref fields must NOT hit cache and must fall through to integrity check
  const ref1Tampered = Object.freeze({ ...ref1, bytes: 999 });
  await assert.rejects(() => store.readImageRequest(ref1Tampered, target), { code: 'ATTACHMENT_CORRUPT' });
  assert.equal(readImageCalls, 2);

  // Pre-aborted signal must reject immediately even when cached
  const ac = new AbortController();
  ac.abort(new Error('cancelled'));
  assert.equal(await store.readImageRequest(ref1, target), r1);
  await assert.rejects(() => store.readImageRequest(ref1, target, ac.signal), /cancelled/);

  // Explicit stored argument bypasses both cache lookup and cache insertion
  const explicitStored = { ref: ref1, data: new Uint8Array([7, 7, 7, 7]) };
  const rStored = await store.requestVersion(ref1, target, explicitStored);
  assert.deepEqual([...rStored.data], [7, 7, 7, 7]);
  assert.equal(readRequestCalls, 2);
  // Original cached entry for ref1 must remain intact
  const rAfterStored = await store.readImageRequest(ref1, target);
  assert.equal(rAfterStored, r1);
  assert.equal(readRequestCalls, 2);

  // Rejected requests are never cached
  failNextRequest = true;
  const refFail = Object.freeze({
    attachmentId: 'sha256:' + 'b'.repeat(64),
    mediaType: 'image/png',
    width: 100,
    height: 100,
    bytes: 2,
    _expectedBytes: 2,
    _payload: [9, 8],
  });
  await assert.rejects(() => store.readImageRequest(refFail, target), /transient decode failure/);
  const rFailOk = await store.readImageRequest(refFail, target);
  assert.deepEqual([...rFailOk.data], [9, 8]);

  // Byte-budget LRU eviction: 32 MiB cap evicts least-recently-used entries, keeping recently touched ones
  const makeBigRef = (ch, size) => Object.freeze({
    attachmentId: 'sha256:' + ch.repeat(64),
    mediaType: 'image/jpeg',
    width: 1600,
    height: 900,
    bytes: size,
    _expectedBytes: size,
    _payload: new Uint8Array(size),
  });
  const bigStore = new LocalAttachmentStore({}, { dshHome: '/tmp/dsh-home-2' });
  const bigA = makeBigRef('1', 12 * 1024 * 1024);
  const bigB = makeBigRef('2', 12 * 1024 * 1024);
  const bigC = makeBigRef('3', 12 * 1024 * 1024);
  const oversized = makeBigRef('4', 33 * 1024 * 1024);
  readImageCalls = 0;
  await bigStore.readImageRequest(bigA, target); // cache: [A] (12 MiB)
  await bigStore.readImageRequest(bigB, target); // cache: [A, B] (24 MiB)
  await bigStore.readImageRequest(bigA, target); // touch A -> cache: [B, A] (24 MiB)
  assert.equal(readImageCalls, 2);
  assert.equal(bigStore.requestMemoryCacheBytes, 24 * 1024 * 1024);
  await bigStore.readImageRequest(bigC, target); // 36 > 32 MiB -> evicts B, cache: [A, C] (24 MiB)
  assert.equal(readImageCalls, 3);
  assert.equal(bigStore.requestMemoryCacheBytes, 24 * 1024 * 1024);
  // Oversized entry (> 32 MiB) skips caching without evicting existing entries or altering byte count
  await bigStore.readImageRequest(oversized, target);
  assert.equal(readImageCalls, 4);
  assert.equal(bigStore.requestMemoryCacheBytes, 24 * 1024 * 1024);
  await bigStore.readImageRequest(bigA, target); // A still cached!
  assert.equal(readImageCalls, 4);
  await bigStore.readImageRequest(bigB, target); // B was evicted -> re-read! (evicts C, cache: [A, B])
  assert.equal(readImageCalls, 5);
  assert.equal(bigStore.requestMemoryCacheBytes, 24 * 1024 * 1024);

  // Entry-count LRU eviction: 128-entry cap evicts oldest when 129th distinct entry is inserted
  const entryStore = new LocalAttachmentStore({}, { dshHome: '/tmp/dsh-home-3' });
  readImageCalls = 0;
  const smallRefs = [];
  for (let i = 0; i < 129; i++) {
    const r = Object.freeze({
      attachmentId: 'sha256:' + i.toString(16).padStart(64, '0'),
      mediaType: 'image/png',
      width: 10,
      height: 10,
      bytes: 1,
      _expectedBytes: 1,
      _payload: [i & 0xff],
    });
    smallRefs.push(r);
    await entryStore.readImageRequest(r, target);
  }
  assert.equal(readImageCalls, 129);
  assert.equal(entryStore.requestMemoryCache.size, 128);
  assert.equal(entryStore.requestMemoryCacheBytes, 128);
  await entryStore.readImageRequest(smallRefs[128], target); // newest hits
  assert.equal(readImageCalls, 129);
  await entryStore.readImageRequest(smallRefs[0], target); // oldest was evicted -> re-reads
  assert.equal(readImageCalls, 130);
});

function countingBufferProxy() {
  let fromCalls = 0;
  const proxy = new Proxy(Buffer, {
    get(target, prop, receiver) {
      if (prop === 'from') {
        return (...args) => {
          fromCalls++;
          return Buffer.from(...args);
        };
      }
      return Reflect.get(target, prop, receiver);
    },
  });
  return { proxy, getFromCalls: () => fromCalls };
}

test('dsh-llm-pi-ai userContent reuses WeakMap base64 encoding including non-zero byteOffset subarrays', () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js'), 'utf8');
  const contextRegion = extractRegion(src, '//#region lib/types/context.js');
  const { proxy: CountingBuffer, getFromCalls } = countingBufferProxy();
  const { userContent } = new Function(
    'Buffer',
    '__dshValidHistoryCache',
    '__dshPlainUserContentCache',
    'LlmError',
    'contentHasImage',
    'requestImageHandleText',
    'requestImageDimensions',
    'toPiAssistant',
    contextRegion + '\nreturn { userContent };',
  )(
    CountingBuffer,
    new WeakSet(),
    new WeakMap(),
    Error,
    () => false,
    () => '[img]',
    (w, h) => ({ width: w, height: h }),
    m => m,
  );

  // Subarray with non-zero byteOffset ensures Buffer.from(data.buffer, byteOffset, byteLength) slices accurately
  const backing = new Uint8Array([0xff, 0xee, 0x41, 0x42, 0x43, 0xdd]);
  const slice = backing.subarray(2, 5); // "ABC" -> "QUJD"
  const attachment = Object.freeze({ attachmentId: 'sha256:' + 'c'.repeat(64) });
  const version = { data: slice, mediaType: 'image/jpeg', bytes: 3, width: 1, height: 1 };
  const requestImages = new Map([[attachment.attachmentId, version]]);
  const blocks = Object.freeze([Object.freeze({ type: 'image', attachment })]);

  const c1 = userContent(blocks, requestImages, () => 'path');
  const c2 = userContent(blocks, requestImages, () => 'path');
  assert.equal(c1[1].data, 'QUJD');
  assert.equal(c2[1].data, 'QUJD');
  assert.equal(c1[1].data, Buffer.from(slice).toString('base64'));
  assert.equal(getFromCalls(), 1, 'second call with same Uint8Array must hit WeakMap cache');

  // Distinct Uint8Array instance encodes once more
  const slice2 = new Uint8Array([0x41, 0x42, 0x43]);
  const c3 = userContent(blocks, new Map([[attachment.attachmentId, { ...version, data: slice2 }]]), () => 'path');
  assert.equal(c3[1].data, 'QUJD');
  assert.equal(getFromCalls(), 2);
});

test('dsh-llm-deepseek serialize reuses WeakMap base64 encoding including non-zero byteOffset subarrays', () => {
  const src = readFileSync(fileOf('node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js'), 'utf8');
  const replayRegion = extractRegion(src, '//#region lib/types/replay.js');
  const serializeRegion = extractRegion(src, '//#region lib/types/serialize.js');
  class LlmError extends Error {
    constructor(msg, code) { super(msg); this.code = code; }
  }
  const { proxy: CountingBuffer, getFromCalls } = countingBufferProxy();
  const { serialize } = new Function(
    'Buffer', 'LlmError', 'requestImageHandleText',
    replayRegion + '\n' + serializeRegion + '\nreturn { serialize };',
  )(CountingBuffer, LlmError, () => '[img]');

  const backing = new Uint8Array([0x00, 0x44, 0x45, 0x46, 0x99]);
  const slice = backing.subarray(1, 4); // "DEF" -> "REVG"
  const attachment = Object.freeze({ attachmentId: 'sha256:' + 'd'.repeat(64) });
  const version = { data: slice, mediaType: 'image/webp', bytes: 3, width: 1, height: 1 };
  const images = new Map([[attachment.attachmentId, version]]);
  const userMsg = Object.freeze({
    role: 'user',
    content: Object.freeze([Object.freeze({ type: 'image', attachment })]),
  });
  const connection = { models: [{ id: 'deepseek-chat' }], defaults: {}, maxTokens: 4096 };

  const b1 = serialize({ model: 'deepseek-chat', system: 'sys' }, connection, [userMsg], images, () => 'path');
  const b2 = serialize({ model: 'deepseek-chat', system: 'sys' }, connection, [userMsg], images, () => 'path');
  assert.equal(b1.messages[0].content[1].source.data, 'REVG');
  assert.equal(b2.messages[0].content[1].source.data, 'REVG');
  assert.equal(b1.messages[0].content[1].source.data, Buffer.from(slice).toString('base64'));
  assert.equal(getFromCalls(), 1, 'second call with same Uint8Array must hit WeakMap cache');

  // Distinct Uint8Array instance encodes once more
  const slice2 = new Uint8Array([0x44, 0x45, 0x46]);
  const b3 = serialize({ model: 'deepseek-chat', system: 'sys' }, connection, [userMsg], new Map([[attachment.attachmentId, { ...version, data: slice2 }]]), () => 'path');
  assert.equal(b3.messages[0].content[1].source.data, 'REVG');
  assert.equal(getFromCalls(), 2);
});
