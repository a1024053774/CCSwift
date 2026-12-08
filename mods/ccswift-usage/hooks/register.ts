import type { Register } from 'claude-code'

/**
 * Claude reports how much of the plan is used with every answer. Desktop itself may ask only once
 * a day, so this passes the figures on to CCSwift: two percentages and the time, in a file on this
 * Mac. Nothing is drawn and nothing is sent anywhere. CCSwift knows which account Desktop has
 * open, so only Desktop's sessions count: a terminal can be signed in to another one.
 */
export const register: Register = on => {
  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    // The total grows with an answer; other measurements repeat an older reading.
    if (!e.changed.includes('cost') && !e.changed.includes('rateLimits')) return result
    const used = (kind: string) => e.rateLimits.find(l => l.kind === kind)?.percentUsed ?? null
    const [fiveHour, weekly] = [used('five_hour'), used('seven_day')]
    if (fiveHour === null && weekly === null) return result
    if ((await $.env.get('CLAUDE_CODE_ENTRYPOINT')) !== 'claude-desktop') return result
    const folder = (await $.env.get('CC_SAME_STATE_DIR')) ?? `${await $.env.get('HOME')}/Library/Application Support/cc-same`
    await $.fs.write(`${folder}/live-usage.json`, JSON.stringify({ at: Date.now(), fiveHour, weekly }))
    return result
  })
}
