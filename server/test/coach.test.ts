import assert from 'node:assert/strict'
import { test } from 'node:test'
import { coach, coachPrompt, parseJSON, plan, type CoachRequest } from '../src/coach.ts'

const request: CoachRequest = {
  brief: { context: 'Launch video', targetMinutes: 2 },
  outline: { beats: [{ title: 'Hook', points: ['The problem'] }, { title: 'Close', points: [] }] },
  currentBeat: 0, transcript: "So here's the thing", elapsed: 75, wordsPerMinute: 150,
}

test('parseJSON ignores prose and code fences', () => {
  assert.deepEqual(parseJSON('Sure:\n```json\n{"beat": 1}\n```'), { beat: 1 })
  assert.throws(() => parseJSON("I can't help with that."))
})

test('coachPrompt lists outline, timing and transcript', () => {
  const prompt = coachPrompt(request)
  assert.match(prompt, /Beat 0: Hook\n  0\. The problem/)
  assert.match(prompt, /Elapsed 1:15 of a 2:00 target/)
  assert.match(prompt, /150 words per minute/)
  assert.doesNotMatch(prompt, /silent/)
  assert.match(coachPrompt({ ...request, silence: 5.2, cue: 'The problem' }), /Cue on screen: The problem\nThe speaker has been silent for 5 seconds\./)
  assert.ok(prompt.endsWith("So here's the thing"))
})

test('coach clamps the beat and tidies the reply', async () => {
  const update = await coach(async () => '{"beat": 9, "done": [0, "x"], "cue": "Wrap up", "note": ""}', request)
  assert.deepEqual(update, { beat: 1, done: [0], cue: 'Wrap up', note: null })
})

test('coach passes the frame to the model', async () => {
  let seen: string | undefined
  await coach(async (_system, _user, jpeg) => { seen = jpeg; return '{"beat":0,"cue":"Go"}' }, { ...request, frame: 'AQID' })
  assert.equal(seen, 'AQID')
})

test('plan rejects an empty outline', async () => {
  await assert.rejects(plan(async () => '{"beats": []}', request.brief))
  const outline = await plan(async () => '{"beats":[{"title":"Hook"}]}', request.brief)
  assert.deepEqual(outline, { beats: [{ title: 'Hook', points: [] }] })
})
