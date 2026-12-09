import { Rpc } from "@opencode/plugin/rpc"

export interface EnsembleMember {
  name: string
  agent: string
  status: string
  executionStatus?: string | null
  sessionId?: string | null
  worktreeBranch?: string | null
  prompt?: string | null
  model?: string | null
  planApproval?: boolean | number | null
  timeCreated?: number
  timeUpdated?: number
  isRetrying?: boolean
  retryMessage?: string | null
}

export interface EnsembleTask {
  id: string
  content: string
  status: string
  priority: string
  assignee?: string | null
  dependsOn?: string[]
  timeCreated?: number
  timeUpdated?: number
}

export interface EnsembleMessage {
  id: string
  fromName: string
  toName?: string | null
  content: string
  delivered: boolean
  read: boolean
  timeCreated: number
}

export interface EnsembleTeam {
  id: string
  name: string
  projectId: string
  leadSessionId: string
  status: string
  leadAgent: string
  timeCreated: number
  timeUpdated: number
  members: EnsembleMember[]
  tasks: EnsembleTask[]
  messages: EnsembleMessage[]
}

export interface EnsembleState {
  version: number
  projects: unknown[]
  teams: EnsembleTeam[]
}

// The RPC id is also the plugin id: the mobile host only lets a plugin call RPC
// ids whose words all appear in its id or source.
export const EnsembleRpc = Rpc.define({
  id: "ensemble.view",
  methods: {
    state: {
      input: { type: "object", additionalProperties: false },
      output: { type: "object", additionalProperties: true },
    },
  },
  events: {},
})
