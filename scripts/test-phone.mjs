// Uses the phone app the way a person with a phone would. Started by the test `e2ePhoneApp`, which plays the Mac.
import { chromium } from "playwright@1.65.2"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { createInterface } from "node:readline"

const base = process.argv[2], shots = process.env.AURAFALL_SHOTS
const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
/** Has something done at the Mac. */
async function mac(command) { console.log(`mac: ${command}`); return (await lines.next()).value }
const requests = async () => JSON.parse(await mac("requests"))
const wait = ms => new Promise(done => setTimeout(done, ms))

const folder = mkdtempSync(join(tmpdir(), "aurafall-phone-"))
function voice(name, words) {   // into a file, never aloud
  const file = join(folder, `${name}.wav`)
  execFileSync("/usr/bin/say", ["-v", "Samantha", "-o", file, "--data-format=LEI16@48000", `${words} [[slnc 6000]]`])
  return file
}

const pixel = { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, permissions: ["microphone"],
  userAgent: "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Mobile Safari/537.36" }
const iPhone = { ...pixel, userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 27_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1" }

/** A phone whose microphone hears `words`. */
async function phone(words, options = {}) {
  const browser = await chromium.launch({ args: ["--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream", `--use-file-for-fake-audio-capture=${voice(words.slice(0, 12), words)}`] })
  const context = await browser.newContext({ ...pixel, ...options }), page = await context.newPage(), problems = []
  page.on("console", message => { if (/Content Security|Refused to|Uncaught/i.test(message.text())) problems.push(message.text()) })
  page.on("pageerror", problem => problems.push(String(problem)))
  context.on("request", request => { if (!request.url().startsWith(base) && !request.url().startsWith("blob:")) problems.push(`left the Mac: ${request.url()}`) })
  await page.addInitScript(() => {   // notes every sound that was heard to its end, and what the phone's own voice would say, but not aloud
    ;[window.heard, window.spoken] = [[], []]
    speechSynthesis.speak = words => { window.spoken.push(words.text); setTimeout(() => words.onend?.(), 100) }
    const play = HTMLMediaElement.prototype.play
    HTMLMediaElement.prototype.play = function () { this.addEventListener("ended", () => window.heard.push(this.duration), { once: true }); return play.call(this) }
  })
  const touch = await context.newCDPSession(page)
  async function press(ms) {
    const box = await page.locator("#talk").boundingBox(), point = { x: box.x + box.width / 2, y: box.y + box.height / 2 }
    await touch.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [point] })
    await wait(ms)
    await touch.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] })
  }
  const text = id => page.locator(`#${id}`).textContent()
  const until = (id, pattern, timeout = 15000) => page.waitForFunction(([id, source]) => new RegExp(source, "i").test(document.getElementById(id)?.textContent ?? ""), [id, pattern.source], { timeout })
  const type = async words => { await page.fill("#text", words); await page.press("#text", "Enter") }
  return { browser, context, page, problems, press, text, until, type, pair: async () => { await page.goto(`${base}/#pair=${await mac("code")}`); await page.click("#pair-form button"); await page.waitForSelector("#talking", { state: "visible" }); await until("doing", /ready/) } }
}

let picture = 0
async function shoot(page, name) {
  if (!shots) return
  mkdirSync(shots, { recursive: true })
  picture += 1
  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme })
    await page.screenshot({ path: join(shots, `${String(picture).padStart(2, "0")}-${name}-${colorScheme}.png`) })
  }
}
const step = name => console.log(name)

// MARK: Pairing

const one = await phone("Write a short poem about the rain."), { page } = one
await page.goto(base)
await page.waitForSelector("#pairing", { state: "visible" })
await shoot(page, "pairing")
await page.fill("#code", "wrong-wrong")
await page.click("#pair-form button")
await one.until("pair-problem", /wrong or too old/)
await page.route("**/v1/pair", route => route.abort())   // out of reach: the code stays, so one more tap is enough
await page.goto(`${base}/#pair=${await mac("code")}`)
await page.waitForSelector("#open-app", { state: "visible" })   // the app gets the first chance to use the code
assert.match(await page.getAttribute("#open-app", "href"), /^aurafall:\/\/pair\?host=127\.0\.0\.1:\d+&code=[a-z0-9]{10}$/)
await shoot(page, "android")
await page.click("#pair-form button")
await one.until("pair-problem", /can.t reach your mac/)
await page.unroute("**/v1/pair")
await page.click("#pair-form button")
await page.waitForSelector("#talking", { state: "visible" })
await one.until("doing", /ready/)
assert.equal(new URL(page.url()).hash, "")
await shoot(page, "ready")
step("paired")

// MARK: Speaking

await page.evaluate(() => document.getElementById("talk").focus())
const holding = one.press(3000)
await one.until("doing", /listening/)
await wait(900)
await shoot(page, "listening")
await holding
await one.until("heard", /poem about the rain/)
await one.until("doing", /thinking/)
await shoot(page, "thinking")
await one.until("reply", /put it in notes/)
await page.waitForFunction(() => window.heard.some(seconds => seconds > 1.5), null, { timeout: 20000 })
await page.waitForSelector("#again", { state: "visible" })
await shoot(page, "reply")
assert.equal((await requests()).length, 1)
const soundsBefore = await page.evaluate(() => window.heard.length)
await page.click("#again")
await page.waitForFunction(count => window.heard.length > count, soundsBefore, { timeout: 10000 })
step("held to talk, and heard the reply")

await one.press(80)   // a tap starts, the next one sends
await one.until("hint", /tap to send/)
await wait(3000)
await one.press(80)
await one.until("doing", /thinking/)
assert.equal((await requests()).length, 2)
await one.until("reply", /put it in notes/)
await one.press(80)
await one.until("doing", /listening/)
await page.click("#stop")   // cancelled, so never sent
await wait(500)
assert.equal((await requests()).length, 2)
step("tapped to talk, and cancelled")

// MARK: Yes, no and questions

for (const [button, outcome] of [["#yes", /told Sam/], ["#no", /didn't send/]]) {
  await one.type("Tell Sam I'm running late")
  await page.waitForSelector("#confirm", { state: "visible" })
  assert.match(await one.text("confirm-what"), /Running late/)
  if (button === "#yes") { await wait(1500); await shoot(page, "confirm") }   // longer than the Mac's own countdown
  assert.ok(await page.locator("#confirm").isVisible())
  await page.click(button)
  await one.until("reply", outcome)
}
await one.type("Open the report")
await one.until("reply", /May or the one from June/)
await shoot(page, "question")
await one.type("June")
await one.until("reply", /You said: June/)
step("said yes and no, and answered a question")

// MARK: Stopping

const before = (await requests()).length
await one.type("Do something slow")
await one.until("doing", /thinking/)
await page.click("#stop")
await one.until("doing", /stopped/)
await wait(400)
assert.equal(await page.locator("#stop").isDisabled(), true)
assert.equal((await requests()).length, before + 1)
step("stopped")

await mac("hoarse")   // without its natural voice, the phone reads the reply itself
await one.type("Write a poem")
await page.waitForFunction(() => window.spoken.some(text => text.includes("put it in Notes")), null, { timeout: 15000 })
await mac("well")
step("the phone's own voice stood in")

// MARK: Bad networks

let lost = 0
await page.route("**/v1/say", async route => {   // the Mac gets it, but its answer is lost twice
  if (lost++ < 2) { await route.fetch(); return route.abort() }
  return route.continue()
})
await one.type("Write a poem, once")
await one.until("doing", /sending again/, 5000)
await shoot(page, "again")
await one.until("reply", /put it in notes/)
await page.unroute("**/v1/say")
assert.equal(lost, 3)
assert.equal((await requests()).filter(said => said.includes("once")).length, 1)
step("a lost answer was done once")

let streams = 0
page.on("request", request => { if (request.url().endsWith("/v1/events")) streams += 1 })
const change = type => page.evaluate(type => {
  if (type) Object.defineProperty(navigator.connection, "type", { value: type, configurable: true })
  navigator.connection.dispatchEvent(new Event("change"))
}, type)
await change()
await wait(300)
assert.equal(streams, 0)   // only the speed changed
await change("cellular")
await wait(1000)
assert.equal(streams, 1)
step("a new network gets a new connection")

await mac("leave")
await one.until("trouble-title", /can.t reach your mac/, 10000)
await one.until("trouble-text", /tailscale/, 5000)
await shoot(page, "unreachable")
await one.type("Write a poem while away")
await one.until("doing", /sending again/, 5000)
await page.reload()   // the app itself is kept on the phone
await one.until("trouble-title", /can.t reach your mac/, 15000)
await one.type("Write a poem on return")
await one.until("doing", /sending again/, 5000)
await mac("return")
await one.until("reply", /put it in notes/, 30000)
assert.equal((await requests()).filter(said => said.includes("on return")).length, 1)
assert.equal(await page.locator("#trouble").isVisible(), false)
await one.context.setOffline(true)
await one.until("trouble-text", /offline/, 10000)
await one.context.setOffline(false)
await one.until("doing", /ready/, 10000)
step("came back after the Mac and the network were gone")

// MARK: The rest

await page.click("#see")
await page.waitForSelector("#shot", { state: "visible" })
await shoot(page, "screen")
await page.click("#screen-close")
await page.click("#mac")
await shoot(page, "about")
await page.click("#about-close")
const kept = await page.evaluate(async () => { const all = []; for (const name of await caches.keys()) all.push(...(await (await caches.open(name)).keys()).map(entry => new URL(entry.url).pathname)); return all })
assert.ok(kept.includes("/app.js") && !kept.some(path => path.startsWith("/v1")), kept.join())

const two = await phone("Yes."), saysYes = two.page
await saysYes.setViewportSize({ width: 360, height: 640 })
await two.pair()
await two.type("Tell Sam I'm running late")
await saysYes.waitForSelector("#confirm", { state: "visible" })
await shoot(saysYes, "small-confirm")
await two.press(1500)
await two.until("reply", /told Sam/)
await shoot(saysYes, "small-reply")
assert.equal(await one.text("reply"), "What should your Mac do?")   // the other phone isn't told
await saysYes.setViewportSize({ width: 780, height: 360 })
await shoot(saysYes, "landscape")
step("said yes aloud")

const key = () => page.evaluate(() => localStorage.getItem("aurafall")), oldKey = await key()
const openNewCode = async () => { await page.goto(`${base}/#pair=${await mac("code")}`); await page.waitForSelector("#open-app", { state: "visible" }) }
await openNewCode()
await page.click("#pair-form button")
await one.until("doing", /ready/)
assert.deepEqual([await key(), new URL(page.url()).hash, await mac("phones")], [oldKey, "", "2"])
step("a paired browser offers a new code to the app, and leaves it alone")

await mac("remove")
for (const page of [one.page, two.page]) await page.waitForSelector("#pairing", { state: "visible", timeout: 10000 })
assert.equal(await page.evaluate(() => localStorage.getItem("aurafall")), null)
step("removed phones are out")

await page.evaluate(old => localStorage.setItem("aurafall", old), oldKey)   // it was closed while the Mac removed it
await openNewCode()
await page.click("#pair-form button")
await page.waitForFunction(() => !localStorage.getItem("aurafall"))
await page.waitForSelector("#open-app", { state: "visible" })
await page.click("#pair-form button")
await one.until("doing", /ready/)
assert.notEqual(await key(), oldKey)
await mac("remove")
await page.waitForSelector("#pairing", { state: "visible" })
step("a removed browser can use the new code")

const three = await phone("Hello.", iPhone)
await three.page.goto(`${base}/#pair=${await mac("code")}`)
await three.page.waitForSelector("#install", { state: "visible" })
assert.ok(await three.page.isHidden("#open-app"))
await shoot(three.page, "iphone")
await three.page.click("#pair-form button")
await three.page.waitForSelector("#talking", { state: "visible" })
step("an iPhone is told about the Home Screen")
assert.equal(await mac("phones"), "1")
await three.page.click("#mac")
await three.page.click("#unpair")
await three.page.waitForSelector("#pairing", { state: "visible" })
assert.equal(await mac("phones"), "0")
assert.equal(await three.page.inputValue("#code"), "")   // the used code isn't offered again
step("unpaired from the phone")

for (const { problems, browser } of [one, two, three]) { assert.deepEqual(problems, []); await browser.close() }
step("all done")
process.exit(0)
