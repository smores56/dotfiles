import { Browser } from "@opencode/plugin/gui/browser"
import {
  Command,
  MenuItem,
  Panel,
  Plugin,
  Slot,
  TitlebarItem,
  type Command as CommandSpec,
  type MenuItem as MenuItemSpec,
  type PanelTab,
  type Slot as SlotSpec,
  type TitlebarItem as TitlebarItemSpec,
} from "@opencode/plugin/gui"
import { For, Show, createSignal, onCleanup, onMount } from "solid-js"
import { EnsembleRpc, type EnsembleState, type EnsembleTask, type EnsembleTeam } from "./rpc"

const DEFAULT_DASHBOARD = "http://127.0.0.1:4747"

function dashboardURL(serverURL: string | undefined, override: string | undefined) {
  if (override) return override
  if (serverURL) {
    try {
      const url = new URL(serverURL)
      url.protocol = "http:"
      url.port = "4747"
      url.pathname = "/"
      url.search = ""
      url.hash = ""
      return url.toString().replace(/\/$/, "")
    } catch {}
  }
  return DEFAULT_DASHBOARD
}

function currentTask(team: EnsembleTeam, name: string): EnsembleTask | undefined {
  return (team.tasks ?? []).find((task) => task.assignee === name && task.status !== "done")
}

function statusColor(status: string) {
  switch (status) {
    case "busy":
    case "working":
      return "#74c7ec"
    case "error":
    case "blocked":
      return "#f38ba8"
    case "done":
    case "complete":
      return "#a6e3a1"
    case "idle":
      return "#a6adc8"
    default:
      return "#f9e2af"
  }
}

function ago(ms?: number) {
  if (!ms) return ""
  const seconds = Math.max(0, Math.round((Date.now() - ms) / 1000))
  if (seconds < 60) return `${seconds}s ago`
  if (seconds < 3600) return `${Math.round(seconds / 60)}m ago`
  return `${Math.round(seconds / 3600)}h ago`
}

const chip = (text: string, color: string) => (
  <span
    style={{
      display: "inline-flex",
      "align-items": "center",
      gap: "4px",
      padding: "1px 6px",
      "border-radius": "999px",
      border: `1px solid ${color}`,
      color,
      "font-size": "11px",
      "white-space": "nowrap",
    }}
  >
    {text}
  </span>
)

export default Plugin.define({
  i18n: {
    en: {
      "command.open": "Open Ensemble dashboard",
      "panel.title": "Ensemble",
      "panel.hint": "Live team state from the Ensemble dashboard.",
      "panel.open": "Open dashboard in the side panel",
      "panel.refresh": "Refresh",
      "panel.empty": "No active Ensemble teams. Ask the lead to create one.",
      "panel.error": "Could not read the Ensemble dashboard.",
      "panel.tasks": "Tasks",
      "panel.messages": "Messages",
      "panel.members": "Agents",
    },
  },
  setup(ctx) {
    const isDesktop = ctx.app.platform === "desktop"
    const browser = isDesktop ? ctx.use(Browser) : undefined
    const override = typeof ctx.options.dashboardURL === "string" ? ctx.options.dashboardURL : undefined

    const openBrowser = () => {
      const session = ctx.sessions.current()
      const url = dashboardURL(session?.server.url, override)
      const live = browser?.()
      if (session && live?.status === "active" && live.value.canOpen(session, url)) {
        live.value.open(session, url)
      } else {
        ctx.system.openExternal(url)
      }
    }

    const openPanel = () => {
      const session = ctx.sessions.current()
      if (session) ctx.layout.open(`${ctx.id}:ensemble`, session)
      else ctx.system.openExternal(dashboardURL(undefined, override))
    }

    const tab: PanelTab = {
      id: "ensemble",
      get title() {
        return ctx.t("panel.title")
      },
      closable: "compact",
    }

    const EnsemblePanel = () => {
      const [state, setState] = createSignal<EnsembleState>()
      const [error, setError] = createSignal<string>()
      const [updated, setUpdated] = createSignal<number>()

      const load = async () => {
        try {
          const next = (await ctx.client.rpc(EnsembleRpc).state({})) as EnsembleState
          setState(next)
          setError(undefined)
          setUpdated(Date.now())
        } catch (err) {
          setError(err instanceof Error ? err.message : String(err))
        }
      }

      onMount(() => {
        void load()
        const timer = setInterval(() => void load(), 2500)
        onCleanup(() => clearInterval(timer))
      })

      const teams = () => (state()?.teams ?? []).filter((team) => team.status !== "archived")

      return (
        <div
          style={{
            display: "flex",
            "flex-direction": "column",
            gap: "10px",
            height: "100%",
            overflow: "auto",
            padding: "12px",
            "font-size": "13px",
            "line-height": "1.35",
          }}
        >
          <header
            style={{
              display: "flex",
              "align-items": "center",
              gap: "8px",
              "justify-content": "space-between",
              "flex-wrap": "wrap",
            }}
          >
            <strong style={{ "font-size": "15px" }}>{ctx.t("panel.title")}</strong>
            <span style={{ opacity: 0.55, "font-size": "11px" }}>
              {updated() ? ago(updated()) : ctx.t("panel.hint")}
            </span>
            <button
              type="button"
              onClick={() => void load()}
              style={{
                padding: "2px 8px",
                "border-radius": "6px",
                border: "1px solid currentColor",
                background: "transparent",
                color: "inherit",
                cursor: "pointer",
                "font-size": "11px",
              }}
            >
              {ctx.t("panel.refresh")}
            </button>
          </header>

          <Show when={error()}>
            <div style={{ color: "#f38ba8", "font-size": "12px" }}>
              {ctx.t("panel.error")} {error()}
            </div>
          </Show>

          <Show when={teams().length === 0}>
            <div style={{ opacity: 0.6, padding: "16px 0" }}>{ctx.t("panel.empty")}</div>
          </Show>

          <For each={teams()}>
            {(team) => (
              <section
                style={{
                  display: "flex",
                  "flex-direction": "column",
                  gap: "8px",
                  padding: "10px",
                  "border-radius": "10px",
                  border: "1px solid rgba(128,128,128,0.25)",
                }}
              >
                <div style={{ display: "flex", "align-items": "center", gap: "8px", "flex-wrap": "wrap" }}>
                  <strong style={{ "font-family": "ui-monospace, SFMono-Regular, Menlo, monospace" }}>{team.name}</strong>
                  {chip(team.status, statusColor(team.status))}
                  <span style={{ opacity: 0.55, "font-size": "11px" }}>
                    lead {team.leadAgent || "?"} · {team.members?.length ?? 0} agents · {team.tasks?.length ?? 0} tasks
                  </span>
                </div>

                <div style={{ display: "grid", gap: "4px" }}>
                  <div style={{ opacity: 0.55, "font-size": "11px", "text-transform": "uppercase" }}>
                    {ctx.t("panel.members")}
                  </div>
                  <For each={team.members ?? []}>
                    {(member) => (
                      <div
                        style={{
                          display: "flex",
                          gap: "8px",
                          "align-items": "baseline",
                          "min-width": "0",
                        }}
                      >
                        <span style={{ color: statusColor(member.status), "flex": "0 0 7px" }}>●</span>
                        <strong style={{ "white-space": "nowrap" }}>{member.name}</strong>
                        <span style={{ opacity: 0.55, "font-size": "11px", "white-space": "nowrap" }}>
                          {member.agent} · {member.status}
                        </span>
                        <span
                          style={{
                            opacity: 0.75,
                            overflow: "hidden",
                            "text-overflow": "ellipsis",
                            "white-space": "nowrap",
                          }}
                        >
                          {currentTask(team, member.name)?.content ?? ""}
                        </span>
                      </div>
                    )}
                  </For>
                </div>

                <div style={{ display: "grid", gap: "3px" }}>
                  <div style={{ opacity: 0.55, "font-size": "11px", "text-transform": "uppercase" }}>
                    {ctx.t("panel.tasks")}
                  </div>
                  <For each={(team.tasks ?? []).slice(0, 8)}>
                    {(task) => (
                      <div style={{ display: "flex", gap: "8px", "align-items": "baseline", "min-width": "0" }}>
                        <span style={{ color: statusColor(task.status), "flex": "0 0 60px", "font-size": "11px" }}>
                          {task.status}
                        </span>
                        <span
                          style={{
                            overflow: "hidden",
                            "text-overflow": "ellipsis",
                            "white-space": "nowrap",
                            flex: "1",
                          }}
                        >
                          {task.content}
                        </span>
                        <span style={{ opacity: 0.5, "font-size": "11px", "white-space": "nowrap" }}>
                          {task.assignee ?? "unassigned"}
                        </span>
                      </div>
                    )}
                  </For>
                </div>

                <Show when={(team.messages ?? []).length > 0}>
                  <div style={{ display: "grid", gap: "3px" }}>
                    <div style={{ opacity: 0.55, "font-size": "11px", "text-transform": "uppercase" }}>
                      {ctx.t("panel.messages")}
                    </div>
                    <For each={(team.messages ?? []).slice(0, 4)}>
                      {(message) => (
                        <div style={{ display: "flex", gap: "6px", "min-width": "0" }}>
                          <span style={{ opacity: 0.7, "white-space": "nowrap", "font-size": "11px" }}>
                            {message.fromName} → {message.toName ?? "all"}
                          </span>
                          <span
                            style={{
                              opacity: 0.8,
                              overflow: "hidden",
                              "text-overflow": "ellipsis",
                              "white-space": "nowrap",
                            }}
                          >
                            {message.content}
                          </span>
                        </div>
                      )}
                    </For>
                  </div>
                </Show>
              </section>
            )}
          </For>
        </div>
      )
    }

    ctx.add(Command, (): CommandSpec => ({
      id: "open",
      title: ctx.t("command.open"),
      description: ctx.t("panel.hint"),
      section: "session",
      slash: { name: "ensemble" },
      run: isDesktop ? openBrowser : openPanel,
    }))

    ctx.add(MenuItem, (): MenuItemSpec => ({
      menu: "session.panel",
      id: "ensemble",
      title: ctx.t("panel.title"),
      icon: "globe",
      run: isDesktop ? openBrowser : openPanel,
    }))

    if (isDesktop) {
      ctx.add(TitlebarItem, (): TitlebarItemSpec => ({
        id: "ensemble",
        label: ctx.t("panel.title"),
        title: ctx.t("command.open"),
        icon: "globe",
        run: openBrowser,
      }))

      ctx.add(Slot, (): SlotSpec => ({
        at: "session.header",
        order: 10,
        render: () => (
          <ctx.ui.Button icon="globe" onClick={openBrowser}>
            {ctx.t("panel.title")}
          </ctx.ui.Button>
        ),
      }))
    }

    if (!isDesktop) {
      ctx.add(Panel, {
        id: "ensemble",
        region: "side",
        mobile: {
          get title() {
            return ctx.t("panel.title")
          },
          order: 45,
          kind: "tab",
          icon: "globe",
          cached: true,
        },
        list: (input) => (input.open.includes("ensemble") ? [tab] : []),
        render: () => <EnsemblePanel />,
      })
    }
  },
})
