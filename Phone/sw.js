// Keeps the app itself on the phone, so it opens and can explain itself when the Mac is away. Never touches what the Mac answers.
const cacheName = "aurafall-1"
const shell = ["/", "/style.css", "/app.js", "/link.js", "/sound.js", "/recorder.js", "/halo.webp", "/cursor.webp", "/manifest.webmanifest", "/icon-180.png", "/icon-192.png"]
const patience = 2500   // ms to wait for a newer copy

addEventListener("install", event => {
  skipWaiting()
  event.waitUntil(caches.open(cacheName).then(cache => cache.addAll(shell.map(path => new Request(path, { cache: "reload" })))))
})
addEventListener("activate", event => {
  event.waitUntil(caches.keys().then(names => Promise.all(names.filter(name => name !== cacheName).map(name => caches.delete(name)))).then(() => clients.claim()))
})
addEventListener("fetch", event => {
  const { pathname, origin } = new URL(event.request.url)
  if (event.request.method !== "GET" || origin !== location.origin || !shell.includes(pathname)) return
  event.respondWith(newest(pathname))
})

async function newest(path) {
  const cache = await caches.open(cacheName), kept = await cache.match(path)
  const fresh = fetch(path, { cache: "no-cache" }).then(async answer => {
    if (!answer.ok) throw new Error(`${answer.status}`)   // Tailscale is there but Aurafall isn't
    await cache.put(path, answer.clone())
    return answer
  })
  if (!kept) return fresh
  return Promise.race([fresh.catch(() => kept), new Promise(done => setTimeout(done, patience, kept))])
}
