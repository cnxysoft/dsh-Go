// Loopback schedule-wake coordination for mobile hosts that release WakeLocks while idle.
//
//   GET  /dsh-go/v1/schedule/wake   inspect active turns, running schedules, and nextWakeAtMs
//   POST /dsh-go/v1/schedule/wake   trigger one wall-clock schedule drive (default {drive: true})
//                                   and return the updated snapshot
//
// Missed recurring occurrences are coalesced to at most one latest delivery by dsh-schedule's
// ScheduleRuntime.drive() (resolveRecurringOccurrence); this route triggers at most one pass.
const ROOT = "/dsh-go/v1/schedule/wake";
const LOOPBACK = new Set(["127.0.0.1", "::1", "::ffff:127.0.0.1"]);
const MAX_BODY = 1024;

export function createScheduleWake(ctx, { readBody, send, now = Date.now }) {
  const activeSessions = new Set();
  let scheduleRevision = 0;

  const offSession = ctx.on("session/event", (session, event) => {
    const id = session?.id;
    if (typeof id !== "string" || id === "") return;
    if (event?.type === "turn/start") activeSessions.add(id);
    else if (event?.type === "turn/end") activeSessions.delete(id);
  });
  const offDisposed = ctx.on("agent/disposed", ({ agent } = {}) => {
    if (typeof agent?.id === "string") activeSessions.delete(agent.id);
    if (typeof agent?.session?.id === "string") activeSessions.delete(agent.session.id);
  });
  const offScheduleChanged = ctx.on("schedule/changed", () => {
    scheduleRevision += 1;
  });

  async function resolveScheduleRuntime() {
    const schedule = ctx.get("schedule");
    if (!schedule) return undefined;
    if (schedule.runtime === undefined && schedule.initialized && typeof schedule.initialized.then === "function") {
      await schedule.initialized.catch(() => undefined);
    }
    return schedule.runtime;
  }

  function computeNextWakeAtMs(runtime) {
    if (!runtime || typeof runtime.tasks !== "function") return null;
    let earliest = null;
    for (const task of runtime.tasks() ?? []) {
      if (task?.status !== "active") continue;
      const id = task.record?.id;
      if (id !== undefined && runtime.executing?.has?.(id)) continue;
      const scheduledMs = Date.parse(task.record?.scheduledAt);
      if (!Number.isFinite(scheduledMs)) continue;
      const floorMs = typeof runtime.deliveryFloorEnd === "function" ? runtime.deliveryFloorEnd(task) : undefined;
      const target = typeof floorMs === "number" && Number.isFinite(floorMs) ? Math.max(scheduledMs, floorMs) : scheduledMs;
      if (earliest === null || target < earliest) earliest = target;
    }
    return earliest;
  }

  async function snapshot() {
    const runtime = await resolveScheduleRuntime();
    const activeTurns = activeSessions.size;
    const activeSchedules =
      (runtime?.executing?.size ?? 0) +
      (runtime?.running != null && typeof runtime.running.then === "function" ? 1 : 0);
    return {
      v: 1,
      supported: runtime !== undefined,
      nowMs: now(),
      busy: activeTurns > 0 || activeSchedules > 0,
      activeTurns,
      activeSchedules,
      nextWakeAtMs: computeNextWakeAtMs(runtime),
      scheduleRevision,
      coalesceMissed: "latest_once",
    };
  }

  async function driveOnce() {
    const runtime = await resolveScheduleRuntime();
    if (!runtime || typeof runtime.requestDrive !== "function") return;
    runtime.requestDrive();
    if (runtime.running && typeof runtime.running.then === "function") {
      await runtime.running.catch(() => undefined);
    }
  }

  return {
    dispose() {
      if (typeof offSession === "function") offSession();
      if (typeof offDisposed === "function") offDisposed();
      if (typeof offScheduleChanged === "function") offScheduleChanged();
      activeSessions.clear();
    },
    async handle(req, res, path) {
      if (path !== ROOT) return false;
      if (!LOOPBACK.has(req.socket?.remoteAddress)) {
        req.resume?.();
        send(res, 403, { error: { code: "forbidden", message: "Loopback requests only." } });
        return true;
      }
      if (req.method === "GET" || req.method === "HEAD") {
        try {
          const body = await snapshot();
          send(res, 200, req.method === "HEAD" ? undefined : body);
        } catch (error) {
          ctx.logger?.warn?.("schedule-wake snapshot failed: %s", error?.message ?? String(error));
          send(res, 503, { error: { code: "unavailable", message: "Schedule runtime is unavailable." } });
        }
        return true;
      }
      if (req.method !== "POST") {
        req.resume?.();
        send(res, 405, { error: { code: "method-not-allowed", message: "Use GET or POST." } });
        return true;
      }
      let drive = true;
      try {
        const raw = (await readBody(req, MAX_BODY)).toString("utf8").trim();
        if (raw.length > 0) {
          const parsed = JSON.parse(raw);
          if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
            throw new Error("Expected a JSON object.");
          }
          if (Object.hasOwn(parsed, "drive")) {
            if (typeof parsed.drive !== "boolean") throw new Error("drive must be boolean.");
            drive = parsed.drive;
          }
        }
      } catch (error) {
        send(res, error?.status === 413 ? 413 : 400, {
          error: { code: error?.status === 413 ? "too-large" : "bad-request", message: error?.message ?? "Invalid body." },
        });
        return true;
      }
      try {
        if (drive) await driveOnce();
        send(res, 200, await snapshot());
      } catch (error) {
        ctx.logger?.warn?.("schedule-wake drive failed: %s", error?.message ?? String(error));
        send(res, 503, { error: { code: "unavailable", message: "Schedule runtime is unavailable." } });
      }
      return true;
    },
  };
}
