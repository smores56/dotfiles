// Compact an idle session once its context reaches a percentage of the model's
// window. The built-in compaction still acts as a safety net near the limit.
//
// Trigger: each model call resets a timer; when the session has been quiet for
// idleMs, measure it and compact if usage >= percent. Subagents are ignored.

const DEFAULTS = {
  enabled: true,
  percent: 20,
  // Cold-cache resumes re-send the whole context at full price, so compact
  // earlier than the active-use threshold once the session has really stopped.
  idleMs: 10 * 60_000,
}

const LOG = "[idle-compact]"

export default {
  id: "idle-compact",
  async setup(ctx) {
    const opts = { ...DEFAULTS, ...(ctx.options ?? {}) }
    const timers = new Map()
    const active = new Map() // sessionID -> timestamp of compaction start
    const models = new Map()
    let modelsAt = 0

    const log = (...args) => console.log(LOG, ...args)

    const cancel = (sessionID) => {
      const timer = timers.get(sessionID)
      if (timer) clearTimeout(timer)
      timers.delete(sessionID)
    }

    async function loadModels(force = false) {
      if (!force && models.size > 0 && Date.now() - modelsAt < 60_000) return
      const result = await ctx.model.list()
      models.clear()
      for (const model of result.data) {
        models.set(`${model.providerID}/${model.id}`, model)
      }
      modelsAt = Date.now()
    }

    // Latest provider-reported usage. This is the context that the next request
    // would send: prompt tokens plus the previous response's output/reasoning.
    function measuredContext(messages) {
      for (let index = messages.length - 1; index >= 0; index -= 1) {
        const message = messages[index]
        if (message.type !== "assistant" || !message.tokens) continue
        const tokens = message.tokens
        const cache = tokens.cache ?? {}
        const total =
          (tokens.input ?? 0) +
          (cache.read ?? 0) +
          (cache.write ?? 0) +
          (tokens.output ?? 0) +
          (tokens.reasoning ?? 0)
        if (total > 0) return { total, model: message.model }
      }
      return undefined
    }

    function windowOf(model) {
      const limit = model?.limit
      if (!limit) return undefined
      const values = [limit.input, limit.context].filter(
        (value) => typeof value === "number" && value > 0,
      )
      return values.length > 0 ? Math.min(...values) : undefined
    }

    async function check(sessionID) {
      if (!opts.enabled) return

      const startedAt = active.get(sessionID)
      if (startedAt && Date.now() - startedAt < 10 * 60_000) return
      active.delete(sessionID)

      const now = Date.now()

      const session = await ctx.session.get({ sessionID })
      if (session.parentID) return

      await loadModels()
      const messages = await ctx.session.context({ sessionID })
      const measured = measuredContext(messages)
      if (!measured) return

      const ref = measured.model ?? session.model
      const model = ref ? models.get(`${ref.providerID}/${ref.id}`) : undefined
      const window = windowOf(model)
      if (!window) return

      const percent = (measured.total / window) * 100
      if (percent < opts.percent) return

      log(
        `compacting ${sessionID}: ${measured.total} / ${window} tokens ` +
          `(${percent.toFixed(1)}% >= ${opts.percent}%)`,
      )

      active.set(sessionID, now)
      try {
        // Queue delivery lets an already-waiting prompt go first.
        await ctx.session.compact({ sessionID, delivery: "queue" })
      } catch (error) {
        active.delete(sessionID)
        log("compaction request failed:", error)
      }
    }

    function schedule(sessionID) {
      cancel(sessionID)
      timers.set(
        sessionID,
        setTimeout(() => {
          timers.delete(sessionID)
          check(sessionID).catch((error) => log("check failed:", error))
        }, opts.idleMs),
      )
    }

    // Every model call resets the timer. When the agent stops making calls for
    // idleMs, the session is idle and the check runs.
    let hook
    if (opts.enabled) {
      hook = await ctx.session.hook("context", (event) => schedule(event.sessionID))
    }

    const controller = new AbortController()
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({
          types: [
            "session.compaction.started",
            "session.compaction.ended",
            "session.compaction.failed",
            "session.deleted",
          ],
          signal: controller.signal,
        })) {
          switch (event.type) {
            case "session.compaction.started":
              active.set(event.data.sessionID, Date.now())
              break
            case "session.compaction.ended":
            case "session.compaction.failed":
              active.delete(event.data.sessionID)
              break
            case "session.deleted":
              cancel(event.data.sessionID)
              active.delete(event.data.sessionID)
              break
          }
        }
      } catch (error) {
        if (!controller.signal.aborted) log("event stream stopped:", error)
      }
    })()

    log(
      `loaded — compact at ${opts.percent}% of the model window ` +
        `after ${opts.idleMs}ms idle`,
    )

    return () => {
      controller.abort()
      void hook?.dispose()
      for (const timer of timers.values()) clearTimeout(timer)
      timers.clear()
    }
  },
}
