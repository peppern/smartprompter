import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edit, editPrompt, keepRanges, type EditRequest, type Word } from '../src/edit.ts'

/** Builds words from [text, start, end] triples. */
const words = (...triples: [string, number, number][]): Word[] => triples.map(([text, start, end]) => ({ text, start, end }))
const request = (list: Word[], duration = 10): EditRequest => ({
  brief: { context: 'Launch video', targetMinutes: 1 }, outline: { beats: [{ title: 'Hook', points: ['The problem'] }] }, words: list, duration,
})
const round = (ranges: { start: number; end: number }[]) => ranges.map(r => [Math.round(r.start * 100) / 100, Math.round(r.end * 100) / 100])

test('empty words keep the whole take without calling the model', async () => {
  const result = await edit(async () => { throw new Error('called') }, request([], 42))
  assert.deepEqual(result, { keep: [{ start: 0, end: 42 }], summary: 'Nothing to cut.' })
})

test('padding stops at cut neighbours and the ends of the video', () => {
  const list = words(['ok', 0.05, 0.4], ['hello', 0.5, 1.0], ['there', 1.05, 1.5], ['bye', 1.6, 1.9])
  assert.deepEqual(round(keepRanges(list, 1.95, [[1, 2]])), [[0.4, 1.6]])
  assert.deepEqual(round(keepRanges(list, 1.95, [[0, 3]])), [[0, 1.95]])
  const spaced = words(['um', 0, 0.3], ['hello', 2, 2.5], ['world', 2.6, 3], ['uh', 5, 5.2])
  assert.deepEqual(round(keepRanges(spaced, 6, [[1, 2]])), [[1.85, 3.2]])
})

test('long pauses inside a kept run are tightened to about 0.4 s', () => {
  const list = words(['one', 1, 1.5], ['two', 4.5, 5], ['three', 5.5, 6])
  assert.deepEqual(round(keepRanges(list, 7, [[0, 2]])), [[0.85, 1.7], [4.3, 6.2]])
})

test('ranges are clamped, sorted and merged; tiny ones dropped', () => {
  const list = words(['a', 0, 1], ['b', 1.1, 2], ['c', 2.1, 3], ['d', 5, 5.05], ['e', 8, 9])
  // Overlapping and adjacent index ranges merge into one run; out-of-range indices clamp.
  assert.deepEqual(round(keepRanges(list, 9.5, [[4, 99], [1, 2], [0, 1]])), [[0, 3.2], [7.85, 9.2]])
  // A short word hemmed in by cut neighbours is dropped.
  const hemmed = words(['a', 0, 1], ['b', 1.05, 1.15], ['c', 1.2, 3], ['d', 5, 6])
  assert.deepEqual(round(keepRanges(hemmed, 7, [[1, 1], [3, 3]])), [[4.85, 6.2]])
  // Runs that pad to within 0.2 s of each other are joined.
  const close = words(['a', 0, 1], ['b', 1.2, 1.3], ['c', 1.5, 3])
  assert.deepEqual(round(keepRanges(close, 3, [[0, 0], [2, 2]])), [[0, 3]])
})

test('a garbage model reply is rejected', async () => {
  const list = words(['a', 0, 1])
  assert.throws(() => keepRanges(list, 2, 'all of it'))
  assert.throws(() => keepRanges(list, 2, [['x', 'y'], [5, 9]]))
  assert.throws(() => keepRanges(list, 2, []))
  await assert.rejects(edit(async () => 'Sorry, no.', request(list)))
  assert.deepEqual(await edit(async () => '{"keep":[[0,0]],"summary":"Nothing cut."}', request(list, 2)), { keep: [{ start: 0, end: 1.2 }], summary: 'Nothing cut.' })
})

test('editPrompt numbers every word and marks pauses', () => {
  const list = words(...Array.from({ length: 12 }, (_, i): [string, number, number] => [`w${i}`, i < 11 ? i * 0.5 : 8, i < 11 ? i * 0.5 + 0.4 : 8.4]))
  const prompt = editPrompt(request(list))
  assert.match(prompt, /\n0:w0 1:w1 2:w2 3:w3 4:w4 5:w5 6:w6 7:w7 8:w8 9:w9\n10:w10\n\[pause 2\.6s\] 11:w11$/)
  assert.match(prompt, /1\. Hook: The problem/)
})
