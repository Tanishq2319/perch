# Perch troubleshooting

Run `scripts/perch.sh check` first. Fix every `FIX` row before trying anything here.

| Symptom | Likely cause | What to do |
|---|---|---|
| Holding fn does nothing | Accessibility is off, or refers to an older build | System Settings > Privacy & Security > Accessibility. If Perch is already on, remove it with the minus button, add it again, then reopen Perch. Common after an update. |
| fn opens emoji, Apple dictation or switches language | The globe key has another job | System Settings > Keyboard > "Press globe key to" > Do Nothing. |
| It listens, but no words appear | Microphone or speech permission | Privacy & Security > Microphone, and Speech Recognition: turn Perch on. |
| Text appears but keeps the "um"s | Claude couldn't be reached, so Perch typed the raw words | Check that Claude Code is signed in, or that an API key is set in Perch's Settings. |
| "Claude isn't set up" | No Claude Code in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`, and no API key | Install Claude Code, or the user adds a key in Perch's Settings. |
| Text lands in the wrong place | Perch pastes wherever the cursor is | Click in the text field first, then hold fn. |
| Names are misspelled | Dictation doesn't know them | `scripts/perch.sh add words "Name"`. |
| Requests don't show in the notch | Approvals are off, or that session started before they were turned on | `scripts/perch.sh approvals on` with the user's consent, then start a new Claude Code session. |
| A question from Claude isn't in the notch | By design. Multiple-choice questions and plan approvals need more than yes or no | Answer in the terminal. |
| macOS says the app can't be opened | Perch isn't notarized by Apple | The user decides: Privacy & Security > Open Anyway. Don't remove the quarantine flag for them. |
| A site is reported down when it's up | It answered with a 5xx error or not at all, twice in a row, 2 minutes apart | Ask the user to open the address in a browser. If it loads there, the outage was short, or the site treats automatic checks differently. |
| No failed-deploy alerts | The Vercel CLI isn't installed or signed in | `vercel whoami`. |
| Now playing or brightness stopped after a macOS update | They use private macOS frameworks | Update Perch. If it persists, open an issue on its GitHub page. |

## Uninstall

1. `scripts/perch.sh approvals off`
2. Quit Perch from its gear menu.
3. After the user agrees, move `/Applications/Perch.app` and `~/Library/Application Support/Perch` to the Trash.
4. Leave `~/Perch Notes` alone. It holds the user's meeting notes.
