import assert from 'node:assert/strict'
import { test } from 'node:test'
import { captions, edit, recut, editPrompt, keepRanges, keptRuns, tidyTitle, type EditRequest, type Word } from '../src/edit.ts'

/** Builds words from [text, start, end] triples. */
const words = (...triples: [string, number, number][]): Word[] => triples.map(([text, start, end]) => ({ text, start, end }))
const request = (list: Word[], duration = 10): EditRequest => ({
  brief: { context: 'Launch video', targetMinutes: 1 }, outline: { beats: [{ title: 'Hook', points: ['The problem'] }] }, words: list, duration,
})
const round = (ranges: { start: number; end: number }[]) => ranges.map(r => [Math.round(r.start * 100) / 100, Math.round(r.end * 100) / 100])

test('empty words keep the whole take without calling the model', async () => {
  const result = await edit(async () => { throw new Error('called') }, request([], 42))
  assert.deepEqual(result, { keep: [{ start: 0, end: 42 }], summary: 'Nothing to cut.', title: '', description: '', captions: [], runs: [], fixes: [] })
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
  // Runs that pad to within 0.05 s of each other are joined; a wider gap holds a cut word and stays cut.
  const touching = words(['a', 0, 1], ['b', 1, 1.03], ['c', 1.03, 3])
  assert.deepEqual(round(keepRanges(touching, 3, [[0, 0], [2, 2]])), [[0, 3]])
  const close = words(['a', 0, 1], ['b', 1.2, 1.3], ['c', 1.5, 3])
  assert.deepEqual(round(keepRanges(close, 3, [[0, 0], [2, 2]])), [[0, 1.2], [1.35, 3]])
})

test('a garbage model reply is rejected', async () => {
  const list = words(['a', 0, 1])
  assert.throws(() => keepRanges(list, 2, 'all of it'))
  assert.throws(() => keepRanges(list, 2, [['x', 'y'], [5, 9]]))
  assert.throws(() => keepRanges(list, 2, []))
  await assert.rejects(edit(async () => 'Sorry, no.', request(list)))
  assert.deepEqual(await edit(async () => '{"keep":[[0,0]],"summary":"Nothing cut."}', request(list, 2)),
    { keep: [{ start: 0, end: 1.2 }], summary: 'Nothing cut.', title: '', description: '', captions: [{ start: 0, end: 1, text: 'a' }], runs: [[0, 0]], fixes: [] })
})

test('editPrompt numbers every word and marks pauses', () => {
  const list = words(...Array.from({ length: 12 }, (_, i): [string, number, number] => [`w${i}`, i < 11 ? i * 0.5 : 8, i < 11 ? i * 0.5 + 0.4 : 8.4]))
  const prompt = editPrompt(request(list))
  assert.match(prompt, /\n0:w0 1:w1 2:w2 3:w3 4:w4 5:w5 6:w6 7:w7 8:w8 9:w9\n10:w10\n\[pause 2\.6s\] 11:w11$/)
  assert.match(prompt, /1\. Hook: The problem/)
})

test('a cut filler between kept words stays cut, and the short word between two fillers is kept', () => {
  // "I, um, built it": the cut runs exactly from the end of "I," to the start of "built".
  const list = words(['I,', 0, 0.3], ['um,', 0.3, 0.5], ['built', 0.5, 0.75], ['uh', 0.75, 0.9], ['it.', 0.9, 1.3])
  assert.deepEqual(round(keepRanges(list, 1.5, [[0, 0], [2, 2], [4, 4]])), [[0, 0.3], [0.5, 0.75], [0.9, 1.5]])
  // With a little air around the filler, padding still stops at the filler's own edges.
  const airy = words(['so', 0, 0.3], ['um', 0.4, 0.55], ['yes', 0.65, 1])
  assert.deepEqual(round(keepRanges(airy, 1.2, [[0, 0], [2, 2]])), [[0, 0.4], [0.55, 1.2]])
})

/** Captions for a take where every word is kept. */
const captionsOf = (list: Word[], fixes: unknown = [], keep = [[0, list.length - 1]]) =>
  captions(list, keptRuns(list, keep), keepRanges(list, list[list.length - 1].end + 1, keep), fixes)
/** Words spoken back to back, 0.3 s each. */
const spoken = (text: string) => words(...text.split(' ').map((each, i): [string, number, number] => [each, i * 0.3, i * 0.3 + 0.3]))

test('captions hold at most 5 words and about 28 characters, split evenly, and break at sentence ends and commas', () => {
  assert.deepEqual(captionsOf(spoken('one two three four five six seven')).map(c => c.text), ['one two three four', 'five six seven'])
  assert.deepEqual(captionsOf(spoken('a b c d e')).map(c => c.text), ['a b c d e'])
  assert.deepEqual(captionsOf(spoken('extraordinarily complicated superlong words')).map(c => c.text), ['extraordinarily complicated', 'superlong words'])
  assert.deepEqual(captionsOf(spoken('incomprehensibilities-everywhere-here ok')).map(c => c.text), ['incomprehensibilities-everywhere-here', 'ok'])
  assert.deepEqual(captionsOf(spoken('Hi. Is it on? Yes! So, a b, c d e, f')).map(c => c.text), ['Hi', 'Is it on?', 'Yes!', 'So, a b', 'c d e', 'f'])
})

test('captions break at pauses, big cuts and tightened pauses, but run across a cut filler word', () => {
  const list = words(['one', 0, 0.3], ['two', 0.3, 0.6], ['three', 1.2, 1.5], ['four', 1.5, 1.8], ['cut', 1.8, 2.1], ['five', 2.1, 2.4], ['six', 5, 5.3])
  const result = captionsOf(list, [], [[0, 3], [5, 6]])
  assert.deepEqual(result.map(c => c.text), ['one two', 'three four five', 'six'])
  assert.deepEqual(captionsOf(words(['it,', 0, 0.3], ['um,', 0.3, 0.6], ['sends', 0.6, 0.9]), [], [[0, 0], [2, 2]]).map(c => c.text), ['it sends'])
  const big = captionsOf(words(['one', 0, 0.3], ['cut', 0.3, 1.6], ['two', 1.6, 1.9]), [], [[0, 0], [2, 2]])
  assert.deepEqual(big.map(c => c.text), ['one', 'two'])
  const keep = keepRanges(list, 6.3, [[0, 3], [5, 6]])
  for (const caption of result) assert.ok(keep.some(range => caption.start >= range.start && caption.start < range.end) && keep.some(range => caption.end > range.start && caption.end <= range.end), caption.text)
})

test('caption times bridge short gaps, last at least 0.4 s where there is room, and never overlap', () => {
  const list = words(['Hi.', 0, 0.2], ['Short', 0.4, 0.7], ['gap.', 0.7, 1], ['Long', 1.6, 1.8], ['gap.', 1.8, 2])
  assert.deepEqual(captionsOf(list).map(c => [c.start, c.end]), [[0, 0.4], [0.4, 1], [1.6, 2]])
  // A one-word caption right before the next one gets only the room there is.
  const tight = words(['Go.', 0, 0.1], ['Now', 0.25, 0.5], ['then', 0.5, 0.9])
  assert.deepEqual(captionsOf(tight).map(c => [c.start, c.end]), [[0, 0.25], [0.25, 0.9]])
})

test('caption fixes replace word text, merge words with an empty fix, and ignore bad entries', () => {
  const list = spoken('I build smart prompter, because')
  const fixes = [[1, 'built'], [2, 'SmartPrompter,'], [3, ''], [9, 'x'], ['2', 'y'], [4], 'junk']
  assert.deepEqual(captionsOf(list, fixes).map(c => c.text), ['I built SmartPrompter', 'because'])
  assert.deepEqual(captionsOf(list, 'none').map(c => c.text), ['I build smart prompter', 'because'])
  // The caption still lasts while the merged-away word is spoken.
  assert.deepEqual(captionsOf(list, fixes).map(c => [c.start, c.end]), [[0, 1.2], [1.2, 1.6]])
})

test('title and description are tidied, and missing fields become empty', async () => {
  assert.equal(tidyTitle('"Why I Built SmartPrompter"'), 'Why I Built SmartPrompter')
  const long = tidyTitle('I froze on camera for years, so I built an app that listens and tells me what to say next')
  assert.equal(long, 'I froze on camera for years, so I built an app that listens')
  assert.ok(long.length <= 60)
  assert.equal(tidyTitle('x'.repeat(70)).length, 60)
  assert.equal(tidyTitle(42), '')
  const list = words(['a', 0, 1])
  const reply = await edit(async () => '{"keep":[[0,0]],"description":"  I made this.\\n Try it. "}', request(list, 2))
  assert.equal(reply.title, '')
  assert.equal(reply.description, 'I made this. Try it.')
  assert.equal(reply.summary, '')
})

test('recut turns the speaker\'s choice of words into cuts and captions without the model', async () => {
  const list = words(['Um', 0, 0.3], ['hello', 1, 1.4], ['smart', 1.5, 1.8], ['prompter.', 1.8, 2.2], ['Bye.', 4, 4.4])
  const made = await edit(async () => '{"keep":[[1,3]],"fixes":[[2,"SmartPrompter."],[3,""]],"summary":"Cut um."}', request(list, 5))
  assert.deepEqual(made.runs, [[1, 3]])
  assert.deepEqual(made.fixes, [{ index: 2, text: 'SmartPrompter.' }, { index: 3, text: '' }])
  // Putting "Bye." back keeps the model's spelling fixes.
  const changed = recut({ words: list, duration: 5, runs: [[1, 4]], fixes: made.fixes })
  assert.deepEqual(round(changed.keep), [[0.85, 2.4], [3.8, 4.6]])
  assert.deepEqual(changed.captions.map(each => each.text), ['hello SmartPrompter', 'Bye'])
  assert.throws(() => recut({ words: list, duration: 5, runs: [] }))
})
