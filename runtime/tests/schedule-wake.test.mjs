import test from "node:test";
import assert from "node:assert/strict";
import { createScheduleWake } from "../bridge/dsh-go-bridge/lib/schedule-wake.js";

function createHarness({ schedule, now = () => 1_700_000_000_000 } = {}) {
  const listeners = new Map();
  const ctx = {
    get(name) {
      return name === "schedule" ? schedule : undefined;
    },
    on(event, fn) {
      if (!listeners.has(event)) listeners.set(event, new Set());
      listeners.get(event).add(fn);
      return () => listeners.get(event)?.delete(fn);
    },
    emit(event, ...args) {
      for (const fn of listeners.get(event) ?? []) fn(...args);
    },
  };
  let lastResponse;
  const send = (_res, status, body) => {
    lastResponse = { status, body };
  };
  const readBody = async (req) => Buffer.from(req.body ?? "", "utf8");
  const route = createScheduleWake(ctx, { readBody, send, now });

  async function call(method, { path = "/dsh-go/v1/schedule/wake", remoteAddress = "127.0.0.1", body = "" } = {}) {
    lastResponse = undefined;
    const handled = await route.handle(
      { method, body, socket: { remoteAddress }, resume() {} },
      {},
      path,
    );
    return { handled, response: lastResponse };
  }

  return { ctx, route, call };
}

test("ignores non-matching routes and rejects non-loopback callers", async () => {
  const h = createHarness();
  assert.equal((await h.call("GET", { path: "/dsh-go/v1/other" })).handled, false);
  const remote = await h.call("GET", { remoteAddress: "192.168.1.9" });
  assert.equal(remote.handled, true);
  assert.equal(remote.response.status, 403);
  h.route.dispose();
});

test("computes earliest active nextWakeAtMs respecting deliveryFloorEnd and excluding inactive/executing tasks", async () => {
  const executing = new Set(["running-task"]);
  const tasks = [
    { status: "completed", record: { id: "done", scheduledAt: "2026-11-29T00:01:00.000Z" } },
    { status: "active", record: { id: "running-task", scheduledAt: "2026-11-29T00:02:00.000Z" } },
    { status: "active", record: { id: "floored", scheduledAt: "2026-11-29T00:03:00.000Z" } },
    { status: "active", record: { id: "later", scheduledAt: "2026-11-29T00:10:00.000Z" } },
  ];
  const floorMs = Date.parse("2026-11-29T00:05:00.000Z");
  const schedule = {
    runtime: {
      tasks: () => tasks,
      executing,
      deliveryFloorEnd: (task) => (task.record.id === "floored" ? floorMs : undefined),
      requestDrive() {},
    },
  };
  const h = createHarness({ schedule });
  const res = await h.call("GET");
  assert.equal(res.response.status, 200);
  assert.equal(res.response.body.supported, true);
  assert.equal(res.response.body.busy, true);
  assert.equal(res.response.body.activeSchedules, 1);
  assert.equal(res.response.body.nextWakeAtMs, floorMs);
  assert.equal(res.response.body.coalesceMissed, "latest_once");

  // Once executing clears, busy becomes false and the previously-executing task is now earliest.
  executing.clear();
  const idle = await h.call("GET");
  assert.equal(idle.response.body.busy, false);
  assert.equal(idle.response.body.activeSchedules, 0);
  assert.equal(idle.response.body.nextWakeAtMs, Date.parse("2026-11-29T00:02:00.000Z"));
  h.route.dispose();
});

test("tracks activeTurns across turn/start, turn/end, and agent/disposed", async () => {
  const h = createHarness({
    schedule: { runtime: { tasks: () => [], executing: new Set(), requestDrive() {} } },
  });
  h.ctx.emit("session/event", { id: "s1" }, { type: "turn/start" });
  h.ctx.emit("session/event", { id: "s2" }, { type: "turn/start" });
  let snap = (await h.call("GET")).response.body;
  assert.equal(snap.busy, true);
  assert.equal(snap.activeTurns, 2);

  h.ctx.emit("session/event", { id: "s1" }, { type: "turn/end" });
  snap = (await h.call("GET")).response.body;
  assert.equal(snap.busy, true);
  assert.equal(snap.activeTurns, 1);

  h.ctx.emit("agent/disposed", { agent: { id: "a2", session: { id: "s2" } } });
  snap = (await h.call("GET")).response.body;
  assert.equal(snap.busy, false);
  assert.equal(snap.activeTurns, 0);
  h.route.dispose();
});

test("POST triggers a single wall-clock drive, awaits completion, and reflects schedule/changed revisions", async () => {
  let drives = 0;
  let nextAt = "2026-11-29T00:01:00.000Z";
  const runtime = {
    tasks: () => [{ status: "active", record: { id: "t1", scheduledAt: nextAt } }],
    executing: new Set(),
    running: undefined,
    requestDrive() {
      drives += 1;
      runtime.running = Promise.resolve().then(() => {
        nextAt = "2026-11-29T01:01:00.000Z";
        runtime.running = undefined;
      });
    },
  };
  const h = createHarness({ schedule: { runtime } });

  const driven = await h.call("POST");
  assert.equal(driven.response.status, 200);
  assert.equal(drives, 1);
  assert.equal(driven.response.body.nextWakeAtMs, Date.parse("2026-11-29T01:01:00.000Z"));

  const noDrive = await h.call("POST", { body: JSON.stringify({ drive: false }) });
  assert.equal(noDrive.response.status, 200);
  assert.equal(drives, 1);

  h.ctx.emit("schedule/changed");
  h.ctx.emit("schedule/changed");
  const afterChange = await h.call("GET");
  assert.equal(afterChange.response.body.scheduleRevision, 2);

  const badBody = await h.call("POST", { body: '{"drive":"yes"}' });
  assert.equal(badBody.response.status, 400);
  h.route.dispose();
});

test("awaits schedule.initialized and degrades gracefully when schedule service is absent", async () => {
  const absent = createHarness();
  const resAbsent = await absent.call("POST");
  assert.equal(resAbsent.response.status, 200);
  assert.equal(resAbsent.response.body.supported, false);
  assert.equal(resAbsent.response.body.busy, false);
  assert.equal(resAbsent.response.body.nextWakeAtMs, null);
  absent.route.dispose();

  const lateSchedule = { runtime: undefined };
  lateSchedule.initialized = Promise.resolve().then(() => {
    lateSchedule.runtime = {
      tasks: () => [{ status: "active", record: { id: "late", scheduledAt: "2026-11-29T02:00:00.000Z" } }],
      executing: new Set(),
      requestDrive() {},
    };
  });
  const late = createHarness({ schedule: lateSchedule });
  const resLate = await late.call("GET");
  assert.equal(resLate.response.body.supported, true);
  assert.equal(resLate.response.body.nextWakeAtMs, Date.parse("2026-11-29T02:00:00.000Z"));
  late.route.dispose();
});

test("treats null/false runtime.running as idle and returns 503 on synchronous runtime faults", async () => {
  const idleNull = createHarness({
    schedule: { runtime: { tasks: () => [], executing: new Set(), running: null, requestDrive() {} } },
  });
  const snapNull = (await idleNull.call("GET")).response;
  assert.equal(snapNull.status, 200);
  assert.equal(snapNull.body.activeSchedules, 0);
  assert.equal(snapNull.body.busy, false);
  idleNull.route.dispose();

  const broken = createHarness({
    schedule: {
      runtime: {
        tasks() { throw new Error("storage closed"); },
        executing: new Set(),
        requestDrive() { throw new Error("drive crashed"); },
      },
    },
  });
  const getErr = (await broken.call("GET")).response;
  assert.equal(getErr.status, 503);
  assert.equal(getErr.body.error.code, "unavailable");
  const postErr = (await broken.call("POST")).response;
  assert.equal(postErr.status, 503);
  assert.equal(postErr.body.error.code, "unavailable");
  broken.route.dispose();
});
