# kownload 2.0.5

**A download manager that lives in your Mac’s menu bar.** Press **⌃⌥D**, paste a link and hit Return. Close the panel and keep working.

[Download for Apple Silicon](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-v2.0.5-macos-arm64.dmg) · [Watch the 21-second demo](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.0/kownload-2.0.0.mp4) · [Release notes](https://github.com/kbwumin13-sudo/kownload/releases/tag/v2.0.5) · [简体中文](README.md)

**2.0.5 improves recovery after a single BT source disconnects.** In controlled 32–64 MiB transfers, median time to verified completion fell from 4.12 s to 2.05 s. The built-in engine remains the default. For a public v1 magnet without trackers, you can explicitly opt into a separately installed qBittorrent 5.2.3. It runs one task at a time without an app proxy and stops when the download finishes. [Measurements and limitations](docs/performance-2.0.5.md)

<a href="https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.0/kownload-2.0.0.mp4"><img src="docs/images/kownload-motion.webp" width="100%" alt="The BitTorrent inspector fills in verified pieces, then turns green on completion."></a>

The demo uses the 2.0.0 Flutter components with sample tasks. The rates shown are illustrative. The macOS interface includes Chinese labels.

## From a link to a file

- Paste HTTP(S), magnet or ED2K links, or drop torrent files from Finder. Preview a batch and select just the files you want. If a magnet stalls while fetching metadata, supply the matching torrent without starting over.
- Open the inspector with **⌥⌘I**. See HTTP byte ranges or verified BitTorrent pieces. When positions are unavailable, the view labels the estimate. Use **⌘F** to search, then press Space to preview a completed local file.
- Preview media formats before downloading. Web media requires yt-dlp, FFmpeg and Node.js. Live streams and DRM-protected media are unsupported.
- Select cloud files across folders and review the selection before submitting it. Baidu and Quark have been tested with real accounts. Seven other integrations have controlled API tests. Temporary cloud copies require separate consent.

## Install or update

Requires macOS 12 or later on Apple Silicon. Quit the previous version and drag kownload.app from the DMG into Applications. Keep your existing data folder. This release is ad-hoc signed and has not been notarized by Apple. macOS may ask for confirmation in Privacy & Security. If Keychain access changes after an upgrade, reconnect the original cloud account.

[Chrome and Edge helper](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-browser-helper-0.6.1-2.0.5.zip) · [Checksums](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/SHA256SUMS.txt) · [Corresponding source](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-v2.0.5-source.tar.gz) · [MCP helper](cmd/kownload-mcp/README.md) · [Report an issue](https://github.com/kbwumin13-sudo/kownload/issues)

Based on [Gopeed](https://github.com/GopeedLab/gopeed) v1.9.3. kownload uses its own version numbers starting at 2.0.0. [GPL-3.0](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
