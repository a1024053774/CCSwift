import { expect, test } from 'claude-code/testing'

// 2026-12-08T06:00:00Z is 1796709600 in Unix seconds (`date -u -r 1796709600`).
const LIMITS = [{ kind: 'seven_day', percentUsed: 21 }, { kind: 'five_hour', percentUsed: 34.5, resetsAt: '2026-12-08T06:00:00Z' }]

for (const [name, entrypoint, changed, rateLimits, written] of [
  ['an answer in Desktop is passed on', 'claude-desktop', ['cost'], LIMITS, [34.5, 21]],
  ['a terminal may be signed in to another account', 'cli', ['cost'], LIMITS, null],
  ['a measurement without an answer repeats an older reading', 'claude-desktop', ['context'], LIMITS, null],
  ['no plan, nothing to say', 'claude-desktop', ['cost'], [], null],
] as const) {
  test(name, async ($, on) => {
    const files: { path: string; text: string }[] = []
    const env: Record<string, string> = { HOME: '/Users/ada', CLAUDE_CODE_ENTRYPOINT: entrypoint }
    on('env.get', (_, e) => ({ value: env[e.name] }))
    on('fs.write', (_, e) => {
      files.push({ path: e.path, text: e.text })
      return { value: undefined }
    })
    on('session.measure', (_, e) => ({ changed: e.changed }))
    await $.session.measure({ context: { window: 200000 }, rateLimits: [...rateLimits], changed: [...changed] } as never)
    if (!written) return expect(files).toEqual([])
    expect(files[0]?.path).toBe('/Users/ada/Library/Application Support/cc-same/live-usage.json')
    const { at, ...used } = JSON.parse(files[0]?.text ?? "")
    expect(used).toEqual({ fiveHour: written[0], weekly: written[1], resetsAt: [1796709600, null] })
    expect(Math.abs(Date.now() - at) < 60_000).toBe(true)
  })
}
