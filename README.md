# Claudedive

A Mac app, in the menu bar and the Dock, for using your computer by asking. Say or type a task and
Claude does it with the mouse and keyboard, while a bar at the top of the screen shows what it is doing
and a coral ring shows where.

Not affiliated with or endorsed by Anthropic or OpenAI.

**Status: early.** It drives your real Mac, has been built and used on one machine (macOS 26), and
several parts (multi-display capture, voice, taking over mid-task) have had little or no real use.

## What it does

- Voice or typed tasks, with corrections while it works
- "Show me how…" draws circles, boxes, arrows and labels instead of clicking
- Sees and controls every attached display
- Pauses when you touch the mouse or keyboard, then carries on
- Asks before the consequential actions it can recognise
- Keeps the conversation across restarts

## Requirements

- macOS 14 or later
- Swift 6 or later with the macOS 15 SDK to build, as in the Command Line Tools for Xcode 16 (no Xcode
  needed)
- An Anthropic API key (see [Credentials](#credentials))
- macOS 14.2 or later to approve a prompt by voice

## Build and run

```bash
swift run claudedive-check
```

```bash
scripts/build-app.sh && open build/Claudedive.app
```

First launch:

1. Grant **Screen Recording** and **Accessibility** (the bar has a button), then relaunch.
2. For voice, turn on **Dictation** (System Settings, Keyboard). Apple's speech recognition needs it.
   The first time you turn voice on, allow the Microphone and Speech Recognition prompts.
3. Add your API key with **Set API Key…** in the menu bar.

macOS ties the grants to the app's signature. Without a certificate the build is ad-hoc signed, so
every rebuild looks like a new app, even though System Settings still shows the old one as allowed.
Clear the stale entries with `tccutil reset All dev.claudedive.app`. To stop it happening, create a
code signing certificate named `Claudedive Local` (Keychain Access, Certificate Assistant) and
rebuild; the build script picks it up.

## Credentials

**API key (recommended).** Saved in your login Keychain with **Set API Key…**. Without one, the app
uses `ANTHROPIC_API_KEY`, then an `ant auth login` sign-in. An app opened from Finder or with `open`
doesn't get your shell's variables.

**Claude Code CLI (off by default).** If the `claude` command line tool is installed, you can turn on
**Use My Claude Login (CLI)** in the menu to have the app run it under your own login. Anthropic's
[documentation](https://code.claude.com/docs/en/legal-and-compliance) says third-party products may
not offer claude.ai login or route requests through subscription plans without approval. Treat this
mode as something for your own local experiments, check the current terms before relying on it, and
do not ship it to others.

In this mode the CLI gets no built-in tools and none of your settings, hooks or memory files. It
reaches the Mac only through a private socket that accepts Claudedive's own child processes, and
every action passes the same checks as below.

## Use

| | |
|---|---|
| Voice on / off | ⌃⌥Space, or the mic button |
| Stop | Esc twice, ⌃⌥., the Stop button, or say "stop" |
| Take over | move the mouse and it pauses, then carries on; click or type and it looks again first |
| Correct it mid-task | type or talk while it runs |
| "Show me how…" | it circles, boxes, points or labels instead of clicking |
| Text size, model, effort | the row under the status line (starts on Opus 5.6, Quick) |
| Conversation | scroll in the bar |
| Move the bar | drag it; it opens there next time |
| Resize the bar | drag its bottom-right corner; double-click the corner for the usual size |
| Compact | the arrows button in the bar; it shows the status, latest reply and message field |
| Mic off by voice | say "stop listening" or "mute" |
| Faster start | **Send Screen With Each Task** in the menu (off by default) sends a picture of the screen with each new request, so Claude can act without asking for one. It goes even with questions that need no screen, and on-screen text then reaches Claude inside your message, where a planted instruction is harder to tell from yours |
| Side talk | talk to a pet or a person is ignored and shown as "Not for me"; **Ignore Side Talk** in the menu turns this off. A small model judges each spoken line, so it can be wrong; "stop listening", "stop" during a task and, while a prompt is up, "no" and approvals are never judged |
| Reply with the bar closed | the bar comes back when a task ends |
| New conversation | **Start fresh** in the bar or the menu |
| Action speed, instructions, spoken replies | menu bar icon |

While voice is on it listens until you turn it off: 2.5 seconds of quiet sends what you said.
Anything it hears counts, including other people, calls and videos, so turn it off around them, and
use headphones if the Mac is playing sound. It records from the Mac's input device, unless that is a
Bluetooth one and a wired microphone is there: then it takes the wired one you used last, or else the
built-in one, or else a USB or other wired one. The menu bar icon gains a microphone while it is on.
It starts off after a relaunch. Saying "no" turns down an approval. Saying "yes", "approved",
"go ahead" or "allow" approves one only after you turn on **Allow by
Voice** on the approval card or in the menu (off by default), and then only while the prompt is showing, for a short answer on its
own, and not while the Mac is playing sound through anything but headphones. **It can't tell voices apart**, so anyone the microphone
hears can approve a send or a delete.
While a prompt is up you can still talk or type: anything other than an approval leaves the action
undone and goes straight to Claude, except speech judged to be side talk, which leaves the prompt up.
Typed approvals work without **Allow by Voice**. The prompt is never read aloud. Spoken commands and
approvals are recognised in English only.
Spoken replies are off unless you check **Speak Replies** in the menu; it stops listening while it
talks.

It starts on the display under your pointer and can switch to any other. It sees one display at a
time, or small pictures of all of them, and cannot drag from one display to another.

## What it asks before doing

Messages typed into Claude's own message box (the desktop app or claude.ai) go without asking.
The app asks before:

- anything that reaches a person: Send, Comment or Post buttons, send shortcuts, Return in chat apps
- Submit, Publish, Merge, Deploy, Unsubscribe, Buy, Pay, Delete, Trash, Remove, Discard, Share,
  Install, sign out, Confirm, Subscribe, Invite, Revoke, Move to Bin and Book now
- Allow or Approve buttons, and any keystroke while Claude shows a permission prompt
- changes in System Settings outside harmless panes such as Appearance or Sound
- Return or paste in Terminal, iTerm2, Warp, Ghostty, kitty or Alacritty, or in a box labelled as a
  terminal, such as the one in VS Code
- Return in a web page's one-line field, which may submit a form, and Delete on a selected item in
  Mail, Messages, Photos or Notes
- clicking, typing, or pressing Return, Space or Delete in a window that shows Claudedive nothing about
  what is in it

Return onto a risky button, including a dialog's default button, asks too. The approval card shows
the window and, for typing and key presses, the text about to go out. For a click it shows the button
and window, not the message. Turning something down also drops the actions sent with it.

It refuses to type into password fields and stops if one takes the focus part-way through, and it
may not press its own shortcuts. While you have a half-typed message in the bar it waits, so your
correction is read first. The model is also told to ask before other consequential actions.

**These checks can miss things.** They rely on accessibility labels, English wording and known app
IDs. In particular:

- A window that describes only some of what is in it, such as a canvas beside a toolbar, is judged on
  the part it describes.
- A terminal whose box isn't labelled as one is not treated as a terminal.
- In a chat app or site it doesn't know, Return is asked about only when the box is labelled for
  messages.
- A message to a Claude session can make it run whatever that session's permissions allow.

Watch it while it works, and close anything you would not want it to see.

## Your data

- Screenshots are sent to Anthropic.
- With voice on and **Ignore Side Talk** on (the default), what the microphone hears is also sent to
  Anthropic as text to decide who it was for, including lines it then ignores. Short commands such as
  "stop listening" are handled on the Mac.
- Speech is recognised on the Mac when macOS supports it for your language.
- The bar's history, ignored lines included, is kept in
  `~/Library/Application Support/Claudedive/history.json`.
- A `handoff.md` file in that folder is shown in the bar at the next launch and sent to Claude with
  your next task, then renamed to `handoff-delivered.md`.
- In CLI mode, token counts (no content) are kept for 8 days in `usage.jsonl` in the same folder.
- In CLI mode the CLI saves conversations, screenshots included, under `~/.claude/projects` so they
  can be resumed. Claudedive deletes its earlier
  conversations there, and the separate picture files, at launch and after each task. The logs of the
  current conversation and the one before it, screenshots included, stay until newer ones replace
  them. **Start fresh** doesn't remove the conversation you just left.
- A restart brings the conversation back but does not continue a half-done task; say "continue".
- Old screenshots are re-read on every step. In CLI mode, once a conversation passes about 50,000
  tokens the next task starts a new one with a short text recap.

## Limits

- Shortcuts assume a US keyboard layout.
- A task stops after 60 steps over the API. CLI mode has no step limit.
- ⌃⌥Space is also macOS's "next input source" shortcut. If you use several input sources, turn that
  one off.
- Over the API, screenshots can't be trimmed from a conversation, so a very long task restarts with a
  recap.

## Layout

- `Sources/ClaudediveCore`: actions, safety rules, API streaming, CLI bridge, agent loop, side-talk
  filter, history (no UI)
- `Sources/Claudedive`: capture, input, voice, hotkeys, bar and overlay
- `Sources/claudedive-check`: checks for the core. `--live` also tests the real CLI against pretend
  screens, which spends your plan or API usage
- `scripts`: builds the app bundle and draws its icon

## License

[MIT](LICENSE)
