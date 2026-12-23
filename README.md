<h1 align="center">Perch</h1>

<p align="center"><b>Your Mac's notch, finally useful.</b><br>
Dictation that types anywhere, Claude Code status and approvals, music, notes, files and more. Free and open source.</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple-silicon-black">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white">
  <a href="https://github.com/Tanishq2319/perch/releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/Tanishq2319/perch?label=download&color=brightgreen"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

<p align="center"><img src="docs/tour.gif" width="760" alt="Hovering over the notch opens a panel with music, Claude Code, notes, files, a timer and system stats"></p>

<p align="center"><a href="docs/perch-demo.mp4">Watch the full demo (1 minute)</a></p>

## Hold fn and talk

Perch types what you say wherever your cursor is. Speech is recognized on your Mac. Claude Haiku then removes the "um"s, follows your corrections ("Friday, no wait, Thursday") and turns spoken lists into real ones.

<p align="center"><img src="docs/dictate.gif" width="620" alt="Spoken words become a tidy message with a numbered list"></p>

| Hold | What happens |
|---|---|
| **fn** | Types what you say |
| **fn + shift** | Changes the selected text the way you ask |
| **fn + control** | Asks Claude, and shows the answer in the notch |
| **fn + option** | Saves a note |

Press Esc to cancel. If Claude can't be reached, Perch types the words as they were recognized.

<p align="center"><img src="docs/edit.gif" width="620" alt="Selected text is rewritten after saying: make this shorter and more polite"></p>
<p align="center"><img src="docs/ask.gif" width="620" alt="A spoken question is answered in the notch"></p>

## Built for Claude Code

See every session on your Mac: working, idle or waiting for you. When Claude needs permission, read the full command and click **Allow** or **Deny** without leaving what you're doing. Click a session to bring its terminal forward.

<p align="center"><img src="docs/approve.gif" width="760" alt="Approving a Claude Code command from the notch"></p>

## Everything else

- **Music:** artwork, controls and a seek bar for whatever is playing
- **Shelf:** drop files on the notch and they stay until you remove them. Drag them out one at a time or all at once, or send them with AirDrop
- **Clipboard history:** your last 20 copies, kept in memory only. Items that password managers mark as private are skipped
- **Notes**, spoken or typed
- **Calendar:** your next events
- **Meeting notes:** writes down both sides of a call and summarizes it with decisions and action items. Audio is never saved. Tell the people you're talking to first
- **Alerts:** tells you when one of your websites goes down or a Vercel deploy fails
- **Volume and brightness** shown in the notch
- **Focus timer, mirror, system stats and Bluetooth headphones**
- **A cat** that sleeps, works, dances to your music and panics at low battery

## Install

You need a MacBook with a notch and Apple silicon, on macOS 26 or later. The Claude features use **your own Claude account**, in either of two ways:

- **[Claude Code](https://claude.com/claude-code)**, signed in. Perch finds it by itself.
- **A [Claude API key](https://platform.claude.com/settings/keys)**, added in Perch's Settings. Anthropic bills its use to you. If you add a key, Perch uses it instead of Claude Code.

Everything else works without Claude. Session status and approvals need Claude Code.

**Quickest:** paste this in Terminal. It downloads the latest release, checks it and opens it ([read the script](install.sh)). Run it again to update.

```sh
curl -fsSL https://raw.githubusercontent.com/Tanishq2319/perch/main/install.sh | sh
```

**Or download it:** get [Perch.dmg](https://github.com/Tanishq2319/perch/releases/latest/download/Perch.dmg), open it and drag Perch to Applications. Perch isn't notarized by Apple yet, so macOS blocks it the first time. Try to open it once, then go to System Settings > Privacy & Security and click **Open Anyway**.

**Or build it yourself** with Xcode 26 or later:

```sh
git clone https://github.com/Tanishq2319/perch.git
cd perch
./build.sh --install
```

**Or let your AI agent do it:** the [Perch skill](skills/perch) teaches Claude Code and other agents to install, set up and fix Perch. Copy `skills/perch` into `~/.claude/skills`, then ask "set up Perch".

### First steps

1. Allow **Accessibility** when macOS asks. Perch needs it to notice the fn key and to paste.
2. In System Settings > Keyboard, set **Press 🌐 key to** to **Do Nothing**, so fn doesn't also open something else.
3. Move the pointer to the notch and click the gear for **Settings**. Add names that dictation should spell correctly, websites to watch, and turn on Claude Code approvals.

After an update, macOS may ask for Accessibility again. If fn stops working, remove Perch from that list and add it back.

macOS asks for the microphone, calendar, camera and system audio only when you first use something that needs them.

<details>
<summary><b>Keep permissions when you rebuild</b></summary>

Without a signing certificate, macOS treats each build as a new app and forgets its permissions. If you have a free Apple Development certificate (Xcode > Settings > Accounts), find its hash and save it. Git ignores the `Local` folder.

```sh
security find-identity -v -p codesigning
mkdir -p Local && echo YOUR_HASH > Local/signing-id
```
</details>

<details>
<summary><b>Uninstall</b></summary>

Turn off Claude Code approvals in Settings first, which removes the hook. Then quit Perch from the gear menu and delete `/Applications/Perch.app` and `~/Library/Application Support/Perch`. Meeting notes stay in `~/Perch Notes`.
</details>

## Privacy

- Perch has no analytics, no account and no server.
- Speech is turned into text on your Mac. The audio is not saved or uploaded.
- The **text** of dictations, notes, questions, selected text you edit and meeting transcripts is sent to Claude through your own Claude Code login or API key, and counts toward your usage.
- An API key is kept in your Mac's keychain and only sent to Anthropic.
- To set the right tone, Perch works out what kind of app you're typing in. Only a word like "chat" or "email" is sent, never the app's name or window title.
- Session status is read from `~/.claude/sessions`. Approvals add one hook to `~/.claude/settings.json`, only when you turn them on. Perch saves a backup first, and you always click Allow or Deny yourself.

## How it works

Perch is plain Swift, SwiftUI and AppKit, with no dependencies and no Xcode project.

| File | What it does |
|---|---|
| `Notch.swift`, `Views.swift` | The panel, its shape and its tabs |
| `Dictation.swift`, `Haiku.swift`, `APIKey.swift` | fn key, on-device speech, clean-up and pasting |
| `Claude.swift`, `Approvals.swift` | Session status and permission requests |
| `Media.swift`, `Helper/` | Now playing, for any app |
| `Meeting.swift` | System audio and meeting notes |
| `Shelf.swift`, `Clips.swift`, `HUD.swift`, `Alerts.swift` | Files, clipboard and notes, volume and brightness, alerts |

Now playing and brightness rely on private macOS frameworks, so a macOS update could break them, and Perch can't be in the App Store.

**Add your own alerts:** put a Swift file in `Local/` with a function `@MainActor func localAlertSources() -> [AlertSource]`. `build.sh` compiles it in, and git ignores it.

**Handy while developing:** `Perch --pin notes` keeps a tab open, and `Perch --polish "some text"` prints the cleaned-up version.

## Contributing

Bug reports, ideas and pull requests are welcome. Some good places to start:

- Support for Macs without a notch
- Automatic updates
- More coding agents next to Claude Code
- More pets

If Perch makes your notch useful, a ⭐ helps other people find it.

## License

[MIT](LICENSE). Perch is an independent project, not affiliated with Anthropic or Apple.
