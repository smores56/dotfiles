import { Plugin } from "@opencode/plugin"
import { EnsembleRpc } from "./rpc"

const DASHBOARD_URL = process.env.ENSEMBLE_DASHBOARD_URL ?? "http://127.0.0.1:4747"

// The desktop GUI opens the real dashboard in its browser pane. The mobile GUI
// cannot reach loopback, so it reads the same versioned state through this RPC.
export default Plugin.define({
  id: "ensemble.view",
  async setup(ctx) {
    await ctx.rpc.register(EnsembleRpc, {
      state: async (_input, context) => {
        const response = await fetch(`${DASHBOARD_URL}/api/state`, { signal: context.signal })
        if (!response.ok) throw new Error(`Ensemble dashboard returned ${response.status}`)
        return (await response.json()) as Record<string, unknown>
      },
    })
  },
})
