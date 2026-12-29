import { Refusal, Request, follow, forget, get, isPaired, macName, pair, post } from "/link.js"
import { hush, play, record, speak, unlock } from "/sound.js"

const $ = id => document.getElementById(id)
const holdTime = 400           // ms; a shorter press keeps listening until the next one
const longest = 58             // seconds; the Mac takes up to a minute
const lostAfter = 2500         // ms without a connection before saying so
const isApple = /iPhone|iPad/.test(navigator.userAgent) || (/Mac/.test(navigator.userAgent) && navigator.maxTouchPoints > 1)
const isAndroid = /Android/.test(navigator.userAgent)
const isInstalled = navigator.standalone || matchMedia("(display-mode: standalone)").matches

let mac = null                 // the Mac's whole state, as it last told
let doing = "idle"             // this phone: idle, starting, listening, sending, again
let notice = ""                // how the last request ended, if not with a reply
let trouble = null             // { title, text } for the user to read
let lost = ""                  // why the Mac can't be reached
let request = null             // on its way, or waiting for the user to try again
let said = ""                  // what is on its way, if it was typed

const isWorking = () => ["thinking", "acting", "confirming", "asking", "paused"].includes(mac?.phase)
const isListening = () => doing === "starting" || doing === "listening"

// MARK: Pairing

async function start() {
  navigator.serviceWorker?.register("/sw.js").catch(problem => console.warn("The app won't open while offline:", problem))
  if (!isPaired() || (isAndroid && newCode())) await askForCode()
  $("pairing").hidden = true
  $("talking").hidden = false
  $("mac-name").textContent = macName()
  render()
  let losing, reason = ""
  const showLost = () => { lost = reason || "It stopped answering. Trying again…"; render() }
  await follow(state => {
    clearTimeout(losing)
    losing = undefined
    ;[mac, lost] = [state, ""]
    if (location.hash) history.replaceState(null, "", "/")
    tell()
    render()
  }, why => {
    reason = why
    if (lost) showLost(); else losing ??= setTimeout(showLost, lostAfter)
  })
  location.reload()   // unpaired
}

const tried = "aurafall.tried"
/** The code in the page's address, unless it was already tried here. */
function newCode() {
  const code = location.hash.match(/^#pair=(\w+)$/)?.[1] ?? ""
  return code === localStorage.getItem(tried) ? "" : code
}

function askForCode() {
  $("pairing").hidden = false
  const code = newCode()
  $("code").value = code.replace(/^(.{5})/, "$1-")
  // An iPhone's Home Screen app shares nothing with Safari, so it has to be paired itself. Without a manifest its icon opens this very address, code and all.
  if (isApple && !isInstalled) {
    $("install").hidden = false
    $("pair-text").textContent = "For the best experience, put Aurafall on your Home Screen first."
    $("pair-form").querySelector("button").textContent = "Pair here instead"
    if (code) document.querySelector("link[rel=manifest]").remove()
  }
  // The code works once, so the Android app has to get it before this page uses it. A page can't tell whether the app is there.
  const mayHaveApp = isAndroid && code !== ""
  if (mayHaveApp) {
    $("pair-text").textContent = "If you have the Aurafall app on this phone, connect it. It also works with the screen off."
    $("open-app").href = `aurafall://pair?host=${location.host}&code=${code}`
    $("open-app").hidden = false
    const here = $("pair-form").querySelector("button")
    ;[here.textContent, here.className] = ["Use this browser instead", "quiet"]
  }
  return new Promise(done => {
    $("pair-form").onsubmit = async event => {
      event.preventDefault()
      if (isPaired()) return done()   // the code was meant for the app
      const typed = $("code").value.trim()
      if (!typed) return $("code").focus()
      $("pair-problem").textContent = ""
      $("pairing").inert = true
      const forgetCode = () => { localStorage.setItem(tried, typed.replace(/\W/g, "")); $("code").value = "" }
      try {
        await pair(typed)
        forgetCode()
        done()
      } catch (problem) {
        const isRefused = problem instanceof Refusal
        if (isRefused) forgetCode()   // else it is still good for another try
        $("pair-problem").textContent = isRefused ? problem.message : "Can’t reach your Mac. Turn on Tailscale on this phone, and check that your Mac is awake."
      }
      $("pairing").inert = false
    }
    if ($("code").value && !mayHaveApp && (!isApple || isInstalled)) $("pair-form").requestSubmit()
  })
}

// MARK: Talking

let recording = null, startedAt = 0, attempt = 0

async function listen() {
  quiet()
  const mine = ++attempt
  ;[doing, notice, trouble, recording] = ["starting", "", null, null]
  render()
  try {
    const started = await record(level => {
      if (mine !== attempt || !isListening()) return
      $("talk").style.setProperty("--level", level.toFixed(2))
      if (doing === "starting") {   // only now is anything really heard
        ;[doing, startedAt] = ["listening", Date.now()]
        navigator.vibrate?.(12)
        render()
      }
    })
    if (mine !== attempt) return started.cancel()   // stopped meanwhile
    recording = started
  } catch (problem) {
    if (mine !== attempt) return
    doing = "idle"
    trouble = microphoneTrouble(problem)
    render()
  }
}

function microphoneTrouble({ name }) {
  if (name === "NotAllowedError") return { title: "The microphone is off", text: "Allow it for Aurafall in your phone’s or browser’s settings, then try again. Or type instead." }
  if (name === "NotFoundError") return { title: "No microphone", text: "This device doesn’t have one. You can type instead." }
  return { title: "The microphone didn’t start", text: "Another app may be using it, such as a call. Try again, or type instead." }
}

async function sendRecording() {
  const finished = recording
  ;[doing, recording] = ["sending", null]
  render()
  const mine = attempt, sound = await finished.finish()
  if (mine === attempt) send(new Request(sound, "audio/wav"))
}

setInterval(() => {
  if (doing !== "listening") return
  if (Date.now() - startedAt > longest * 1000) sendRecording()
  else render()
}, 500)

/** A short press starts and the next one sends; a long one sends when it is let go. */
let pressedAt = 0, isSecondPress = false, wasPressed = false
$("talk").onpointerdown = event => {
  if (event.button) return
  $("talk").setPointerCapture(event.pointerId)
  ;[pressedAt, isSecondPress, wasPressed] = [Date.now(), isListening(), true]
  if (!isSecondPress) listen()
}
$("talk").onpointerup = $("talk").onpointercancel = () => {
  recording?.wake()
  if (doing === "listening" && recording && (isSecondPress || startedAt - pressedAt < holdTime * 4 && Date.now() - pressedAt > holdTime)) sendRecording()
  pressedAt = 0
  render()
}
$("talk").onclick = () => {   // keyboards and screen readers only click
  if (wasPressed) return void (wasPressed = false)
  if (doing === "listening" && recording) sendRecording(); else if (!isListening()) listen()
}
$("talk").oncontextmenu = event => event.preventDefault()
// Not while the microphone is on, as even silence could disturb it.
for (const tap of ["touchend", "click"]) addEventListener(tap, () => { if (!isListening()) unlock() }, true)

$("type").onsubmit = event => {
  event.preventDefault()
  const text = $("text").value.trim()
  if (!text) return
  $("text").value = ""
  $("text").blur()
  if (isListening()) cancelRecording()
  quiet()
  said = text
  send(new Request(JSON.stringify({ text }), "application/json"))
}

function cancelRecording() {
  attempt += 1
  recording?.cancel()
  ;[doing, recording] = ["idle", null]
}

// MARK: Sending

async function send(next) {
  if (request !== next) request?.drop()
  ;[request, doing, notice, trouble, toldKey, askedAt] = [next, "sending", "", null, "", mac?.seq ?? 0]
  render()
  try {
    const answer = await next.send(() => { if (request === next) { doing = "again"; render() } })
    if (request !== next) return
    if (!answer) return askToRepeat()
    notice = { nothing: "I didn’t hear any words. Try again, a little closer.", notYou: "That didn’t sound like you, so nothing was done.", stopped: "Stopped", mac: "Your Mac heard this too, so it answers." }[answer.status] ?? ""
  } catch (problem) {
    if (request !== next) return
    if (problem.status === 401) { forget(); return location.reload() }
    trouble = { title: "That didn’t work", text: problem.message }
  }
  ;[request, doing, said] = [null, "idle", ""]
  tell()
  render()
}

function askToRepeat() {
  doing = "idle"
  trouble = { title: "That didn’t get through", text: lost || "Your Mac didn’t answer for two minutes.", canRepeat: true }
  render()
}
$("retry").onclick = () => {
  if (request?.canRepeat) return void send(request)
  ;[request, said, trouble] = [null, "", { title: "That was too long ago", text: "Please ask again." }]
  render()
}
$("drop").onclick = () => { ;[request, said, trouble] = [null, "", null]; render() }

$("stop").onclick = async () => {
  quiet()
  const wasOnItsWay = request, reach = wasOnItsWay || isWorking()
  if (isListening()) { cancelRecording(); return render() }
  request?.drop()
  ;[request, doing, said, trouble, notice] = [null, "idle", "", null, "Stopped"]
  render()
  if (!reach) return
  try { await post("/v1/stop") } catch { trouble = { title: "Your Mac didn’t hear “stop”", text: "It may still be working. Try again, or press Esc twice on the Mac." }; render() }
}

async function decide(approve) {
  const id = mac?.confirm?.id
  if (!id) return
  $("confirm").inert = true
  quiet()
  try { await post("/v1/confirm", { id, approve }) } catch (problem) {
    trouble = { title: "That didn’t get through", text: problem instanceof Refusal ? problem.message : "Your Mac is still waiting. Nothing happens without a yes." }
    render()
  }
  $("confirm").inert = false
}
$("yes").onclick = () => decide(true)
$("no").onclick = () => decide(false)

// MARK: Replies

let askedAt = null             // the Mac's state when this page last asked for something; nothing is read out before that
let toldKey = "", turn = 0, waitingToSpeak = Promise.resolve(), isSpeaking = false

/** Reads out a reply to what was asked here, once, after the one before it. */
function tell() {
  if (askedAt === null || !mac || mac.seq <= askedAt || !mac.reply || isListening()) return
  const key = mac.speech ?? mac.reply
  if (key === toldKey) return
  toldKey = key
  utter(mac.reply, mac.speech)
}

function utter(text, speech) {
  const mine = turn
  waitingToSpeak = waitingToSpeak.then(async () => {
    if (mine !== turn) return
    isSpeaking = true
    render()
    try {
      if (speech) await play(await get(`/v1/speech/${speech}`)); else await speak(text)
    } catch (problem) {
      // Not allowed without a tap: then "Play again" is there. Anything else: the phone's own voice will do.
      if (mine === turn && problem?.name !== "NotAllowedError") await speak(text)
    }
    if (mine === turn) isSpeaking = false
    render()
  })
}

function quiet() {
  turn += 1
  isSpeaking = false
  waitingToSpeak = Promise.resolve()
  hush()
}
$("again").onclick = () => { quiet(); utter(mac.reply, mac.speech) }

// MARK: The Mac's screen and the phone itself

let shot
async function look() {
  $("screen-again").disabled = true
  $("screen-text").textContent = "Taking a picture…"
  try {
    const picture = await get("/v1/screen")
    URL.revokeObjectURL(shot)
    $("shot").src = shot = URL.createObjectURL(picture)
    $("shot").hidden = false
    $("screen-text").textContent = ""
  } catch (problem) {
    $("shot").hidden = true
    $("screen-text").textContent = problem instanceof Refusal ? problem.message : "Can’t reach your Mac right now."
  }
  $("screen-again").disabled = false
}
$("see").onclick = () => { $("screen").showModal(); $("picture").classList.remove("large"); look() }
$("screen-again").onclick = look
$("screen-close").onclick = () => $("screen").close()
$("screen").onclose = () => { URL.revokeObjectURL(shot); $("shot").hidden = true }   // nobody else should find it here later
$("picture").onclick = event => {
  const box = $("picture"), x = event.clientX / innerWidth
  if (box.classList.toggle("large")) box.scrollLeft = (box.scrollWidth - box.clientWidth) * x
}
$("picture").onkeydown = event => { if (event.key === "Enter") $("picture").classList.toggle("large") }

$("mac").onclick = () => { $("about-title").textContent = macName(); $("about").showModal() }
$("about-close").onclick = () => $("about").close()
$("unpair").onclick = async () => {
  await post("/v1/unpair").catch(() => {})   // if the Mac isn't there, the phone at least forgets its key
  forget()
  location.reload()
}

/** Keeps the screen on while listening and while waiting for a reply; a sleeping phone couldn't play it. */
let lock = null, isLocking = false
async function stayAwake(isNeeded) {
  if (!navigator.wakeLock || isLocking || isNeeded === Boolean(lock) || document.hidden) return
  isLocking = true
  if (isNeeded) {
    lock = await navigator.wakeLock.request("screen").catch(() => null)
    lock?.addEventListener("release", () => { lock = null })
  } else await lock.release()
  isLocking = false
}

// MARK: Showing it

function status() {
  if (doing === "starting") return "One moment…"
  if (doing === "listening") {
    const left = Math.ceil(longest - (Date.now() - startedAt) / 1000)
    return left > 10 ? "Listening" : `${left} seconds left`
  }
  if (doing === "sending") return "Sending…"
  if (doing === "again") return "Sending again…"
  if (lost) return "Not connected"
  return notice || (mac ? mac.label : "Connecting…")
}

function hint() {
  if (isListening()) return pressedAt && !isSecondPress ? "Let go to send" : "Tap to send"
  if (mac?.confirm) return "Or say “yes” or “no”"
  return mac?.question ? "Hold to answer, or tap" : "Hold to talk, or tap"
}

const show = (id, text) => { if ($(id).textContent !== text) $(id).textContent = text }   // or screen readers would repeat it

function render() {
  const isOnItsWay = doing === "sending" || doing === "again", card = trouble ?? (lost ? { title: "Can’t reach your Mac", text: lost } : null)
  const reply = isOnItsWay || mac?.confirm ? "" : mac?.reply ?? "", heard = isOnItsWay || trouble?.canRepeat ? said : mac?.heard ?? ""
  show("heard", heard && `“${heard}”`)
  show("reply", reply || (mac && !heard && !card && !mac.confirm && !isOnItsWay && !isWorking() ? "What should your Mac do?" : ""))
  $("reply").dataset.length = reply.length > 220 ? "long" : reply.length > 90 ? "medium" : "short"
  $("again").hidden = !reply || isSpeaking || isListening()
  $("confirm").hidden = !mac?.confirm || isOnItsWay
  show("confirm-what", mac?.confirm?.what ?? "")
  $("trouble").hidden = !card
  if (card) { show("trouble-title", card.title); show("trouble-text", card.text) }
  $("trouble-choice").hidden = !trouble?.canRepeat
  show("doing", status())
  $("doing").classList.toggle("calm", status() === "Ready")
  show("hint", hint())
  $("text").placeholder = mac?.question ? "Type your answer" : "Or type it"
  const canStop = doing !== "idle" || isSpeaking || isWorking()
  $("stop").disabled = !canStop
  $("stop").querySelector("b").textContent = isListening() ? "Cancel" : "Stop"
  $("talk").ariaLabel = isListening() ? "Send" : mac?.question ? "Answer" : "Talk to your Mac"
  $("mac").classList.toggle("lost", Boolean(lost) || !mac)
  $("mac").ariaLabel = `${macName()}, ${lost || !mac ? "not connected" : "connected"}`
  document.body.dataset.doing = isListening() ? doing : isOnItsWay || (!lost && isWorking() && mac.phase !== "asking" && mac.phase !== "confirming") ? "working" : isSpeaking ? "speaking" : "idle"
  if (doing !== "listening") $("talk").style.setProperty("--level", 0)
  stayAwake(doing !== "idle" || isSpeaking || (askedAt !== null && isWorking()))
}
addEventListener("visibilitychange", () => { if (!document.hidden && !$("talking").hidden) render() })
addEventListener("hashchange", () => location.reload())   // a new code was scanned while this was open

start()
