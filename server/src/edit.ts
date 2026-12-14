// The editor: the model picks which words to keep, and plain arithmetic turns those words into cut points.
import { parseJSON, type Brief, type Complete, type Outline } from './coach.ts'

export interface Word { text: string; start: number; end: number }
export interface EditRequest { brief: Brief; outline: Outline; words: Word[]; duration: number }
export interface Range { start: number; end: number }
export interface Edit { keep: Range[]; summary: string }

/** Seconds of lead-in kept before the first word of a run. */
const PAD_BEFORE = 0.15
/** Seconds kept after the last word of a run. */
const PAD_AFTER = 0.2
/** A silence longer than this inside a kept run is shortened. */
const LONG_PAUSE = 1.2
/** Seconds of silence left where a long pause was shortened. */
const PAUSE_KEPT = 0.4
/** Pauses at least this long are shown to the model. */
const SHOWN_PAUSE = 1
/** Kept ranges closer than this are joined. */
const MIN_GAP = 0.2
/** Kept ranges shorter than this are dropped. */
const MIN_RANGE = 0.3
/** Words per transcript line shown to the model. */
const LINE_WORDS = 10

export async function edit(complete: Complete, request: EditRequest): Promise<Edit> {
  if (request.words.length === 0) return { keep: [{ start: 0, end: request.duration }], summary: 'Nothing to cut.' }
  const system = `You are a video editor cutting one talking-head take into a tight, clean single take. You see the transcript with every word numbered, as index:word. [pause N s] marks silence.
Return only JSON: {"keep":[[first, last], ...], "summary":"one short plain sentence on what you removed"}
Each pair is an inclusive range of word indices to KEEP, in order. Everything not listed is cut.
Cut:
- Chatter before the real start and after the real end ("okay, is this recording", "let me start again", "alright, that's it", "cut").
- False starts and restarts: when the speaker begins a line, stops and says it again, keep only the last complete attempt.
- A sentence or passage said twice in full: keep only the better, usually later, pass.
- Fragments that are only filler ("um", "uh", "so, yeah").
Never reorder. Keep everything else, including ordinary filler inside a good sentence. Every cut must leave sentences that still read naturally. When unsure, keep. Pauses are shortened automatically, so do not cut words just to remove a pause.
The summary is for the speaker, e.g. "Trimmed the start and cut two false starts." If nothing needed cutting, keep all words and say so.`
  const reply = parseJSON(await complete(system, editPrompt(request))) as { keep?: unknown; summary?: unknown }
  return { keep: keepRanges(request.words, request.duration, reply.keep), summary: String(reply.summary ?? '') }
}

export function editPrompt(request: EditRequest): string {
  const lines = [`Brief: ${request.brief.context}`, '', 'Outline:']
  request.outline.beats.forEach((beat, index) => lines.push(`${index + 1}. ${beat.title}: ${beat.points.join('; ')}`))
  lines.push('', `Transcript (${request.words.length} words, numbered from 0):`)
  let line = ''
  let count = 0
  request.words.forEach((word, index) => {
    const pause = index > 0 ? word.start - request.words[index - 1].end : word.start
    if (count === LINE_WORDS || (pause >= SHOWN_PAUSE && count > 0)) {
      lines.push(line)
      count = 0
    }
    if (count === 0) line = ''
    if (pause >= SHOWN_PAUSE) line += `[pause ${pause.toFixed(1)}s] `
    // Every word carries its own index: the model miscounts positions within a line.
    line += `${index}:${word.text} `
    count += 1
  })
  lines.push(line)
  return lines.map(each => each.trimEnd()).join('\n')
}

/** Turns the model's inclusive word-index ranges into padded, tightened time ranges. Throws if nothing usable is left. */
export function keepRanges(words: Word[], duration: number, keep: unknown): Range[] {
  if (!Array.isArray(keep)) throw new Error('The model did not return keep ranges.')
  const last = words.length - 1
  const runs = keep
    .filter((pair): pair is unknown[] => Array.isArray(pair) && pair.length === 2 && pair.every(Number.isFinite))
    .map(([a, b]) => [Math.max(Math.trunc(a as number), 0), Math.min(Math.trunc(b as number), last)])
    .filter(([a, b]) => a <= b)
    .sort((x, y) => x[0] - y[0])
  const merged: number[][] = []
  for (const run of runs) {
    const previous = merged[merged.length - 1]
    if (previous && run[0] <= previous[1] + 1) previous[1] = Math.max(previous[1], run[1])
    else merged.push([...run])
  }

  const ranges: Range[] = []
  for (const [first, lastKept] of merged) {
    const floor = first > 0 ? Math.min(words[first - 1].end, words[first].start) : 0
    let start = Math.max(words[first].start - PAD_BEFORE, floor, 0)
    for (let index = first; index < lastKept; index++) {
      if (words[index + 1].start - words[index].end > LONG_PAUSE) {
        ranges.push({ start, end: words[index].end + PAUSE_KEPT / 2 })
        start = words[index + 1].start - PAUSE_KEPT / 2
      }
    }
    const ceiling = lastKept < last ? Math.max(words[lastKept + 1].start, words[lastKept].end) : duration
    ranges.push({ start, end: Math.min(words[lastKept].end + PAD_AFTER, ceiling, duration) })
  }

  const result: Range[] = []
  for (const range of ranges) {
    const previous = result[result.length - 1]
    if (previous && range.start - previous.end < MIN_GAP) previous.end = Math.max(previous.end, range.end)
    else result.push({ ...range })
  }
  const usable = result.filter(range => range.end - range.start >= MIN_RANGE)
  if (usable.length === 0) throw new Error('The model kept nothing usable.')
  return usable
}
