import type { Register } from 'claude-code'

/**
 * Claude reports how much of the plan is used with every answer. Desktop itself may ask only once
 * a day, so this passes the figures on to CCSwift: two percentages, when each window resets and the
 * time, in a file on this Mac. Nothing is drawn and nothing is sent anywhere. CCSwift knows which account Desktop has
 * open, so only Desktop's sessions count: a terminal can be signed in to another one.
 */
export const register: Register = on => {
  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    // The total grows with an answer; other measurements repeat an older reading.
    if (!e.changed.includes('cost') && !e.changed.includes('rateLimits')) return result
    const windows = ['five_hour', 'seven_day'].map(kind => e.rateLimits.find(l => l.kind === kind))
    const [fiveHour, weekly] = windows.map(w => w?.percentUsed ?? null)
    // Unix seconds; an unknown time parses to NaN, which JSON writes as null.
    const resetsAt = windows.map(w => Date.parse(w?.resetsAt ?? '') / 1000)
    if (fiveHour === null && weekly === null) return result
    if ((await $.env.get('CLAUDE_CODE_ENTRYPOINT')) !== 'claude-desktop') return result
    const folder = (await $.env.get('CC_SAME_STATE_DIR')) ?? `${await $.env.get('HOME')}/Library/Application Support/cc-same`
    await $.fs.write(`${folder}/live-usage.json`, JSON.stringify({ at: Date.now(), fiveHour, weekly, resetsAt }))
    return result
  })
}
