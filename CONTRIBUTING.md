# Contributing

For anything larger than a small fix, please open an issue first so we can agree on the approach.

## Before you send a pull request

- Run `swift test` in `Packages/FennyKit`, and `./build.sh` in the root.
- Add a test for a bug fix when the logic can be tested without a microphone or a model.
- MLX needs Metal shaders, which `swift test` doesn't build. Test recognition with
  [whisper-mlx-cli](Packages/FennyKit/Sources/whisper-mlx-cli/README.md).

## Building and testing

[Build the app](README.md#build-from-source) first. To check that it starts, without a microphone or speech model, run it
with a mock. It quits by itself:

```sh
build/DerivedData/Build/Products/Release/Fenny.app/Contents/MacOS/Fenny -FennySmokeTest 6
```

The full test run takes a few minutes. This covers most of the logic in seconds:

```sh
cd Packages/FennyKit
swift test --filter FennyCoreTests
```

**If macOS asks for permissions after every rebuild**, sign the build with your own Apple Development certificate. Xcode
creates one when you add your Apple Account. Find its 40-character ID:

```sh
security find-identity -v -p codesigning
```

Put it in a file named `local.build-settings` in the root. Git ignores the file.

```
FENNY_SIGN_IDENTITY=<certificate ID>
```

After setup, your build also adds itself to login items. You can turn that off in Settings › General.

## Rules for the code

- **Privacy comes first.** Never log, store or send audio, dictated text, vocabulary, app names or file paths outside
  the features that exist for it. New network requests need discussion in an issue first.
- **Two interface languages.** Strings are written in Russian in the code, with English in
  `App/Resources/Localizable.xcstrings`. If you don't speak Russian, say so in the pull request and we'll help.
- **Comments are in English.** Swift 6 strict concurrency stays on.

## Bug reports

Include your macOS version, Mac model and Fenny version. Please don't paste anything private that you dictated.
