# Bundled Speex 1.2.1

The Speex codec library from the official `Speex-1.2.1` release tag of
https://github.com/xiph/speex (commit 5dceaaf3e23ee7fd17c80cb5f02a838fd6c18e01), unmodified.
VoiceRemote uses it to decode the A1513 Siri Remote's microphone audio, so building needs no
Homebrew. Only the library sources are included (the `testenc*` programs and build files are not).
`config.h` and `speex/speex_config_types.h` replace what `./configure` would generate.

License: BSD-style, see `COPYING` (Xiph.org Foundation, Jean-Marc Valin and others).
