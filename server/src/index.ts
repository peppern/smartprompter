// SmartPrompter server. The app sends briefs and live transcripts here; provider keys never leave this machine.
import { createServer } from 'node:http'
import { timingSafeEqual } from 'node:crypto'
import { coach, openAI, plan } from './coach.ts'
import { edit, recut } from './edit.ts'

const { OPENAI_KEY, SP_TOKEN } = process.env
if (!OPENAI_KEY || !SP_TOKEN) {
  console.error('Set OPENAI_KEY and SP_TOKEN in .env')
  process.exit(1)
}
const model = process.env.OPENAI_MODEL ?? 'gpt-6.2-sol'
const port = Number(process.env.PORT ?? 8788)
// Set HOST to one address (e.g. this machine's Tailscale IP) to accept connections only there.
const host = process.env.HOST ?? '0.0.0.0'
const complete = openAI(OPENAI_KEY, model)
// Editing reads a whole take, so it gets its own model setting and a longer timeout.
const completeEdit = openAI(OPENAI_KEY, process.env.OPENAI_EDIT_MODEL ?? model, 90_000)
const maxBody = 2_000_000

function authorized(header: string | undefined): boolean {
  const given = Buffer.from(header ?? '')
  const expected = Buffer.from(`Bearer ${SP_TOKEN}`)
  return given.length === expected.length && timingSafeEqual(given, expected)
}

async function readJSON(request: AsyncIterable<Buffer>): Promise<any> {
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of request) {
    size += chunk.length
    if (size > maxBody) throw Object.assign(new Error('Request too large'), { status: 413 })
    chunks.push(chunk)
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'))
  } catch {
    throw Object.assign(new Error('Body is not JSON'), { status: 400 })
  }
}

createServer(async (request, response) => {
  const started = Date.now()
  const send = (status: number, body: unknown) => {
    response.writeHead(status, { 'Content-Type': 'application/json' }).end(JSON.stringify(body))
    if (request.url !== '/health') console.log(`${request.method} ${request.url} ${status} ${Date.now() - started}ms`)
  }
  try {
    if (request.method === 'GET' && request.url === '/health') return send(200, { ok: true })
    if (!authorized(request.headers.authorization)) return send(401, { error: 'Unauthorized' })
    if (request.method === 'POST' && request.url === '/v1/plan') {
      const body = await readJSON(request)
      if (typeof body?.brief?.context !== 'string') return send(400, { error: 'Missing brief.context' })
      return send(200, await plan(complete, body.brief))
    }
    if (request.method === 'POST' && request.url === '/v1/coach') {
      const body = await readJSON(request)
      if (!Array.isArray(body?.outline?.beats) || typeof body?.brief?.context !== 'string') {
        return send(400, { error: 'Missing brief or outline' })
      }
      return send(200, await coach(complete, body))
    }
    if (request.method === 'POST' && request.url === '/v1/edit') {
      const body = await readJSON(request)
      if (!Array.isArray(body?.words) || typeof body?.duration !== 'number' || !Array.isArray(body?.outline?.beats) || typeof body?.brief?.context !== 'string') {
        return send(400, { error: 'Missing brief, outline, words or duration' })
      }
      return send(200, await edit(completeEdit, body))
    }
    if (request.method === 'POST' && request.url === '/v1/recut') {
      const body = await readJSON(request)
      if (!Array.isArray(body?.words) || typeof body?.duration !== 'number' || !Array.isArray(body?.runs)) {
        return send(400, { error: 'Missing words, duration or runs' })
      }
      return send(200, recut(body))
    }
    send(404, { error: 'Not found' })
  } catch (error: any) {
    // Our own errors carry a status; anything else is the model call failing.
    send(error.status ?? 502, { error: String(error.message ?? error) })
  }
}).listen(port, host, () => console.log(`SmartPrompter server on ${host}:${port}, model ${model}`))
