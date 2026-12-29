// Everything between this phone and the Mac: pairing, requests that survive a change of network, and the Mac's state as it changes.
const keepTrying = 120_000     // ms a request is sent again before the user is asked
const remembered = 540_000     // ms the Mac surely still knows a request, so sending it again can't do it twice
const silence = 35_000         // ms without a sign of life; the Mac gives one every 15 s
const longestWait = 15_000

const store = "aurafall"
let paired = read()
function read() { try { return JSON.parse(localStorage.getItem(store)) } catch { return null } }

export const macName = () => paired?.mac
export const isPaired = () => Boolean(paired?.token)
export function forget() { paired = null; localStorage.removeItem(store) }

/** An answer the Mac gave on purpose. Its message is for the user. */
export class Refusal extends Error { constructor(status, message) { super(message); this.status = status } }
/** The Mac wasn't there. `status` is what Tailscale said, if anything. */
class Unreachable extends Error { constructor(status) { super("unreachable"); this.status = status } }

// Waits and attempts end early when the network changes or the user comes back.
let nudge = new AbortController()
function wake() { nudge.abort(); nudge = new AbortController() }
for (const change of ["online", "offline"]) addEventListener(change, wake)
let network = navigator.connection?.type
navigator.connection?.addEventListener?.("change", () => {   // it also fires whenever the speed is guessed anew
  if (navigator.connection.type === network) return
  network = navigator.connection.type
  wake()
})
const pause = ms => new Promise(done => { const signal = nudge.signal; const timer = setTimeout(done, ms); signal.addEventListener("abort", () => { clearTimeout(timer); done() }) })

async function call(path, { method = "GET", body, type = "application/json", headers = {}, limit = 20_000, signals = [] } = {}) {
  let answer
  try {
    answer = await fetch(path, {
      method, body, cache: "no-store", credentials: "omit", redirect: "error", signal: AbortSignal.any([AbortSignal.timeout(limit), ...signals]),
      headers: { ...(paired && { Authorization: `Bearer ${paired.token}` }), ...(method === "POST" && { "X-Aurafall": "1", "Content-Type": type }), ...headers },
    })
  } catch { throw new Unreachable() }
  if (answer.ok) return answer
  // Only the Mac explains itself; anything else is Tailscale saying that Aurafall isn't there.
  const why = await answer.json().catch(() => null)
  if (!why?.error) throw new Unreachable(answer.status)
  throw new Refusal(answer.status, why.error)
}

export async function pair(code) {
  const platform = /iPhone|iPad/.test(navigator.userAgent) ? "ios" : /Android/.test(navigator.userAgent) ? "android" : "web"
  const model = await navigator.userAgentData?.getHighEntropyValues?.(["model"]).then(about => about.model, () => "")
  const name = model || { ios: /iPad/.test(navigator.userAgent) ? "iPad" : "iPhone", android: "Android phone", web: "Browser" }[platform]
  const answer = await call("/v1/pair", { method: "POST", body: JSON.stringify({ code: code.toLowerCase().replace(/[^a-z0-9]/g, ""), name, platform }) })
  paired = await answer.json()
  localStorage.setItem(store, JSON.stringify(paired))
}

/** One request to the Mac. However often it has to be sent, the Mac does it once. */
export class Request {
  #id = crypto.randomUUID()
  #began = Date.now()
  #gone = new AbortController()
  constructor(body, type) { this.body = body; this.type = type }

  get canRepeat() { return Date.now() - this.#began < remembered }
  get isDropped() { return this.#gone.signal.aborted }
  drop() { this.#gone.abort() }

  /** Resolves with the Mac's answer, or null if it couldn't be reached for two minutes. */
  async send(onAgain) {
    const until = Date.now() + keepTrying, limit = 20_000 + (this.body.size ?? 0) / 16
    for (let wait = 400; Date.now() < until && !this.isDropped; wait = Math.min(wait * 2, 8000)) {
      try {
        // Said before the Mac asked something, a yes that comes late was the answer to something else.
        const ago = this.type.startsWith("audio/") && { "X-Spoken-Ago": Math.min(Date.now() - this.#began, 600_000) }
        const answer = await call("/v1/say", { method: "POST", body: this.body, type: this.type, headers: { "X-Request-ID": this.#id, ...ago }, limit, signals: [this.#gone.signal, nudge.signal] })
        return await answer.json()
      } catch (problem) {
        if (problem instanceof Refusal) throw problem
        if (this.isDropped) break
        onAgain()
        await pause(wait)
      }
    }
    return null
  }
}

export const post = (path, body = {}) => call(path, { method: "POST", body: JSON.stringify(body), limit: 10_000 })
export const get = async path => (await call(path, { limit: 60_000 })).blob()

/** Calls `onState` with the Mac's whole state whenever it changes, `onLost` with the reason while it can't be reached, and returns when the phone was unpaired. */
export async function follow(onState, onLost) {
  let lastSign = 0
  addEventListener("visibilitychange", () => {
    if (!document.hidden && Date.now() - lastSign > silence / 2) wake()   // the connection rarely survives a nap
  })
  for (let wait = 500; isPaired(); wait = Math.min(wait * 2, longestWait)) {
    const attempt = new AbortController()
    let watchdog
    const isAlive = () => { lastSign = Date.now(); clearTimeout(watchdog); watchdog = setTimeout(() => attempt.abort(), silence) }
    nudge.signal.addEventListener("abort", () => attempt.abort())
    try {
      isAlive()
      const answer = await call("/v1/events", { limit: 2 ** 31 - 1, signals: [attempt.signal] })
      const reader = answer.body.pipeThrough(new TextDecoderStream()).getReader()
      for (let text = ""; ;) {
        const { value, done } = await reader.read()
        if (done) break
        isAlive()
        wait = 500
        const events = (text + value).split("\n\n")
        text = events.pop()
        for (const event of events) {
          const data = event.split("\n").find(line => line.startsWith("data: "))
          if (data) onState(JSON.parse(data.slice(6)))
        }
      }
      onLost("")
    } catch (problem) {
      if (problem.status === 401) return forget()
      onLost(problem instanceof Refusal ? problem.message : reason(problem.status))
    } finally { clearTimeout(watchdog) }
    await pause(wait)
  }
}

function reason(status) {
  if (navigator.onLine === false) return "This phone is offline."
  if (status) return "Your Mac is on, but Aurafall isn’t open there."
  return "Turn on Tailscale on this phone, and check that your Mac is awake and online."
}
