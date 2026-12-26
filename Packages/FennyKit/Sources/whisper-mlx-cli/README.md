# whisper-mlx-cli — harness for FennyWhisperMLX (Whisper on MLX Swift)

MLX loads its Metal shader library from a resource bundle, so plain `swift build` / `swift run`
dies with "Failed to load the default metallib". Build with **xcodebuild**:

```sh
cd Packages/FennyKit
xcodebuild -scheme whisper-mlx-cli -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /tmp/fenny-whisper-dd \
  -skipMacroValidation -skipPackagePluginValidation build

CLI=/tmp/fenny-whisper-dd/Build/Products/Release/whisper-mlx-cli
```

Use Release (Debug is noticeably slower for MLX). The product dir also contains
`mlx-swift_Cmlx.bundle` (metallib) and `FennyKit_FennyWhisperMLX.bundle` (tokenizer + mel filters);
keep the binary next to them.

## Commands

```sh
$CLI list                                # catalog + installed models
$CLI download [model-id]                 # → ~/Library/Application Support/Fenny/Models/mlx-whisper/<org>/<name>
$CLI import ~/models/whisper-large-v3-turbo   # install a local checkpoint without network (APFS clone)
$CLI delete <model-id>
$CLI transcribe file.wav --lang ru --glossary --repeat 3      # per-stage timings, RSS
$CLI eval manifest.json --name mlxs_ru_ruprompt --lang ru --vocab-file terms.txt --no-prioritize
$CLI tokens "text"                       # token ids + roundtrip (tokenizer debugging)
$CLI mel file.wav out.bin                # log-mel float32 [frames,128] for comparison with Python
$CLI voicing a.wav b.wav                 # VoicingDetector verdict (does the output filter see a voice?)
# transcribe while recording: plays the file in real time, polls prefetch every 0.5 s like DictationController,
# reports time from the end of the audio to the final text; --mode oneshot --off = today's path, for comparison
$CLI stream file.wav --mode incremental --lang auto --glossary --repeat 3 [--text-out f] [--poll 0.5]
$CLI stream file.wav --mode oneshot --off --lang auto --glossary --repeat 3
```

Common flags: `--model <id>` (default `mlx-community/whisper-large-v3-turbo-8bit`), `--model-dir <path>`
(load any local checkpoint directory, fp16 or quantized, no model manager), `--lang auto|en|es|de|fr|pt|ru` (default auto),
`--vocab "a,b"`, `--vocab-file f`, `--glossary` (the app's built-in developer glossary), `--no-prompt`,
`--no-prioritize` (keep vocabulary order), `--max-prompt N`, `--no-fallback` (pure greedy),
`--no-gate` (disable the RMS silence gate and the no-speech probability gate), `--no-trim` (keep
leading/trailing silence; by default `SpeechTrimmer` cuts it before decoding), `--raw` (skip the
hallucination filter), `--quiet`, `--limit N`, `--out-dir dir` (default `bench-results`).

Memory flags: `--mem` (print phys_footprint / RSS / MLX active, cache and
peak before load, after warm-up and after every pass), `--cache-limit <MB>|default` (MLX buffer-cache limit;
the module's default is 0), `--keep-cache` (do not clear the cache after each pass), `--encoder-eval-every N`
(sync the encoder graph every N blocks; default 4, 0 = one lazy graph), `--quantize all|encoder|decoder:<bits>`
(quantize an fp16 checkpoint in memory after loading, e.g. to try a mixed-precision split).

`eval` writes one JSON file per subset to `<out-dir>/<name>/`.
Latency numbers are only meaningful when no other MLX / WhisperKit job is using the GPU.
