#!/usr/bin/env python3
"""A pretend Mac for testing the app: "Phone protocol, version 1" from docs/ecosystem.md on port 47616 of this computer.

    python3 mock_mac.py            pair in the emulator with http://10.0.2.2:47616/#pair=Ab3dE6gH9k

What it "hears" in a recording is set by the test, and so is trouble:
    curl -d 'open chrome' localhost:47616/mock/hear      the words in the next recordings
    curl -d 'notYou'      localhost:47616/mock/status    the answer to the next request
    curl -d '20'          localhost:47616/mock/down      no answers for 20 s, open connections dropped
    curl -d 'lose'        localhost:47616/mock/lose      do the next request but lose the answer to it
    curl -d '3'           localhost:47616/mock/busy      answer 503 to the next 3 requests
    curl -d 'All done.'   localhost:47616/mock/later     a result that comes by itself, as from a background agent
    curl -d 'Tests pass.' localhost:47616/mock/alert     a finished task that the app finds when it connects the next time
    curl -d 'yes'         localhost:47616/mock/removed   401 until paired again, as if the phone was removed on the Mac
    curl -d 'phone'       localhost:47616/mock/yes       leave it to the phone what a spoken yes means ('mac': the Mac decides, the default)
    curl -d '10'          localhost:47616/mock/patience  seconds a confirmation waits before it counts as no (120)
    curl -d 'old'         localhost:47616/mock/lang      leave out "lang" and "auto", like an older Mac ('new': back to normal)
    curl -d 'still'       localhost:47616/mock/screen    the picture of the screen stops changing ('moving': the default; 'locked'; 'ended': Stop at the Mac)
    curl -d 'mac'         localhost:47616/mock/wake      who answers to "Hey Jarvis" ('yes': the phone, the default; 'mac'; 'noName'; 'notYou')
    curl -d '1380-540'    localhost:47616/mock/quiet     quiet hours from 23:00 to 9:00, in minutes since midnight ('': none, the default)
    curl -d 'first'       localhost:47616/mock/voice     training the voice: the Mac doesn't know it yet ('ready': the default; 'old': a Mac without training)
Settings come from /tmp/jarvis-pages/settings-en.json and -zh.json, which the Mac's tests write: AURAFALL_PAGES=/tmp/jarvis-pages swift test --filter thePagesFitTogether
Words it knows: "send" asks for a yes, "send" with "soon" goes ahead by itself after 15 s if the app knows countdowns,
"ask" asks a question, "slow" takes 8 s and says so if the app knows remarks, "silent" replies without a recording.
In Chinese: 发, 马上, 问, 慢, 安静. It answers in the language of X-Language, English without one.
"bye" and 拜拜 end a conversation. The last recording is kept in /tmp/jarvis-last-said.wav.
Every request is printed as one line.
"""
import io, json, math, queue, re, struct, threading, time, uuid, wave, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CODE, TOKEN = "Ab3dE6gH9k", "test-token"
lock = threading.RLock()
state = {"seq": 1, "phase": "idle", "label": "", "heard": "", "reply": None, "question": None, "confirm": None, "speech": None, "away": False, "lang": "en", "auto": True}
listeners, answers, streams = set(), {}, set()
mock = {"hear": "open chrome", "status": None, "down": 0.0, "lose": False, "busy": 0, "yes": "mac", "removed": False, "patience": 120, "lang": "new", "screen": "moving", "wake": "yes", "knows": "", "voice": "ready"}
# Two sentences to learn from, the first of which it wants to hear again, and one to test.
READ = ["Good morning.", "Please open my calendar and tell me what is next.", "Write a short note to Sam."]
read = []
ended = set()
recording = bytearray()
recording_id = None

chosen = {}   # settings changed on the phone
CHINESE = {"Which Sam do you mean?": "你说的是哪个小王？", "Send this to Sam: “{}”": "发给小王：“{}”", "Should I go ahead? ": "可以继续吗？",
           "Sent.": "已发送。", "I didn't send it.": "没有发送。", "Chrome is open.": "Chrome 已打开。", "One moment.": "稍等。"}
CANTONESE = {"Which Sam do you mean?": "你讲嘅系边个小明？", "Send this to Sam: “{}”": "发俾小明：“{}”", "Should I go ahead? ": "要唔要继续？",
             "Sent.": "发咗喇。", "I didn't send it.": "冇发到。", "Chrome is open.": "打开咗 Chrome 喇。", "One moment.": "等阵。"}
decided = queue.Queue()


def shown():
    return {key: value for key, value in state.items() if key not in ("lang", "auto") or mock["lang"] != "old"}


def change(**new):
    with lock:
        state.update(new, seq=state["seq"] + 1)
        for listener in listeners:
            listener.put(shown())


def speech():
    """A tone about as long as it takes to say the reply."""
    seconds = max(1, len(state["reply"] or "") // 15)
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(24000)
        w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(i / 24000 * 440 * 2 * math.pi))) for i in range(24000 * seconds)))
    return out.getvalue()


def picture(step, wide=1600, high=1000):
    """A desktop with a menu bar, two windows, and a bar that moves with every step."""
    line = lambda *parts: b"\0" + b"".join(bytes(color) * count for color, count in parts)
    desk, bar, paper, ink, coral = (38, 70, 110), (235, 235, 238), (250, 250, 250), (60, 60, 65), (255, 122, 80)
    at = 60 + step * 40 % 600
    rows = []
    for y in range(high):
        if y < 28: rows.append(line((bar, wide)))
        elif 90 <= y < 760:
            text = y % 26 < 9 and y > 150
            left = [(ink, 520), (paper, 160)] if text else [(paper, 680)]
            right = [(paper, at), (coral, 40), (paper, 640 - at)] if 300 <= y < 340 else [((225, 225, 230), 680)] if y < 125 else [(paper, 680)]
            rows.append(line((desk, 80), *([((225, 225, 230), 680)] if y < 125 else left), (desk, 60), *right, (desk, 100)))
        else: rows.append(line((desk, wide)))
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", wide, high, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(b"".join(rows), 1)) + chunk(b"IEND", b"")


def count_down(what, say):
    confirm = {"id": f"c{state['seq']}", "what": what}
    change(phase="confirming", label="Review before I continue", confirm=confirm | {"secondsLeft": 15}, reply=None, speech=None)
    approved = True
    for left in range(14, -1, -1):
        try:
            approved = decided.get(timeout=1)
            break
        except queue.Empty:
            if not state["confirm"]: return   # stopped
            change(confirm=confirm | {"secondsLeft": left})
    change(phase="idle", label="Ready", confirm=None, reply=say("Sent." if approved else "I didn't send it."), speech=f"s{state['seq']}")


def work(heard, lang="en"):
    """What the Mac does with a request."""
    say = lambda text: CANTONESE[text] if lang == "yue" else CHINESE[text] if lang == "zh" else text
    knows = lambda *words: any(word in heard.lower() for word in words)
    change(phase="thinking", label="Thinking", heard=heard, reply=None, question=None, confirm=None, speech=None, lang=lang, aside=None)
    if knows("slow", "慢") and "aside" in mock["knows"]:
        change(aside={"id": f"a{state['seq']}", "text": say("One moment."), "lang": lang, "speech": None})
    time.sleep(8 if knows("slow", "慢") else 1)
    if knows("ask", "问"):
        return change(phase="asking", label="Waiting for you", reply=say("Which Sam do you mean?"), question=say("Which Sam do you mean?"))
    if knows("send", "发"):
        what = say("Send this to Sam: “{}”").format(heard)
        if knows("soon", "马上") and "countdown" in mock["knows"]: return count_down(what, say)
        change(phase="confirming", label="Review before I continue", confirm={"id": f"c{state['seq']}", "what": what},
               reply=say("Should I go ahead? ") + what, speech=f"s{state['seq']}")
        try:
            approved = decided.get(timeout=float(mock["patience"]))
        except queue.Empty:
            approved = False
        change(phase="acting", label="Continuing", confirm=None, reply=None, speech=None)
        time.sleep(1)
        return change(phase="idle", label="Ready", reply=say("Sent." if approved else "I didn't send it."), speech=f"s{state['seq']}")
    change(phase="acting", label="Opening Chrome")
    time.sleep(1)
    change(phase="idle", label="Ready", reply=say("Chrome is open."), speech=None if knows("silent", "安静") else f"s{state['seq']}")


class Mac(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_): pass

    def note(self, text): print(time.strftime("%H:%M:%S"), self.command, self.path, text, flush=True)

    def answer(self, status, body=None, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def is_down(self):
        if time.time() < mock["down"]:
            self.note("(down)")
            self.close_connection = True
            return True

    def is_allowed(self):
        if self.headers.get("Authorization") == f"Bearer {TOKEN}" and not mock["removed"]:
            return True
        self.note("401")
        self.answer(401, {"error": "This phone isn't paired."})

    def do_GET(self):
        if self.is_down() or not self.is_allowed(): return
        if self.path == "/v1/events": return self.events()
        self.note("")
        if self.path == "/v1/state": return self.answer(200, shown())
        if self.path.startswith("/v1/speech/") and self.path.endswith("/parts"):
            pcm = speech()[44 + int(self.headers.get("X-From", 0)):]
            parts = [pcm[i:i+12000] for i in range(0, len(pcm), 12000)]
            says = re.findall(r"[^.?!]+[.?!]*", state["reply"] or "") if self.headers.get("X-Says") else []
            begins = {i * len(parts) // len(says): words.strip().encode() for i, words in enumerate(says)}   # each sentence just before its sound
            kinds = [(kind, data) for i, part in enumerate(parts) for kind, data in ((3, begins.get(i)), (1, part)) if data]
            return self.answer(200, b"".join(struct.pack(">BI", kind, len(data)) + data for kind, data in kinds) + bytes(5), "application/octet-stream")
        if self.path.startswith("/v1/speech/"): return self.answer(200, speech(), "audio/wav")
        if self.path == "/v1/voice" and mock["voice"] != "old":
            return self.answer(200, {"status": "ready" if mock["voice"] == "ready" else "macFirst", "isUsed": True, "mandarin": False, "isKnown": mock["voice"] == "ready" and len(read) > len(READ)})
        if self.path == "/v1/settings": return self.settings(self.headers.get("If-None-Match"))
        if self.path == "/v1/screen": return self.screen(self.headers.get("X-Live"), self.headers.get("If-None-Match"))
        self.answer(404, {"error": "Not found."})

    def train(self, body):
        step = self.path[10:]
        self.note(f"{len(body)} bytes, sentence {self.headers.get('X-Index')}")
        if step == "begin":
            if json.loads(body).get("owner") is not True: return self.answer(400, {"error": "That request isn't complete."})
            read.clear()
            return self.answer(200, {"status": "ready", "id": "training", "lessons": 2, "sentences": [{"text": t, "size": "short"} for t in READ]})
        if self.headers.get("X-Training") != "training": return self.answer(409, {"error": "This training is over. Begin again."})
        if step == "learn": return self.answer(200, {"status": "ok"})
        n = int(self.headers["X-Index"])
        read.append(n)
        if read == [0]: return self.answer(200, {"status": "again", "why": "words"})
        self.answer(200, {"status": "ok"} if n < 2 else {"status": "ok", "now": True, "before": False})

    def pages(self):
        lang = "zh" if self.headers.get("X-Language") == "zh" else "en"
        with open(f"/tmp/jarvis-pages/settings-{lang}.json") as file: pages = json.load(file)
        for page in pages["pages"]:
            for section in page["sections"]:
                for row in section["rows"]: row["value"] = chosen.get(row.get("key"), row.get("value"))
        return pages | {"seq": int(time.time() * 1000), "tag": f"{lang}{len(chosen)}{hash(json.dumps(chosen))}"}

    def settings(self, tag):
        until = time.time() + 10
        while time.time() < until and not self.is_down():
            pages = self.pages()
            if pages["tag"] != tag: return self.answer(200, pages)
            time.sleep(0.3)
        self.answer(204)

    def change_setting(self, asked):
        """Keeps values, and says yes to everything else; a form without a number or an action is refused."""
        if "set" in asked:
            chosen.update(asked["set"])
            return self.answer(200, {"status": "ok", "message": None, "page": self.pages()})
        values = asked.get("values", {})
        if "action" in values and not values["action"]: return self.answer(200, {"status": "refused", "message": "Say what to do.", "page": self.pages()})
        self.answer(200, {"status": "ok", "message": "Saved.", "page": self.pages()})

    def screen(self, view, tag):
        if mock["screen"] == "ended": ended.add(view); mock["screen"] = "moving"
        until = time.time() + 10
        while time.time() < until:
            if view in ended: return self.answer(409, {"error": "Somebody at your Mac ended this."})
            if mock["screen"] == "locked": return self.answer(503, {"error": "Your Mac is locked"})
            step = 7 if mock["screen"] == "still" else int(time.time() / 0.8)
            if tag != f"t{step}":
                data = picture(step)
                self.send_response(200)
                for name, value in {"Content-Type": "image/png", "ETag": f"t{step}", "Content-Length": len(data)}.items(): self.send_header(name, str(value))
                self.end_headers()
                return self.wfile.write(data)
            time.sleep(0.2)
        self.answer(204)

    def events(self):
        self.note("connected")
        mine = queue.Queue()
        with lock:
            mine.put(shown())
            listeners.add(mine)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        try:
            last = time.time()
            while time.time() >= mock["down"] and not mock["removed"]:
                try:
                    self.wfile.write(f"event: state\ndata: {json.dumps(mine.get(timeout=0.5))}\n\n".encode())
                except queue.Empty:
                    if time.time() - last < 15: continue
                    self.wfile.write(b": still here\n\n")
                last = time.time()
        except OSError:
            pass
        finally:
            listeners.discard(mine)
            self.note("ended")

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path.startswith("/mock/"):
            key, value = self.path[6:], body.decode()
            if key == "later": change(phase="idle", reply=value, speech=f"s{state['seq']}")
            elif key == "alert": state["agentAlerts"] = state.get("agentAlerts", []) + [{"id": str(uuid.uuid4()).upper(), "text": value, "lang": "en"}]
            elif key == "quiet": change(quiet=dict(zip(("from", "to"), map(int, value.split("-")))) if value else None)
            else: mock[key] = time.time() + float(value) if key == "down" else int(value) if key == "busy" else value
            return self.answer(204)
        if self.is_down(): return
        if self.headers.get("X-Aurafall") != "1" or self.headers.get("Origin"):
            self.note("403")
            return self.answer(403, {"error": "Not from the app."})
        if self.path == "/v1/pair":
            asked = json.loads(body)
            self.note(f"{sorted(asked)} {asked['platform']}")
            if asked["code"] != CODE: return self.answer(403, {"error": "That code has expired. Make a new one on your Mac."})
            mock["removed"] = False
            return self.answer(200, {"token": TOKEN, "mac": "Test Mac"})
        if not self.is_allowed(): return
        if self.path == "/v1/called": return self.answer(200, {"status": mock["wake"]})
        if self.path == "/v1/scroll" and mock.get("scroll"): return self.answer(409, {"error": mock["scroll"]})
        if self.path == "/v1/audio":
            global recording_id
            with lock:
                key, offset = self.headers["X-Request-ID"], int(self.headers["X-Offset"])
                if offset == 0:
                    recording.clear()
                    recording_id = key
                if recording_id != key or offset != len(recording) or offset + len(body) > 1920000:
                    return self.answer(409, {"error": "Send the complete recording."})
                recording.extend(body)
                self.note(f"{key[:8]} offset {offset}, preview {self.headers.get('X-Preview')}")
                return self.answer(204)
        if self.path == "/v1/audio/whole": return self.answer(200, {"whole": True})
        if self.path == "/v1/say": return self.say(body)
        if self.path == "/v1/wake":
            self.note(mock["wake"] + (", certain" if self.headers.get("X-Certain") else ""))
            return self.answer(200, {"status": mock["wake"]})
        if self.path.startswith("/v1/voice/"): return self.train(body) if mock["voice"] != "old" else self.answer(404, {"error": "Not found."})
        self.note(body.decode())
        if self.path == "/v1/scroll": return self.answer(200, {"way": "tailscale"})
        if self.path == "/v1/settings/change": return self.change_setting(json.loads(body))
        if self.path == "/v1/confirm":
            asked = json.loads(body)
            if not state["confirm"] or state["confirm"]["id"] != asked["id"]: return self.answer(409, {"error": "That is no longer waiting."})
            decided.put(asked["approve"])
        if self.path == "/v1/stop": change(phase="idle", label="Ready", confirm=None, question=None, reply=None)
        if self.path == "/v1/agent-alert/ack": change(agentAlerts=[a for a in state.get("agentAlerts", []) if a["id"] != json.loads(body)["id"]])
        self.answer(204)

    def say(self, body):
        key, spoken = self.headers["X-Request-ID"], self.headers["Content-Type"] == "audio/wav"
        mock["knows"] = self.headers.get("X-Knows", "")
        lang = self.headers.get("X-Language") if self.headers.get("X-Language") in ("zh", "yue") else "zh" if self.headers.get("X-Language") == "auto" and any(c > "\u2e7f" for c in mock["hear"]) else "en"
        if mock["busy"] > 0:
            mock["busy"] -= 1
            self.note(f"{key[:8]} 503")
            return self.answer(503, {"error": "Your Mac is still getting ready to understand speech."})
        with lock:
            again = key in answers
            if not again:
                if self.headers["Content-Type"] == "audio/x-jarvis-pcm":
                    if recording_id != key or len(recording) != int(self.headers["X-Offset"]):
                        return self.answer(409, {"error": "Send the complete recording."})
                    out = io.BytesIO()
                    with wave.open(out, "wb") as w:
                        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000)
                        w.writeframes(recording + body)
                    spoken, body = True, out.getvalue()
                if spoken:
                    with wave.open(io.BytesIO(body)) as w:
                        assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (16000, 1, 2)
                        with open("/tmp/jarvis-last-said.wav", "wb") as copy: copy.write(body)
                        kind = f"{w.getnframes() / 16000:.1f} s of sound"
                    heard = mock["hear"]
                else:
                    kind, heard = "text", json.loads(body)["text"]
                    if self.headers.get("X-Name-Ends"): kind += f", name until {self.headers['X-Name-Ends']} ms"
                if self.headers.get("X-Locked"):
                    kind += ", phone locked"
                    if state["confirm"] and heard.lower().startswith("yes"): mock["status"] = mock["status"] or "locked"   # like Aurafall
                status = mock["status"] or ("bye" if heard.lower().strip(" .!。！") in ("bye", "拜拜", "再见") else "stopped" if heard.lower().strip(" .!。！") in ("stop", "停", "停下", "停止", "停一下") else "accepted")
                mock["status"] = None
                answers[key] = {"status": status, "heard": heard}
                words = heard.lower().strip(" .!。！")
                if status == "accepted" and state["confirm"] and mock["yes"] == "mac":   # like Aurafall: anything but a yes is a no, and more than "no" is a new request
                    is_yes = words.startswith("yes") or words in ("是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准", "系呀", "好呀", "得啦")
                    decided.put(is_yes)
                    state["confirm"] = None
                    if not is_yes and words not in ("no", "不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "唔好", "唔系", "唔使", "咪住"): threading.Timer(1.5, work, args=(heard, lang)).start()
                elif status == "accepted" and not state["confirm"]: threading.Thread(target=work, args=(heard, lang), daemon=True).start()
        self.note(f"{key[:8]} {'again' if again else kind} {self.headers.get('X-Language', 'no language')} -> {answers[key]}")
        if mock["lose"]:
            mock["lose"] = False
            self.note("(answer lost)")
            self.close_connection = True
            return
        self.answer(200, answers[key])


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 47616), Mac)
    server.daemon_threads = True
    server.serve_forever()
