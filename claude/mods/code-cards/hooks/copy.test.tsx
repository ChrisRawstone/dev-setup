import { expect, test } from 'claude-code/testing'

test('Copy puts the exact code on the clipboard, no border or newline added', async ($, on) => {
  const copied: string[] = []
  on('ui.copy', (_, e) => { copied.push(e.text); return { value: { isCopied: true as const } } })

  const ui = await $.ui.mount({
    plugin: 'code-cards', surface: 'terminal', component: 'CodeBlock',
    props: { language: 'sh', source: 'sudo sh /tmp/a.sh\necho done\n', isClosed: true },
  })
  await ui.press({ key: 'Copy' })

  expect(copied).toEqual(['sudo sh /tmp/a.sh\necho done'])
  await ui.unmount()
})
