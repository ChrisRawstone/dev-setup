import type { Register, UiPressArgument } from 'claude-code'

// Pretty names for the header; anything else shows as written.
const NAMES: Record<string, string> = {
  py: 'Python', python: 'Python', ts: 'TypeScript', typescript: 'TypeScript', tsx: 'TSX',
  js: 'JavaScript', javascript: 'JavaScript', jsx: 'JSX', json: 'JSON', sh: 'Shell', bash: 'Bash',
  zsh: 'Zsh', shell: 'Shell', console: 'Shell', rust: 'Rust', rs: 'Rust', go: 'Go', sql: 'SQL',
  yaml: 'YAML', yml: 'YAML', toml: 'TOML', html: 'HTML', css: 'CSS', md: 'Markdown',
  markdown: 'Markdown', diff: 'Diff', swift: 'Swift', kotlin: 'Kotlin', java: 'Java',
}

type Place = { path: string; start: number; end: number }

// ```lang /abs/path[:start[-end]] — the CodeBlock event only carries the first word, so the reply text is read here.
const FENCE = /^ {0,3}(`{3,}|~{3,})[ \t]*[\w+#.-]+[ \t]+(\/[^\s:`]+)(?::(\d+)(?:-(\d+))?)?[ \t]*$/

export function places(text: string): Map<string, Place> {
  const found = new Map<string, Place>()
  const lines = text.split('\n')
  for (let i = 0; i < lines.length; i++) {
    const m = FENCE.exec(lines[i]!)
    if (!m) continue
    const fence = m[1]!
    const isClose = (l: string) => { const c = /^ {0,3}(`{3,}|~{3,})[ \t]*$/.exec(l)?.[1]; return !!c && c[0] === fence[0] && c.length >= fence.length }
    const body: string[] = []
    let j = i + 1
    for (; j < lines.length && !isClose(lines[j]!); j++) body.push(lines[j]!)
    if (j === lines.length) break // unclosed
    const start = m[3] ? +m[3] : 1
    found.set(body.join('\n'), { path: m[2]!, start, end: m[4] ? Math.max(start, +m[4]) : m[3] ? start + body.length - 1 : start })
    i = j
  }
  return found
}

export const register: Register = on => {
  // shortcut: keyed by the code itself, kept for this process; two quotes of identical code share one link.
  const known = new Map<string, Place>()

  on('ui.render', { component: 'AssistantMessage' }, ($, e, next) => {
    let added = false
    for (const [code, place] of places(e.props.text)) {
      const had = known.get(code)
      if (had?.path === place.path && had.start === place.start) continue
      known.set(code, place)
      added = true
    }
    if (known.size > 500) known.delete(known.keys().next().value!)
    if (added) $.ui.invalidate('ui.render') // a card drawn from the stream before this text arrived gets its link
    return next(e)
  })

  on('ui.render', { component: 'CodeBlock' }, ($, e, next) => {
    // While streaming, keep the engine's own live preview.
    if (!e.props.isClosed) return next(e)

    const { Box, Text, Code, Link, Button } = $.ui.resolve(e)
    const { language, source } = e.props
    const code = source.replace(/\n$/, '')
    const lines = code ? code.split('\n').length : 0
    const label = NAMES[language] ?? (language || 'text')
    const place = known.get(code)
    const name = place?.path.split('/').pop()
    const range = place && (place.end > place.start ? `Ln ${place.start}–${place.end}` : `Ln ${place.start}`)

    // The raw code, without the card's border or line numbers, which a mouse selection would pick up.
    const copy = async (press: UiPressArgument) => {
      const r = await $.ui.copy({ text: code, surface: press.surface })
      $.ui.toast(r.isCopied ? `Copied ${lines} ${lines === 1 ? 'line' : 'lines'}` : `Copy failed: ${r.reason}`)
    }

    return (
      <Box flexDirection="column" width="100%" minWidth={0} borderStyle="round" borderColor="subtle" marginY={1} paddingX={1}>
        <Box flexDirection="row" minWidth={0}>
        <Box flexGrow={1} minWidth={0}>
        {place ? (
          <Text wrap="truncate-end">
            {/* link.js in AgentsCompare's herdr mod opens #L links in the Changes diff pane. */}
            <Link href={`file://${encodeURI(place.path)}#L${place.start}-L${place.end}`}>
              <Text bold color="suggestion">{name}</Text>
            </Link>
            <Text color="subtle">{`  ${range}  ·  ${label}  ·  `}</Text>
            {/* #cursor: AgentsCompare's link.js passes it on to open-in-cursor, which opens Cursor at the line. */}
            <Link href={`file://${encodeURI(place.path)}:${place.start}#cursor`}>
              <Text color="subtle" underline>Cursor</Text>
            </Link>
          </Text>
        ) : (
          <Text wrap="truncate-end">
            <Text bold>{label}</Text>
            <Text color="subtle">{`  ${lines} ${lines === 1 ? 'line' : 'lines'}`}</Text>
          </Text>
        )}
        </Box>
        <Button plain dimColor label="Copy" onPress={copy} />
        </Box>
        {/* No per-side borders in the API: a long rule cut at the card's edge. */}
        <Text color="subtle" wrap="truncate-end">{'─'.repeat(300)}</Text>
        <Box flexDirection="column" minWidth={0}>
          {/* 'source' even for diffs: diff mode drops ---/+++ header lines. */}
          <Code source={code} language={language || undefined} wrap="wrap" startLine={place?.start} />
        </Box>
      </Box>
    )
  })
}
