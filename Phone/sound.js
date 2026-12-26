// The microphone and the speaker. Only one of them is on at a time: with the microphone on, headphones sound like a phone call.
const macRate = 16000
const tail = 200   // ms still recorded after letting go, or the last word loses its end

const wait = ms => new Promise(done => setTimeout(done, ms))
/** iPhones play everything quietly after recording unless they are told what comes next. */
const expect = type => { if (navigator.audioSession) navigator.audioSession.type = type }

// MARK: Listening

/** Starts the microphone. `onLevel` gets how loud it is, from 0 to 1, for every bit of sound; none arrives until it really records. */
export async function record(onLevel) {
  expect("play-and-record")
  // Echo cancelling is for calls, and makes the sound of some iPhones crackle.
  const stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: false, noiseSuppression: true, autoGainControl: true } })
  let context
  const release = () => {
    stream.getTracks().forEach(track => track.stop())
    context?.close().catch(() => {})
    expect("playback")
  }
  try {
    context = new AudioContext()   // a new one each time fits the microphone in use now, such as headphones just connected
    await context.audioWorklet.addModule("/recorder.js")
    const recorder = new AudioWorkletNode(context, "recorder", { numberOfOutputs: 0 }), pieces = []
    recorder.port.onmessage = ({ data }) => {
      pieces.push(data)
      onLevel(Math.min(1, Math.sqrt(data.reduce((sum, x) => sum + x * x, 0) / data.length) * 6))
    }
    context.createMediaStreamSource(stream).connect(recorder)
    context.resume().catch(() => {})
    return {
      /** Browsers may hold sound back until the first real tap. */
      wake: () => context.resume().catch(() => {}),
      cancel: release,
      /** The recording as the Mac wants it. */
      async finish() {
        await wait(tail)
        release()
        return wav(await resample(pieces, context.sampleRate))
      },
    }
  } catch (problem) {
    release()
    throw problem
  }
}

async function resample(pieces, rate) {
  const length = pieces.reduce((sum, piece) => sum + piece.length, 0)
  if (!length) return new Float32Array()
  const offline = new OfflineAudioContext(1, Math.ceil(length * macRate / rate), macRate), buffer = offline.createBuffer(1, length, rate)
  let at = 0
  for (const piece of pieces) { buffer.copyToChannel(piece, 0, at); at += piece.length }
  const source = offline.createBufferSource()
  source.buffer = buffer
  source.connect(offline.destination)
  source.start()
  return (await offline.startRendering()).getChannelData(0)
}

/** 16-bit mono WAV. */
function wav(samples, rate = macRate) {
  const file = new DataView(new ArrayBuffer(44 + samples.length * 2))
  const name = (at, text) => [...text].forEach((letter, i) => file.setUint8(at + i, letter.charCodeAt(0)))
  name(0, "RIFF"); file.setUint32(4, 36 + samples.length * 2, true); name(8, "WAVEfmt ")
  file.setUint32(16, 16, true); file.setUint16(20, 1, true); file.setUint16(22, 1, true)
  file.setUint32(24, rate, true); file.setUint32(28, rate * 2, true); file.setUint16(32, 2, true); file.setUint16(34, 16, true)
  name(36, "data"); file.setUint32(40, samples.length * 2, true)
  samples.forEach((x, i) => file.setInt16(44 + i * 2, Math.max(-1, Math.min(1, x)) * 32767, true))
  return new Blob([file.buffer], { type: "audio/wav" })
}

// MARK: Speaking

const player = new Audio()
let isUnlocked = false, turn = 0

/** Phones only play sound by themselves after they once did so for a tap, so a tap plays silence first. */
export function unlock() {
  if (isUnlocked) return
  isUnlocked = true
  player.src = URL.createObjectURL(wav(new Float32Array(160)))
  player.play().catch(() => { isUnlocked = false })
  if (window.speechSynthesis) speechSynthesis.speak(Object.assign(new SpeechSynthesisUtterance(" "), { volume: 0 }))
}

/** Plays a sound to its end, or until `hush`. Fails if the phone won't play it. */
export async function play(sound) {
  const mine = ++turn, url = URL.createObjectURL(sound)
  expect("playback")
  player.src = url
  try {
    await player.play()
    await new Promise((done, fail) => { player.onended = player.onpause = done; player.onerror = () => fail(player.error) })
  } catch (problem) {
    if (mine === turn) throw problem   // else it was only interrupted
  } finally {
    URL.revokeObjectURL(url)
    if (mine === turn) expect("auto")   // lets music go on
  }
}

/** The phone's own voice, for when the Mac's isn't ready. */
export function speak(text) {
  if (!window.speechSynthesis) return Promise.resolve()
  expect("playback")
  speechSynthesis.cancel()
  return new Promise(done => {
    const words = new SpeechSynthesisUtterance(text)
    words.lang = "en-US"
    words.onend = words.onerror = done
    speechSynthesis.speak(words)
    setTimeout(done, 5000 + text.length * 120)   // some phones never say that they have finished
  })
}

export function hush() {
  turn += 1
  player.pause()
  window.speechSynthesis?.cancel()
}
