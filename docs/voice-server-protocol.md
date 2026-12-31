# Custom voice server protocol (SSH)

Voice mode can use a speech server of your own: it hears and speaks, and the
launcher's home chat agent (on the phone) decides what to say and does the work.
The option is off until you set it up: `voice server <ssh target> <command>`,
then `voice provider server` (or settings > agent > voice > server).

## Transport

When voice starts, the launcher runs this inside its Linux (Arch):

    ssh -T -o BatchMode=yes -o ServerAliveInterval=5 -o ServerAliveCountMax=3 \
        -o ConnectTimeout=10 -o LogLevel=ERROR [-p port] <target> <command>

- `<target>` is an ssh config alias, `host`, `user@host`, any of them with
  `:port`, or `[v6 address]:port`.
- ssh uses your own config, keys and known hosts in Linux (`~/.ssh`). The app
  holds no keys and knows no hosts. Host keys are checked as your config says,
  so an unknown host fails: connect once from a terminal tab to trust it.
- No terminal is allocated (`-T`). The server's standard input and output carry
  the binary protocol below, and nothing else may be written to its standard
  output. That includes login messages from shell startup files. Its standard
  error is kept for error messages.
- The session lasts as long as ssh. When voice is turned off, the launcher
  sends `bye` and closes the server's input. If ssh is still running 1.5 s
  later, it is killed. The server should then free everything it holds.
  It should do the same on end of input or SIGHUP.
- Voice also turns off after 10 minutes with nothing said.

## Framing

Both directions use the same frames:

    1 byte kind | uint32 little-endian payload length | payload

- Kind `J` (0x4A): the payload is a UTF-8 JSON object with a `type`.
- Kind `A` (0x41): the payload is audio.
- Kind `O` (0x4F): the payload is Opus audio (server to phone, only when offered; see below).
- Frames are at most 16 MiB.

## Phone to server

| Frame | Meaning |
|---|---|
| `A` | Microphone: 16 kHz, signed 16-bit little-endian, mono, in 40 ms chunks (1280 bytes). The phone's echo canceller and noise suppressor are on where the phone has them. Sent only after `ready`. |
| `{"type":"hello","audio":["opus"],"greet":"wait"}` | Sent first, before anything else. `audio` lists `opus` when the phone can play Opus. `"greet":"wait"`: hold any greeting until `greet` comes (the phone's agent is up), so the greeting means it can answer. Each key is optional. A server that can may then send its speech as `O` frames instead of `A`; a server that can't ignores it. A server can wait about half a second for it before sending its greeting. |
| `{"type":"greet"}` | The phone's agent is up: greet now (only after `"greet":"wait"`). It never comes in a call from an agent (`phone talk`): the agent speaks first, with `say`. |
| `{"type":"delta","text"}` | A piece of the agent's reply, as it is written. Speak it sentence by sentence. |
| `{"type":"flush"}` | The reply so far is complete (end of the turn, or the agent is about to run a tool): speak what's left. |
| `{"type":"say","text"}` | Speak this text (for example, an error). |
| `{"type":"cut"}` | Stop speaking now and drop queued text. |
| `{"type":"playback","active":bool}` | The phone's speaker started or stopped playing your audio. Useful to tell barge-in from echo. |
| `{"type":"mute","on":bool}` | The phone's mic is muted or unmuted. |
| `{"type":"bye"}` | The session ends. Input closes next. |

## Server to phone

| Frame | Meaning |
|---|---|
| `A` | Speech: a uint32 little-endian utterance id, then 24 kHz signed 16-bit little-endian mono PCM. Ids increase; 0 is a greeting played while loading. Audio may arrive faster than real time: the phone buffers it. |
| `O` | Speech as Opus, only after the phone's `hello` offered it: a uint32 little-endian utterance id, then packets, each a uint16 little-endian length and an Opus packet (24 kHz mono, any frame size; 20 ms at 24 kbps is about 3 KB/s instead of 48 KB/s for PCM). Packets are decoded in order across frames, so send an utterance's last partial frame padded rather than holding it. Ids work as for `A`. |
| `{"type":"status","text"}` | Progress while starting (shown in the log). |
| `{"type":"greeting"}` | A greeting's audio follows. |
| `{"type":"ready"}` (optional `load_s`) | Listening. The phone starts sending the mic. The phone gives up if `ready` hasn't come within 90 s. |
| `{"type":"speech"}` | The user started talking. |
| `{"type":"barge"}` | The user talked over your speech. You stop speaking. The phone stops playing at once, drops audio of utterances up to the latest one, and doesn't send the rest of that reply. |
| `{"type":"transcript","text"}` (optional `end_ms`) | What the user said, once their turn ended. It goes to the agent; `end_ms` (end of speech to transcript) is shown in the log. Utterances that come while the agent is still answering wait, and go together in its next turn. |
| `{"type":"say_start","id"}`, `{"type":"say_end","id"}` | An utterance started or finished. |
| `{"type":"idle"}` | Nothing left to say. |
| `{"type":"error","message"}` | A problem. Before `ready`, or when the server then exits, it is shown as the reason the session ended. |

A transcript of just "stop", "cancel" or "never mind" cuts the speech instead of
going to the agent. "Goodbye", "bye" or "voice off" ends the session.
