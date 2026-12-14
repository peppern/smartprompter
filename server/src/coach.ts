// The coach's brain: prompts, the model call, and parsing of what comes back.

export interface Brief { context: string; targetMinutes: number }
export interface Beat { title: string; points: string[] }
export interface Outline { beats: Beat[] }
export interface CoachRequest {
  brief: Brief
  outline: Outline
  currentBeat: number
  transcript: string
  elapsed: number
  wordsPerMinute?: number
  /** Seconds since the speaker's last word, sent only once they have stalled. */
  silence?: number
  /** The cue on screen right now. */
  cue?: string
  /** Base64 JPEG of the current camera frame. */
  frame?: string
}
export interface CoachUpdate { beat: number; done: number[]; cue: string; note: string | null }

/** Sends a system and user message (plus an optional JPEG) to the model and returns its text reply. */
export type Complete = (system: string, user: string, jpegBase64?: string) => Promise<string>

export function openAI(apiKey: string, model: string, timeoutMs = 20_000): Complete {
  return async (system, user, jpegBase64) => {
    const content: unknown[] = [{ type: 'text', text: user }]
    if (jpegBase64) content.push({ type: 'image_url', image_url: { url: `data:image/jpeg;base64,${jpegBase64}` } })
    const response = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}` },
      body: JSON.stringify({ model, messages: [{ role: 'system', content: system }, { role: 'user', content }] }),
      signal: AbortSignal.timeout(timeoutMs),
    })
    const body = await response.json() as any
    if (!response.ok) throw new Error(`${model} returned HTTP ${response.status}: ${body?.error?.message ?? ''}`)
    return body.choices[0].message.content
  }
}

export async function plan(complete: Complete, brief: Brief): Promise<Outline> {
  const system = `You are a director helping someone record a short talking-head video. Turn their brief into an outline they can speak from without a script.
Return only JSON: {"beats":[{"title":"2-5 words","points":["short talking point"]}]}
Use 3-6 beats with 1-4 points each, in the order they should be spoken, sized for a ${brief.targetMinutes}-minute video. Open with a hook and end with a clear close. Points are reminders of what to say (at most 8 words each), not sentences to read aloud.`
  const outline = parseJSON(await complete(system, brief.context)) as Outline
  if (!Array.isArray(outline.beats) || outline.beats.length === 0) throw new Error('The model returned an empty outline.')
  return { beats: outline.beats.map(beat => ({ title: String(beat.title), points: (beat.points ?? []).map(String) })) }
}

export async function coach(complete: Complete, request: CoachRequest): Promise<CoachUpdate> {
  const system = `You are a live teleprompter coach. You are listening to the speaker record right now. They can only glance at the screen, so be extremely brief.
Return only JSON: {"beat": <index of the beat the speaker is on now>, "done": [<indices of points in that beat already covered>], "cue": "<at most 10 words: what to say next>", "note": "<at most 6 words of feedback, or null>"}
Move to the next beat only when the current one is covered or the speaker has clearly moved on. A point counts as covered when they got its idea across in any words.
The cue is a reminder of the next thing to cover, phrased like the outline points and not as a sentence to read aloud, and never a repeat of what was just said. Keep the cue that is on screen, word for word, until what it asks for has been said; a cue that keeps changing is hard to read.
If the speaker says "redo that", they are taking the last line again and it will be edited out: keep the cue and give no note about repeating.
If the speaker has gone quiet they are probably stuck: make the cue the opening words of a sentence they can say next, so they can start talking again.
The note is coaching on what you just heard. Give one only when it matters, and say what to do: an important point skipped ("Go back: pricing"), drifting off the brief, repeating themselves, rambling, filler words, speaking too fast or slow (130-170 words per minute is comfortable), running long, eye contact, framing, lighting. Otherwise null. When everything is covered, cue them to wrap up.`
  const update = parseJSON(await complete(system, coachPrompt(request), request.frame)) as CoachUpdate
  const lastBeat = request.outline.beats.length - 1
  return {
    beat: Math.min(Math.max(Math.trunc(Number(update.beat)) || 0, 0), Math.max(lastBeat, 0)),
    done: Array.isArray(update.done) ? update.done.map(Number).filter(Number.isInteger) : [],
    cue: String(update.cue ?? ''),
    note: update.note ? String(update.note) : null,
  }
}

export function coachPrompt(request: CoachRequest): string {
  const lines = [`Brief: ${request.brief.context}`, '', 'Outline:']
  request.outline.beats.forEach((beat, index) => {
    lines.push(`Beat ${index}: ${beat.title}`)
    beat.points.forEach((point, pointIndex) => lines.push(`  ${pointIndex}. ${point}`))
  })
  lines.push('', `Elapsed ${clock(request.elapsed)} of a ${request.brief.targetMinutes}:00 target. Last known beat: ${request.currentBeat}.`)
  if (request.wordsPerMinute != null) lines.push(`Pace: ${request.wordsPerMinute} words per minute.`)
  if (request.cue) lines.push(`Cue on screen: ${request.cue}`)
  if (request.silence != null) lines.push(`The speaker has been silent for ${Math.round(request.silence)} seconds.`)
  if (request.frame) lines.push('The attached image is the current camera frame.')
  lines.push('', 'Transcript so far (most recent last):', request.transcript ? request.transcript.slice(-2000) : '(nothing said yet)')
  return lines.join('\n')
}

function clock(seconds: number): string {
  const total = Math.trunc(seconds)
  return `${Math.trunc(total / 60)}:${String(total % 60).padStart(2, '0')}`
}

/** Parses the JSON object in a model reply, ignoring any prose or code fences around it. */
export function parseJSON(reply: string): unknown {
  const start = reply.indexOf('{')
  const end = reply.lastIndexOf('}')
  if (start < 0 || end <= start) throw new Error('The model did not return JSON.')
  return JSON.parse(reply.slice(start, end + 1))
}
