---
name: perch
description: Guides installing, sets up, checks and fixes Perch, the free open-source app that puts voice dictation, Claude Code approvals, files, notes and music in a MacBook's notch. Use when the user mentions Perch or the notch app, wants to dictate by holding fn, wants to approve Claude Code permission requests from the notch, wants dictation to learn names, wants website-down alerts in the notch, or says any of these stopped working.
version: 1.1
license: MIT
compatibility: macOS 26 or later on a MacBook with a notch and Apple silicon. Needs a terminal.
---

# Perch

Perch is a native Mac app. Source and releases: https://github.com/Tanishq2319/perch (MIT). This skill gets it running and keeps it working. It doesn't replace the app: you can't see the notch or hold the fn key, so ask the user to try things and tell you what happened.

`scripts/perch.sh` is in this skill's folder. Run it as shipped, with its full path.

## Start here

```sh
sh scripts/perch.sh check
```

It changes nothing. `FIX` must be fixed, `look` may need attention, `ok` and `info` are fine. Then go to the part that fits.

## Install or update

This skill doesn't download or install anything. The user installs the app, and you check the result.

1. If the chip or macOS row says `FIX`, stop. Perch won't run on this Mac.
2. Ask the user to download `Perch.dmg` for version 1.1 from its release page: https://github.com/Tanishq2319/perch/releases/tag/v1.1
3. Before they open it, check the file they downloaded (change the path if it's somewhere else):

```sh
shasum -a 256 ~/Downloads/Perch.dmg
```

It must be exactly `26c51602e8497defce9d18d8af20f404aadd846c5fdaba848975c47709cb1b4f`. If it isn't, tell the user not to open it. This checksum is only for version 1.1. For a later release, compare with `SHA256SUMS.txt` on that release's page.

4. Walk the user through what only they can do:
   - Quit Perch first if an older version is running. Open the DMG and drag Perch to Applications.
   - Open Perch. It isn't notarized by Apple, so macOS blocks it the first time. If they're happy to go on, they click **Open Anyway** in System Settings > Privacy & Security.
   - Allow **Accessibility** when macOS asks. Perch needs it to notice fn and to paste.
   - System Settings > Keyboard > "Press globe key to" > **Do Nothing**.
   - Click in any text field, hold **fn**, speak, let go. Allow the microphone.
5. Run the check again and ask whether their words appeared.

## Set up

Perch must be installed first. If the check says `FIX installed`, go back to the install steps.

| The user wants | Do this |
|---|---|
| Names spelled correctly | `sh scripts/perch.sh add words "Aanya" "Kubernetes"` |
| Alerts when a site goes down | `sh scripts/perch.sh add sites "https://example.com"` |
| To see or undo those | `show words`, `remove words "Aanya"` (same for `sites`) |
| Allow and Deny in the notch | `sh scripts/perch.sh approvals on` |
| Open at login, the cat, clipboard history, volume display | Move the pointer to the notch, click the gear |

Changes restart Perch, which clears its clipboard history. Say so first.

For names, offer to look through the current project for people, products and terms that dictation would get wrong. Show the list and add only what the user picks.

**Approvals:** this adds one hook to `~/.claude/settings.json`; Perch saves a backup first. Get a clear yes before turning it on. It applies to Claude Code sessions started afterwards. The terminal prompt keeps working too.

## Shortcuts to teach

| Hold | What happens |
|---|---|
| fn | Types what you say, tidied up |
| fn + shift | Changes the selected text the way you ask |
| fn + control | Asks Claude and shows the answer in the notch |
| fn + option | Saves a note |

Esc cancels. Files dropped on the notch stay there until dragged out or cleared.

## Something is broken

Run the check, then read `references/troubleshooting.md` and find the symptom. Change one thing at a time and have the user test after each.

## Rules

- Never answer a permission request for the user. Don't write to `~/Library/Application Support/Perch/approvals`, not even to test.
- Never ask for an API key in the chat. The user types it into Perch's Settings, which keeps it in the keychain.
- Don't change macOS privacy permissions or remove quarantine flags. Tell the user where to click.
- Be straight about privacy when asked. Speech becomes text on the Mac. The text of dictations, questions, notes, edited selections and meeting transcripts goes to Claude through the user's own account and counts toward their usage.
- Before meeting notes, remind the user to tell the other people on the call.
