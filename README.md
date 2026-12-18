<img src="assets/brand/readme-header.png" alt="Kiku recording in the macOS menu bar, above a transcript open in TextEdit">

# <img src="assets/brand/logo.svg" width="26" alt=""> Kiku

*Kiku (聞く) is Japanese for "to listen".* · [Website](https://ashish16052.github.io/kiku)

A menu bar app for macOS 15+ on Apple Silicon. It records meetings (system audio and your microphone), transcribes them on your Mac with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) using Metal, and saves each transcript as a Markdown file.

- **Works offline.** The network is used once, to download the Whisper model, and the file is checked against its SHA-256.
- **Records online and in-person meetings.** System audio is captured with a Core Audio process tap (no Screen Recording permission needed) and mixed with the microphone.
- **Doesn't lose recordings.** Raw audio stays in `~/Library/Application Support/Kiku/Pending` until its transcript is written. If the app crashes, quits mid-recording or fails to transcribe, the recording is transcribed again the next time the app starts.

## Install

Requires an Apple Silicon Mac with macOS 15+.

1. Download `Kiku-<version>.dmg` from the [latest release](https://github.com/ashish16052/kiku/releases/latest).
2. Open it and drag **Kiku** into **Applications**.
3. If macOS says it can't verify the app (releases without notarization), right-click Kiku in Applications, choose **Open**, then **Open** again. You only need to do this once.

No developer tools needed. To update, download the newer DMG and replace the app.

### Build from source

Needs the Xcode Command Line Tools. Paste into Terminal:

```bash
git clone https://github.com/ashish16052/kiku.git ~/kiku && cd ~/kiku
./scripts/build.sh && ditto build/Kiku.app /Applications/Kiku.app && open /Applications/Kiku.app
```

If macOS asks to install developer tools, click **Install**, then run the commands again. To update, run `git pull` in `~/kiku` and repeat the last line.

## Getting started

Click the Kiku icon in the menu bar and choose **Start Recording**, or press ⇧⌘6 from any app. The elapsed time shows in the menu bar while you record.

<img width="446" height="191" alt="image" src="https://github.com/user-attachments/assets/25241890-418c-4eba-bc25-06f5e1485133" />

Choose **Stop Recording** and the transcript appears in `~/Documents/Kiku/`, e.g. `2026-12-02 14-03-10 Kiku.md`.

<img width="1032" height="548" alt="image" src="https://github.com/user-attachments/assets/3739dc0a-4039-4975-bb6d-897cce1ec1a2" />

Settings: model (Base / Small / Large v3 Turbo, the default), language (auto or English), label speakers in calls (off by default), keep audio as `.m4a`, launch at login, and transcripts folder.

**Label Speakers in Calls** marks each line **Me** or **Others**, depending on whether the call was playing speech at that moment. In-person meetings, where the Mac plays no speech, have no labels.

The first recording asks for **Microphone** and **System Audio Recording** permission. If you deny system audio, that track is recorded as silence. You can change either in System Settings › Privacy & Security.

## Ways to use Kiku

- **Catch up on a call.** Ask ChatGPT or Claude *"What was decided?"*
- **Remember in-person conversations.** Your microphone picks up the room.
- **Think out loud.** Turn rambling into notes or a first draft.
- **Find something said weeks ago.** Spotlight searches inside transcripts.
- **Get a weekly overview.** Point a scheduled agent task at the folder.

## Development

`./scripts/build.sh` builds `build/Kiku.app`, ad-hoc signed for your own Mac. It needs only the Xcode Command Line Tools (Swift 6). `./scripts/build.sh dmg` also builds `build/Kiku-1.0.0.dmg`.

<details>
<summary>Signed and notarized release (Developer ID)</summary>

```bash
xcrun notarytool store-credentials notary --apple-id you@example.com --team-id TEAMID   # once

BUNDLE_ID=io.github.ashish16052.Kiku VERSION=1.0.0 \
SIGN_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=notary \
./scripts/build.sh dmg
```

This signs with hardened runtime, notarizes the DMG and staples the ticket. Set your own `BUNDLE_ID` before the first release, because macOS ties permissions to it.

</details>

**Releases:** push a tag (`git tag v1.1.0 && git push origin v1.1.0`) and the [Release workflow](.github/workflows/release.yml) builds the DMG and attaches it to a GitHub release. It signs and notarizes when the repo has the `DEVELOPER_ID_CERT_P12`, `DEVELOPER_ID_CERT_PASSWORD`, `SIGN_ID`, `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD` secrets; otherwise the DMG is ad-hoc signed. Setup steps and known blockers are in [RELEASING.md](RELEASING.md).

### Layout

| File | Purpose |
| --- | --- |
| `Sources/Kiku/App.swift` | Menu bar UI, settings, recording → transcription queue, Markdown output |
| `Sources/Kiku/Recorder.swift` | Microphone (AVAudioEngine) and system audio (Core Audio tap) → time-aligned CAF files |
| `Sources/Kiku/Transcriber.swift` | Mix to 16 kHz mono, run whisper.cpp, export `.m4a` |
| `Sources/Kiku/Speakers.swift` | Label each segment Me or Others from the system track |
| `Sources/Kiku/Models.swift` | Model list, download and checksum check, app paths |
| `scripts/make-icons.swift` | Draws every icon (app, menu bar, web, GitHub) from one vector mark → `Resources/`, `assets/brand/` |
| `scripts/build.sh` | Bundle, embed `whisper.framework`, sign, DMG, notarize |
