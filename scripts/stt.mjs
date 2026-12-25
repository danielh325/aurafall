// Long-lived Parakeet helper for Aurafall. Usage: node stt.mjs <transcribe-cpp dir> <model.gguf>
// stdin: one JSON line per request {"id":1,"pcm":"<base64 float32 LE, 16 kHz mono>"}
// stdout: {"ready":true} once loaded, then {"id":1,"text":"..."} or {"id":1,"error":"..."} per request.
import { createInterface } from "node:readline";
import { pathToFileURL } from "node:url";
import { join } from "node:path";

const [libDir, modelPath] = process.argv.slice(2);
const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
try {
  const { TranscribeModel } = await import(pathToFileURL(join(libDir, "dist", "index.js")).href);
  const model = await TranscribeModel.load(modelPath);
  await model.transcribe(new Float32Array(16000));   // the first run is much slower than the rest
  send({ ready: true });
  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of lines) {
    let id = null;
    try {
      const req = JSON.parse(line);
      id = req.id;
      const bytes = Buffer.from(req.pcm, "base64");
      const pcm = new Float32Array(bytes.buffer, bytes.byteOffset, bytes.byteLength >> 2);
      const result = await model.transcribe(pcm.slice());
      send({ id, text: result.text.trim() });
    } catch (e) {
      send({ id, error: String(e?.message ?? e) });
    }
  }
  model.dispose();
} catch (e) {
  send({ fatal: String(e?.message ?? e) });
  process.exit(1);
}
