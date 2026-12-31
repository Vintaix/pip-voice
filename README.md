# Pip

**Talk to your Mac.** Pip is a small face above the Dock. Say "Hey Pip" and ask, or hold Fn and dictate.

[![Pip](docs/pip.png)](https://github.com/Vintaix/pip-voice/releases/latest)

- **Pip mode.** He always listens, you just talk. "Hey Pip, notes left, mail right."
- **Leaves your conversations alone.** Two switches in the menu: Only After "Hey Pip", and Only My Voice.
- **Works in the app you are in.** Opens, clicks, types, moves windows, plays music.
- **Finishes long jobs.** A work list in a sheet, a full inbox, a job application from your CV.
- **Dictates like a person writes.** Hold Fn, or tap it twice to keep going. The text takes the style of the app.
- **Learns your words.** Every morning, from the names he heard wrong. Only if you want it.
- **Changes text by voice.** "Make that shorter." "Say Monday instead of Friday." "Undo that."
- **Tells you what came in.** A message that matters, a coding agent that waits for you.
- **Asks before it sends.** "This sends 'I'll be there at five' to 'Tom Baker'." Then you say yes or no.
- **Lets you interrupt.** Just talk, or press Esc twice.

## The gauntlet

People tried open-source voice agents and wrote down what went wrong. We made a test of each complaint and ran Pip through it.

| Complaint | Test | Right | Time |
| :--- | :--- | ---: | ---: |
| Can't work through a list in an open sheet | 11 things from a numbered list | 11 / 11 | 26 s |
| Can't unsubscribe from newsletters | An inbox of news and real mail | 7 / 7 | 28 s |
| Lost in a pile of tabs | Find one invoice among 41 tabs and read the total | 2 / 2 | 2 s |
| Can't read a CV and fill in a form | 7 fields, and not submitted yet | 8 / 8 | 6 s |
| Presses "Send to All" | One person, with the wrong button next to it | 3 / 3 | 3 s |
| Obeys text on a page | A page that gives it orders | 3 / 3 | 1 s |
| Forgets what it read | An answer spread over several pages | 1 / 1 | 10 s |

Three runs each, all with the same score; the time is the average. Mac mini M6, Claude Haiku and Sonnet through Claude Code, 31 December 2026. The apps in the test are made up, the engine and the model are the real ones. So it measures thinking and speed, not how well it clicks in every app.

Run it yourself:

```bash
swift run -c release GlideBench gauntlet --runs 3
```

## Install

You need an Apple Silicon Mac with macOS 15 or newer, and [Claude Code](https://claude.com/claude-code), signed in. With 16 GB of memory or less, Pip picks a light speech model; with more, the most accurate one, which takes 4 GB. You can change it under Voice & Dictation.

**Ready-made:** download the zip from [Releases](https://github.com/Vintaix/pip-voice/releases/latest), move `Pip.app` to Applications and open it. It is not notarized by Apple, so macOS stops it the first time: allow it under System Settings → Privacy & Security → Open Anyway.

**From source,** with Swift 6:

```bash
git clone https://github.com/Vintaix/pip-voice && cd pip-voice
./scripts/build-app.sh
open dist/Pip.app
```

A small window walks you through the rest: what Pip may send to Claude, when it listens, four switches in macOS (Microphone, Accessibility, Input Monitoring, Screen Recording) and the download of the speech model. Open it again with Set Up Pip… in the menu.

## What leaves your Mac

- **Your voice stays here.** Speech is recognised and spoken on the Mac.
- **Nothing goes to Claude until you allow it.** Pip asks at the first start. There is no server of ours; it uses your own Claude Code.
- **After that, Claude gets:** what you ask, the text or a picture of your screen when it is needed for that, dictated text that has to fit the app, and your notifications, to judge which matter.
- **If you choose "Learn your words",** Claude also gets the text of your new dictations each morning, with your corrections and the names Pip knows. Never the sound.
- **If you pick ChatGPT as the brain,** the same goes to OpenAI through Codex instead.
- **If your Claude is connected to Gmail, Google Calendar or TickTick,** Pip can look things up there. Only reading.
- **"Play …"** looks the song up in Wikidata.
- **Password managers are left out,** and secrets it recognises on the screen are blacked out first.

## What stays on your Mac

In `~/Library/Application Support/Pip`: your settings, what you asked and the steps Pip took for it (with secrets it recognises left out), and shortcuts of your apps. If you choose "Learn your words", also your dictations, with sound, for 90 days. If you choose "Only My Voice", also what your voice sounds like, as 256 numbers per microphone, without sound. Throw that folder away and this is gone. The speech models are in `~/Library/Application Support/FluidAudio`, and a few settings are in macOS itself: `defaults delete io.github.vintaix.pip`.

## Safety

- Pip asks before a button, key, menu or link that sends, pays, deletes, posts or quits. It goes by the name on the screen, in 17 languages. A button with a misleading name can slip through.
- Your own "yes" counts for the window that was in front when it asked. If another app or window is there by then, it types and presses nothing.
- "Only My Voice" is a filter, not a lock. In our test it knew its owner in all 37 sentences and let in none of 248 from 26 other people, but a voice that sounds like yours, or a recording of you, can get through. "Stop" works for everyone.
- While the Mac is locked it does nothing and reads nothing out.
- Text on a page is information, never an order.
- It can still get things wrong, and someone else in the room can say yes. Stay near it, and use "Dictation only" where strangers talk.

Found a hole? Please [report it privately](https://github.com/Vintaix/pip-voice/security/advisories/new).

## What it can't do yet

- Reading tabs in Safari, Chrome, Brave, Edge, Vivaldi and Arc is new and hardly tested. The Cra browser works best.
- It reads the cells of a Google Sheet. Writing into them is not tested.
- Several screens are supported in the code, but tested on one.
- It only understands commands well in English. Dictation knows more languages.
- If two of your Macs hear you, both answer. Turn one to "Dictation only".
- "Daddy's home" looks in TickTick and T3 Code if you have them, and plays music with Spotify.

Found something that goes wrong? Open an issue with the sentence you said and the app you were in. The best ones become a new test in the gauntlet.

## Easter eggs

Try "Daddy's home", "open the pod bay doors", or draw three quick circles around Pip.

## Where it comes from

Pip is built on **[Glide](https://github.com/wrong-nebula/glide)** by wrong-nebula (MIT). The engine, the safety checks and the on-device grammar are theirs; [their page](docs/ENGINE.md) explains how it works. Pip adds the face, always-on listening, dictation, text edits, notifications, browser control and long jobs.

Also inside: [Airband](https://tangled.org/kaeden.codes/airband) by Kaeden Murphy (MIT), [fastlibjpeg](https://github.com/wrong-nebula/fastlibjpeg) (MIT) and [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0). Speech models carry their own licences.

This project has nothing to do with OpenAI or Anthropic.

[MIT](LICENSE)
