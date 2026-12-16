import type { AgentInfo, EngineInterface, Register } from 'claude-code'

// The status line command only ever sees the main session, so this mod shows the rest:
// each subagent's model in the agent list, the viewed agent's model and context above
// the prompt, and Codex jobs (through the codex plugin or a `codex exec` from Bash) with the model they run.

type CodexJob = { id: string; startedAt: string; threadId?: string; title?: string; model: string; tokens: number }

const REFRESH_MS = 5000

/** claude-opus-5-5[1m] -> "opus 5.5", gpt-6-astra -> "astra", gpt-6.1-sol -> "sol" */
export function shortModel(id?: string): string {
  if (!id) return '?'
  const m = id.replace(/\[.*\]$/, '')
  const claude = m.match(/^claude-([a-z]+)-(\d+)-(\d+)/)
  if (claude) return `${claude[1]} ${claude[2]}.${claude[3]}`
  return m.match(/^gpt-[\d.]+-([a-z]+)/)?.[1] ?? m
}

export function tokens(n: number): string {
  if (n >= 1e6) return `${Math.round(n / 1e5) / 10}M`
  if (n >= 1e3) return `${Math.round(n / 100) / 10}k`
  return String(n)
}

export function elapsed(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000))
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60)
  return h ? `${h}h${m}m` : m ? `${m}m${s % 60}s` : `${s}s`
}

/** The running Codex job a codex:* subagent drives: the first one started after it. */
export function jobFor(agent: { startTime: number }, jobs: CodexJob[]): CodexJob | undefined {
  return jobs
    .filter(j => Date.parse(j.startedAt) >= agent.startTime - 2000)
    .sort((a, b) => Date.parse(a.startedAt) - Date.parse(b.startedAt))[0]
}

type AgentCall = { description?: string; subagent_type?: string; model?: string }

/** The agent an Agent call started: by the agentId in its result, else by its description. */
export function agentFor(input: unknown, output: unknown, agents: AgentInfo[]): AgentInfo | undefined {
  const id = JSON.stringify(output ?? '').match(/agentId["\\:\s]+([A-Za-z0-9_-]+)/)?.[1]
  const desc = (input as AgentCall | undefined)?.description
  return agents.find(a => a.id === id) ?? agents.filter(a => a.description === desc).sort((x, y) => y.startTime - x.startTime)[0]
}

/** "model opus 5.5", "codex astra", or the model the call asked for once the agent is gone. */
export function modelLine(a: AgentInfo | undefined, input: unknown): string {
  const call = (input as AgentCall | undefined) ?? {}
  const type = a?.type ?? call.subagent_type ?? ''
  if (type.startsWith('codex')) {
    const job = a ? jobFor(a, jobs) : undefined
    return `codex ${job ? shortModel(job.model) : ''}`.trim()
  }
  if (a?.model) return `model ${shortModel(a.model)}`
  return call.model ? `model ${call.model}` : ''
}

let jobs: CodexJob[] = [] // module cache, rebuilt each tick (a reload starts it over)
let debug = '' // with AGENT_MODELS_DEBUG=1, what the last refresh saw, drawn above the prompt

/** Thread ids of `codex exec` runs under this Claude session (e.g. /pre-pr's Astra), found
 * by walking the process tree from the session's PID to codex processes and their open rollout. */
export async function execThreads($: EngineInterface, home: string, sid: string): Promise<string[]> {
  const root = `${home}/.claude/sessions`
  const owners = new Map<number, string>() // Claude PID -> session id
  for (const f of await $.fs.list(root)) {
    if (!/^\d+\.json$/.test(f.name)) continue
    try {
      const s = JSON.parse(await $.fs.read(`${root}/${f.name}`))
      if (Number.isInteger(s.pid) && typeof s.sessionId === 'string') owners.set(s.pid, s.sessionId)
    } catch {} // a session can exit while its record is read
  }
  if (![...owners.values()].includes(sid)) return []
  const ps = await $.process.run(['ps', '-axo', 'pid=,ppid=,comm='], { timeoutMs: 3000 })
  const parents = new Map<number, number>()
  const codex: number[] = []
  for (const line of ps.stdout.trim().split('\n')) {
    const [pid, ppid, ...comm] = line.trim().split(/\s+/)
    parents.set(Number(pid), Number(ppid))
    if (/(^|\/)codex$/.test(comm.join(' '))) codex.push(Number(pid))
  }
  const mine = codex.filter(pid => {
    let p = pid
    while (parents.has(p) && !owners.has(p)) p = parents.get(p)! // nearest Claude session wins
    return owners.get(p) === sid
  })
  if (!mine.length) return []
  const files = await $.process.run(['lsof', '-nP', '-a', '-p', mine.join(','), '-Fn'], { timeoutMs: 3000 })
  return [...new Set([...files.stdout.matchAll(/\/\.codex\/sessions\/[^\n]*-([0-9a-f-]{36})\.jsonl/g)].map(m => m[1]))]
}

let labeled = -1 // the codex_jobs count last put on the herdr terminal

/** herdr-app's sidebar shows this terminal as working while codex_jobs > 0 (dev-setup agents-folded mod):
 * a Codex job outlives the subagent that started it, and Claude reports idle meanwhile. */
async function labelJobs($: EngineInterface, home: string) {
  const term = await $.env.get('HC_TERMINAL_ID')
  if (!term || jobs.length === labeled) return
  const r = await $.process.run([`${home}/.local/bin/hc`, 'label', term, `codex_jobs=${jobs.length || ''}`], { timeoutMs: 3000 }).catch(() => null)
  if (r?.exitCode === 0) labeled = jobs.length
}

async function refresh($: EngineInterface) {
  let err = ''
  const home = await $.env.get('HOME')
  const sid = await $.session.id()
  const root = `${home}/.claude/plugins/data/codex-openai-codex/state`
  const running: Omit<CodexJob, 'model' | 'tokens'>[] = []
  const dirs = await $.fs.list(root).catch((e: unknown) => { err = `list failed: ${e}`; return [] })
  for (const dir of dirs) {
    if (dir.kind !== 'dir') continue
    const text = await $.fs.read(`${root}/${dir.name}/state.json`).catch(() => '')
    if (typeof text !== 'string' || !text) continue
    try {
      for (const j of JSON.parse(text).jobs ?? []) {
        if (j.sessionId === sid && (j.status === 'running' || j.status === 'queued')) running.push(j)
      }
    } catch {} // the companion writes state.json in place; a torn read waits for the next tick
  }
  // Codex's own thread table has the model a job really ran on and its tokens.
  const threads = new Map<string, { model: string; tokens: number }>()
  const execIds = await execThreads($, home, sid).catch((e: unknown) => { err = `exec discovery failed: ${e}`; return [] as string[] })
  const ids = [...new Set([...running.map(j => j.threadId), ...execIds])].filter((t): t is string => !!t && /^[0-9a-f-]+$/.test(t))
  if (ids.length) {
    const sql = `select id, model, tokens_used, source, created_at from threads where id in (${ids.map(i => `'${i}'`).join(',')})`
    const out = await $.process.run(['sqlite3', '-readonly', `${home}/.codex/state_5.sqlite`, sql], { timeoutMs: 3000 })
      .catch((e: unknown) => { err = `sqlite3 failed: ${e}`; return null })
    for (const line of out?.stdout.split('\n') ?? []) {
      const [id, model, used, source, created] = line.split('|')
      if (id) threads.set(id, { model: model ?? 'codex', tokens: Number(used) || 0 })
      // exec only: the same process also holds Codex's internal auto-review rollout open
      if (id && source === 'exec' && execIds.includes(id) && !running.some(j => j.threadId === id))
        running.push({ id, threadId: id, title: 'codex exec', startedAt: new Date(Number(created) * 1000).toISOString() })
    }
  }
  const next = running.map(j => ({ ...j, model: threads.get(j.threadId ?? '')?.model ?? 'codex', tokens: threads.get(j.threadId ?? '')?.tokens ?? 0 }))
  jobs = next
  await labelJobs($, home)
  if (await $.env.get('AGENT_MODELS_DEBUG')) debug = `sid ${sid.slice(0, 8)} · ${dirs.length} dirs · ${running.length} running · ${threads.size} threads${err ? ' · ' + err : ''}`
  // Redraw each tick: elapsed times, tokens and the viewed agent's context move.
  $.ui.invalidate('ui.render')
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await refresh($).catch((err: unknown) => { debug = `refresh failed: ${err}` })
    $.clock.every(REFRESH_MS, () => { refresh($).catch((err: unknown) => { debug = `refresh failed: ${err}` }) })
    return next(e)
  })

  // Agent list: put the model in front of every subagent's words.
  on('ui.render', { component: 'AgentRow' }, ($, e, next) => {
    const p = e.props
    const job = p.type.startsWith('codex') ? jobFor(p, jobs) : undefined
    const tag = p.type.startsWith('codex') ? `codex ${job ? shortModel(job.model) : ''}`.trim() : shortModel(p.model)
    return next({ ...e, props: { ...p, label: `[${tag}] ${p.label}` } })
  })

  // Agent call rows in the chat: a dim line with the model the subagent runs on.
  on('ui.render', { component: 'ToolUse' }, async ($, e, next) => {
    const p = e.props
    if (p.tool !== 'Agent') return next(e)
    const a = agentFor(p.input, p.output, await $.agent.list())
    const line = modelLine(a, p.input)
    if (!line) return next(e)
    const { Box, Text } = $.ui.resolve(e)
    return (
      <Box flexDirection="column">
        {await next(e)}
        <Text dimColor>{`  ⎿  ${line}`}</Text>
      </Box>
    )
  })

  // Above the prompt: the viewed subagent, and Codex jobs of this session.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const rows: string[] = []
    const viewed = e.props.view?.agentId
    if (viewed) {
      const a: AgentInfo | undefined = (await $.agent.list()).find(x => x.id === viewed)
      if (a) {
        const ctx = a.contextWindowSize ? ` · ctx ${Math.round((a.tokenCount / a.contextWindowSize) * 100)}% (${tokens(a.tokenCount)}/${tokens(a.contextWindowSize)})` : ''
        const eff = a.effort !== undefined ? ` · eff ${a.effort}` : ''
        rows.push(`▸ viewing ${a.name ?? a.type} · ${shortModel(a.model)}${eff}${ctx} · ${elapsed(Date.now() - a.startTime)}`)
      }
    }
    const now = Date.now()
    for (const j of jobs) {
      rows.push(`◆ codex ${shortModel(j.model)} · ${tokens(j.tokens)} tokens · ${elapsed(now - Date.parse(j.startedAt))} · ${j.title ?? j.id}`)
    }
    if (debug) rows.push(`agent-models: ${debug}`)
    if (!rows.length) return next(e)
    const { Box, Text } = $.ui.resolve(e)
    return (
      <Box flexDirection="column">
        {rows.map((r, i) => <Text key={String(i)} dimColor>{r}</Text>)}
      </Box>
    )
  })
}
