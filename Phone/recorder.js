// Runs on the audio thread: hands over what the microphone hears in small pieces.
const pieceSize = 1024

class Recorder extends AudioWorkletProcessor {
  piece = new Float32Array(pieceSize)
  filled = 0

  process([input]) {
    if (!input[0]) return true
    this.piece.set(input[0], this.filled)
    this.filled += input[0].length
    if (this.filled >= pieceSize) {
      this.port.postMessage(this.piece, [this.piece.buffer])
      this.piece = new Float32Array(pieceSize)
      this.filled = 0
    }
    return true
  }
}

registerProcessor("recorder", Recorder)
