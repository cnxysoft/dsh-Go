// SafeMode and LastKnownGood publish the complete owner record before linking package.json.lock.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const { withFileLock } = await import(pathToFileURL(join(resolve(process.env.DSH_PREFIX),
  'node_modules/@deepseek-ai/dsh-atomic-write/lib/index.js')));

const DEAD_PID = 2147483647;
const HELPER_KINDS = [
  { name: 'SafeMode UUID', ownerName: () => `.dsh-helper-lock-${randomUUID()}.pid` },
  { name: 'LastKnownGood numeric', ownerName: () => `.dsh-lkg-lock-${randomBytes(8).readBigUInt64BE()}.pid` },
];

async function fixture(t) {
  const directory = await fs.mkdtemp(join(tmpdir(), 'atomic-helper-symlink-'));
  t.after(() => fs.rm(directory, { recursive: true, force: true }));
  const filename = join(directory, 'package.json');
  return { directory, filename, lock: `${filename}.lock` };
}

async function publishLink(t, paths, target) {
  try {
    await fs.symlink(target, paths.lock, 'file');
    return true;
  } catch (error) {
    if (error.code === 'EPERM' || error.code === 'EACCES') {
      t.skip(`symlink creation is unavailable: ${error.code}`);
      return false;
    }
    throw error;
  }
}

function deadPidIsUnused() {
  assert.throws(() => process.kill(DEAD_PID, 0), { code: 'ESRCH' });
}

async function helperOwner(t, paths, kind, record) {
  const name = kind.ownerName();
  const owner = join(paths.directory, name);
  await fs.writeFile(owner, record);
  if (!await publishLink(t, paths, name)) return undefined;
  return owner;
}

async function takeOver(filename) {
  let operations = 0;
  const result = await withFileLock(filename, () => { operations++; return 'acquired'; }, { waitMs: 0 });
  return { result, operations };
}

async function assertTimeout(filename) {
  await assert.rejects(takeOver(filename), error => error.code === 'FILE_LOCK_TIMEOUT');
}

for (const kind of HELPER_KINDS) {
  test(`${kind.name}: a dead helper owner's symlink is taken over`, async t => {
    deadPidIsUnused();
    const paths = await fixture(t);
    if (await helperOwner(t, paths, kind, `${DEAD_PID}\n`) === undefined) return;
    assert.deepEqual(await takeOver(paths.filename), { result: 'acquired', operations: 1 });
  });

  test(`${kind.name}: a fresh helper symlink waits for its live owner`, async t => {
    const paths = await fixture(t);
    if (await helperOwner(t, paths, kind, `${process.pid}\n`) === undefined) return;
    await assertTimeout(paths.filename);
  });

  test(`${kind.name}: an aged helper symlink still waits for its live owner`, async t => {
    const paths = await fixture(t);
    const owner = await helperOwner(t, paths, kind, `${process.pid}\n`);
    if (owner === undefined) return;
    const old = new Date(Date.now() - 61_000);
    await fs.utimes(owner, old, old);
    await fs.lutimes(paths.lock, old, old);
    assert.ok(Date.now() - (await fs.stat(owner)).mtimeMs > 60_000, 'the owner file must actually be old');
    await assertTimeout(paths.filename);
  });
}

test('an arbitrary same-directory symlink is not a writer lock', async t => {
  deadPidIsUnused();
  const paths = await fixture(t);
  const target = join(paths.directory, 'victim.pid');
  await fs.writeFile(target, `${DEAD_PID}\n`);
  if (!await publishLink(t, paths, basename(target))) return;
  await assertTimeout(paths.filename);
});

test('a helper-shaped symlink pointing outside the lock directory is not a writer lock', async t => {
  deadPidIsUnused();
  const paths = await fixture(t);
  const outside = await fs.mkdtemp(join(tmpdir(), 'atomic-helper-outside-'));
  t.after(() => fs.rm(outside, { recursive: true, force: true }));
  const name = HELPER_KINDS[0].ownerName();
  await fs.writeFile(join(outside, name), `${DEAD_PID}\n`);
  if (!await publishLink(t, paths, join('..', basename(outside), name))) return;
  await assertTimeout(paths.filename);
});

test('a helper-shaped symlink with no valid owner record is not taken over', async t => {
  const paths = await fixture(t);
  const owner = await helperOwner(t, paths, HELPER_KINDS[1], 'not a pid\n');
  if (owner === undefined) return;
  const old = new Date(Date.now() - 61_000);
  await fs.utimes(owner, old, old);
  await assertTimeout(paths.filename);
});

test('a helper-shaped symlink at a takeover claim path is not followed', async t => {
  deadPidIsUnused();
  const paths = await fixture(t);
  const record = `${DEAD_PID}\n`;
  const claim = `${paths.lock}.takeover-${createHash('sha256').update(record).digest('hex').slice(0, 16)}`;
  const owner = join(paths.directory, HELPER_KINDS[0].ownerName());
  await fs.writeFile(owner, record);
  await fs.writeFile(paths.lock, record, { flag: 'wx' });
  const old = new Date(Date.now() - 61_000);
  await fs.utimes(owner, old, old);
  if (!await publishLink(t, { lock: claim }, basename(owner))) return;
  await assertTimeout(paths.filename);
});
