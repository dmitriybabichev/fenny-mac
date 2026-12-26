<p align="center"><img src="docs/images/icon.png" width="128" alt="Fenny app icon"></p>

# Fenny

Voice dictation for Mac. Hold <kbd>fn</kbd>, talk, release: the text appears at your cursor, in any app.
Speech is recognized on your Mac with Whisper, so it works offline and your audio and text never leave the computer.

**[Download Fenny](https://fenny.app/?utm_source=github)** · free, no account · macOS 14+, Apple Silicon

![Animation: hold fn, say a task with a few "um"s, and clean text appears in the coding agent's prompt](docs/images/demo.gif)

## Why another dictation app?

Yes, there are already plenty. Some are paid, some send your voice to the cloud, and some I just didn't enjoy using. I
wanted one that is free, fast and pleasant to use, and that recognizes speech only on my Mac. So I built it for myself, and
now I'm sharing it.

## What it does

- **Works wherever you type.** Terminals, editors, browsers, chats. Handy for long prompts in Claude Code, Cursor or Codex.
- **Transcribes while you talk**, so the text is ready soon after you release the key.
- **Six languages:** English, Spanish, German, French, Portuguese and Russian. Pick several, and Fenny detects which one you speak.
- **A vocabulary that learns.** Add names and terms, or fix a word right after dictating and press Enter.
- **Clean text.** Fillers, repeats and false starts are removed by plain rules, not by a language model.
- **Easy to undo.** Bring back a cancelled dictation, or paste the last one again with <kbd>⌃⌥V</kbd>.

Double-tap the key to dictate hands-free. If <kbd>fn</kbd> is taken, use the right <kbd>⌥</kbd> or right <kbd>⌘</kbd>.

Fenny only does live dictation. It doesn't transcribe audio files.

<p>
  <img src="docs/images/vocabulary.png" width="49%" alt="Vocabulary: terms and how they sound">
  <img src="docs/images/history.png" width="49%" alt="History: recent dictations, kept only on this Mac">
</p>

## Privacy

Audio, dictated text, history, vocabulary and app names never leave your Mac. The official build goes online for:

1. **The speech model**, about 0.9 GB, downloaded once from Hugging Face.
2. **Update checks**, once a day. Installing always asks first.
3. **Usage statistics and crash reports.** Daily totals such as the number of dictations, with a random install ID.
   Setup asks about this with "Yes" preselected, and you can turn it off at any time in Settings › About.
   Every field is listed in [docs/telemetry.md](docs/telemetry.md).

**Builds from source** have no statistics or update address, so only the model download remains.

Fenny needs two permissions: Microphone, to hear you, and Accessibility, to notice the key and insert text. After
inserting text, it also reads the focused field for up to a minute to learn your corrections. That stays in memory,
and you can turn it off in Settings › Vocabulary.

## Build from source

You need an Apple Silicon Mac, Xcode with Swift 6.3 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain   # once, if you don't have it yet
git clone https://github.com/dmitriybabichev/fenny-mac.git
cd fenny-mac
./build.sh
open build/DerivedData/Build/Products/Release/Fenny.app
```

Your build keeps its own settings and speech model, separate from the official app. Quit the official Fenny while you use
it, or both will react to the same key.

Tests, signing and other details are in [CONTRIBUTING.md](CONTRIBUTING.md).

## How the code is organized

| Path | What's there |
|---|---|
| `App/` | The SwiftUI app: menu bar, indicator, onboarding, settings |
| `Packages/FennyKit/Sources/FennyCore` | Dictation logic, text cleanup, vocabulary, history |
| `Packages/FennyKit/Sources/FennyAudio` | Recording |
| `Packages/FennyKit/Sources/FennySystem` | Hotkey, text insertion, permissions |
| `Packages/FennyKit/Sources/FennyWhisperMLX` | Whisper on [MLX Swift](https://github.com/ml-explore/mlx-swift) |
| `Packages/FennyKit/Sources/whisper-mlx-cli` | Command-line tool for testing recognition |

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems
[privately](SECURITY.md).

## License

The code is under the [MIT License](LICENSE). Third-party components are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The license doesn't cover the Fenny name, icon and fox mark. If you distribute your own version, give it another
name, icon and bundle ID (`FENNY_BUNDLE_ID` in `project.yml`), and use your own update feed and signing key.
