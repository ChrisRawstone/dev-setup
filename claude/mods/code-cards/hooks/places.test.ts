import { expect, test } from 'claude-code/testing'
import { places } from './register'

test('reads path and range from the opening fence', () => {
  const text = 'Intro\n\n```python /Users/me/repo/cases.py:80-82\ndef a():\n    return 1\n\n```\n\n```ts\nconst x = 1\n```\n\n```json /tmp/a.json\n{}\n```'
  const got = places(text)
  expect(got.get('def a():\n    return 1\n')).toEqual({ path: '/Users/me/repo/cases.py', start: 80, end: 82 })
  expect(got.get('{}')).toEqual({ path: '/tmp/a.json', start: 1, end: 1 })
  expect(got.size).toBe(2)
})

test('a single line number spans the block; an unclosed fence is skipped', () => {
  expect(places('```py /a/b.py:10\nx\ny\n```').get('x\ny')).toEqual({ path: '/a/b.py', start: 10, end: 11 })
  expect(places('```py /a/b.py:10\nx\n').size).toBe(0)
})
