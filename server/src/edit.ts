// The editor: the model picks which words to keep, and plain arithmetic turns those words into cut points.
import { parseJSON, type Brief, type Complete, type Outline } from './coach.ts'

export interface Word { text: string; start: number; end: number }
export interface EditRequest { brief: Brief; outline: Outline; words: Word[]; duration: number }
export interface Range { start: number; end: number }
export interface Caption { start: number; end: number; text: string }
/** A caption spelling correction: the text shown for one word. */
export interface Fix { index: number; text: string }
/** runs are the kept words as inclusive index ranges; with fixes they are what /v1/recut needs to change the edit. */
export interface Edit { keep: Range[]; summary: string; title: string; description: string; captions: Caption[]; runs: number[][]; fixes: Fix[] }
export interface RecutRequest { words: Word[]; duration: number; runs: number[][]; fixes?: Fix[] }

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
/** Kept ranges closer than this are joined: too short a gap to hold a cut word. */
const MIN_GAP = 0.05
/** Kept ranges shorter than this are dropped, unless glued to another kept range. */
const MIN_RANGE = 0.3
/** A short range this close to another kept range is continuing speech, e.g. a word between two cut fillers. */
const GLUE = 1
/** Most words in one caption. */
const CAPTION_WORDS = 5
/** Most characters in one caption, unless it is a single longer word. */
const CAPTION_CHARS = 28
/** A pause longer than this starts a new caption. */
const CAPTION_PAUSE = 0.5
/** A caption is extended to the next one across a gap shorter than this, so captions don't flicker. */
const CAPTION_BRIDGE = 0.3
/** A caption carries on across a cut that removed no more than this many seconds, such as a filler word. */
const CAPTION_CUT = 1
/** Shortest time a caption stays on screen, where there is room. */
const CAPTION_MIN = 0.4
/** Longest title. */
const TITLE_CHARS = 60
/** Words per transcript line shown to the model. */
const LINE_WORDS = 10

export async function edit(complete: Complete, request: EditRequest): Promise<Edit> {
  if (request.words.length === 0) return { keep: [{ start: 0, end: request.duration }], summary: 'Nothing to cut.', title: '', description: '', captions: [], runs: [], fixes: [] }
  const system = `You are a video editor turning one talking-head take into a tight, clean video ready to post. You see the transcript with every word numbered, as index:word. [pause N s] marks silence.
Return only JSON: {"keep":[[first, last], ...], "fixes":[[index, "corrected word"], ...], "title":"...", "description":"...", "summary":"..."}
keep: each pair is an inclusive range of word indices to KEEP, in order. Everything not listed is cut.
Cut:
- Chatter before the real start and after the real end ("okay, is this recording", "let me start again", "alright, that's it", "cut").
- Directions to the app or to themselves: "start recording", "stop recording", "redo that", "let me say that again". "Redo that" means the attempt just before it is replaced by what follows, so cut that attempt and the direction.
- False starts and restarts: when the speaker begins a line, stops and says it again, keep only the last complete attempt.
- A sentence or passage said twice in full: keep only the better, usually later, pass.
- Fragments that are only filler ("um", "uh", "so, yeah").
- Filler words inside a kept sentence: "um", "uh", "er", and "you know" or "like" only when used as filler, when the sentence reads naturally without them. End one range just before the filler and start the next just after it; jump cuts are hidden, so small cuts are fine.
Never reorder. Never cut a real word: "like" and "you know" are often real words ("I like it", "you know the answer"). Keep everything else. Every cut must leave sentences that still read naturally. When unsure, keep. Pauses are shortened automatically, so do not cut words just to remove a pause.
fixes: spelling corrections for the captions, only for clear recognition errors in kept words: names and product terms from the brief or outline, or obvious mishearings. Each fix replaces the text of one word index; keep the recognizer's punctuation. To merge two words into one, put the whole merged word, with any punctuation, on the first and set the second to "" (e.g. "smart" "prompter," becomes "SmartPrompter," "" when the brief says SmartPrompter). Use [] when nothing is misheard.
title: a title for the finished video, at most 60 characters, no quotes, no hashtags.
description: 1-3 sentences to post alongside the video, plain text, in the speaker's own voice (first person), no hashtags, no emoji.
summary: one short plain sentence for the speaker on what you removed, e.g. "Trimmed the start, cut two false starts and a few ums." If nothing needed cutting, keep all words and say so.`
  const reply = parseJSON(await complete(system, editPrompt(request))) as Record<string, unknown>
  const fixes = Array.isArray(reply.fixes)
    ? reply.fixes.filter(fix => Array.isArray(fix) && Number.isInteger(fix[0]) && typeof fix[1] === 'string').map(([index, text]) => ({ index, text }))
    : []
  return {
    ...recut({ words: request.words, duration: request.duration, runs: reply.keep as number[][], fixes }),
    summary: String(reply.summary ?? ''),
    title: tidyTitle(reply.title),
    description: tidyText(reply.description),
    fixes,
  }
}

/** Cut points and captions for a choice of kept words, with no model involved: used for the model's choice and for the speaker's changes to it. */
export function recut(request: RecutRequest): { keep: Range[]; captions: Caption[]; runs: number[][] } {
  const runs = keptRuns(request.words, request.runs)
  const keep = keepRanges(request.words, request.duration, runs)
  return { keep, captions: captions(request.words, runs, keep, (request.fixes ?? []).map(fix => [fix.index, fix.text])), runs }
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

/** Turns the model's inclusive word-index ranges into sorted, merged runs of word indices. Throws if the reply is not a list. */
export function keptRuns(words: Word[], keep: unknown): number[][] {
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
  return merged
}

/** Turns the model's inclusive word-index ranges into padded, tightened time ranges. Throws if nothing usable is left. */
export function keepRanges(words: Word[], duration: number, keep: unknown): Range[] {
  const last = words.length - 1
  const ranges: Range[] = []
  for (const [first, lastKept] of keptRuns(words, keep)) {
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
  const glued = (index: number) =>
    (index > 0 && result[index].start - result[index - 1].end < GLUE) || (index < result.length - 1 && result[index + 1].start - result[index].end < GLUE)
  const usable = result.filter((range, index) => range.end - range.start >= MIN_RANGE || glued(index))
  if (usable.length === 0) throw new Error('The model kept nothing usable.')
  return usable
}

/** Groups the kept words into short on-screen captions, in original video seconds. A caption may run across a small cut. */
export function captions(words: Word[], runs: number[][], keep: Range[], fixes: unknown): Caption[] {
  const text = words.map(word => word.text)
  if (Array.isArray(fixes)) {
    for (const fix of fixes) {
      if (Array.isArray(fix) && Number.isInteger(fix[0]) && fix[0] >= 0 && fix[0] < words.length && typeof fix[1] === 'string') text[fix[0]] = fix[1].trim()
    }
  }
  // Phrases end at a cut bigger than a filler word, a tightened pause, a sentence end, a comma after 3+ words, or a pause. Words fixed to "" are timed but not shown.
  const phrases: { indices: number[]; run: number }[] = []
  runs.forEach(([first, last], run) => {
    for (let index = first; index <= last; index++) {
      const range = keep.find(each => words[index].start >= each.start && words[index].start < each.end)
      if (!range) continue
      const phrase = phrases[phrases.length - 1]
      const shown = phrase ? phrase.indices.filter(each => text[each]) : []
      const previous = shown[shown.length - 1]
      const sinceLast = phrase ? words[index].start - words[phrase.indices[phrase.indices.length - 1]].end : 0
      const fresh = !phrase || sinceLast > (phrase.run === run ? CAPTION_PAUSE : CAPTION_CUT)
        || (text[index] !== '' && previous !== undefined && (/[.?!]$/.test(text[previous]) || (/,$/.test(text[previous]) && shown.length >= 3)))
      if (fresh) phrases.push({ indices: [index], run })
      else {
        phrase.indices.push(index)
        phrase.run = run
      }
    }
  })
  // A comma that led into a cut word ("it, um, sends") would be left dangling, so it goes.
  const kept = new Set(runs.flatMap(([first, last]) => Array.from({ length: last - first + 1 }, (_, i) => first + i)))
  const caption = (shown: number[]) => shown.map(each => kept.has(each + 1) ? text[each] : text[each].replace(/,$/, '')).join(' ').replace(/[.,]+$/, '').trim()
  // Each phrase is split into the fewest evenly sized captions that fit, so lines break in balanced places.
  const groups: { shown: number[]; last: number }[] = []
  for (const { indices } of phrases) {
    const shown = indices.filter(each => text[each])
    for (let count = Math.ceil(shown.length / CAPTION_WORDS); count > 0; count++) {
      const chunks = Array.from({ length: count }, (_, i) => shown.slice(Math.round(i * shown.length / count), Math.round((i + 1) * shown.length / count)))
      if (!chunks.every(chunk => chunk.length === 1 || caption(chunk).length <= CAPTION_CHARS)) continue
      chunks.forEach((chunk, i) => groups.push({ shown: chunk, last: i < count - 1 ? indices[indices.indexOf(chunks[i + 1][0]) - 1] : indices[indices.length - 1] }))
      break
    }
  }
  return groups.map(({ shown, last }, index) => {
    const start = words[shown[0]].start
    const spoken = words[last].end
    const next = groups[index + 1] && words[groups[index + 1].shown[0]].start
    const bridged = next !== undefined && next - spoken < CAPTION_BRIDGE ? next : spoken
    const range = keep.find(each => words[last].start >= each.start && words[last].start < each.end)
    const end = Math.min(Math.max(bridged, start + CAPTION_MIN), next ?? Infinity, range?.end ?? Infinity)
    return { start, end, text: caption(shown) }
  })
}

/** Plain text on one line, or "" when the model sent none. */
function tidyText(value: unknown): string {
  return typeof value === 'string' ? value.replace(/\s+/g, ' ').trim() : ''
}

/** A title without wrapping quotes, cut at a word boundary to fit. */
export function tidyTitle(value: unknown): string {
  const title = tidyText(value).replace(/^["'“‘]+|["'”’]+$/g, '').trim()
  if (title.length <= TITLE_CHARS) return title
  const cut = title.slice(0, TITLE_CHARS + 1)
  const space = cut.lastIndexOf(' ')
  return (space > 0 ? cut.slice(0, space) : cut.slice(0, TITLE_CHARS)).replace(/[\s,;:.–—-]+$/, '')
}
