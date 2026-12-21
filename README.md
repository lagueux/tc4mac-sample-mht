# tc4mac MHT plugin (packer sample)

A [tc4mac](https://tc4mac.com) packer plugin for **MHTML** (`.mht`, `.mhtml`)
— a saved web page: the HTML plus every image and stylesheet it needs, in one
MIME document. That makes it an archive in every sense a file manager cares
about, and it needs no third-party code, which is why it is the packer sample.

It reads **and** writes, because a sample that only unpacks teaches the half
of the interface authors get right anyway.

## Build

```
swift build
swift test
```

The only dependency is
[tc4mac-plugin-sdk 3.0.0](https://github.com/lagueux/tc4mac-plugin-sdk/releases/tag/3.0.0).

## What to look at

- `main.swift` — the `PluginServer` entry point. The SDK owns framing, the
  handshake, concurrent dispatch, keep-alive, cancellation, and cleanup.
- `MhtPackerPlugin.swift` — the `WritablePackerPlugin` conformance: listing,
  extracting, packing, progress, and cancellation.
- `MhtArchive.swift` — the format itself: MIME parsing and building, kept
  pure so it is testable without any host.

Two details in the parser are load-bearing and covered by tests:

- The line break **before** a MIME boundary belongs to the boundary, not to
  the file. Keep it and every extracted file gains a stray newline.
- A part's `Content-Location` is stripped to a relative name, so a document
  claiming `../../etc/passwd` cannot write outside where it is extracted.

## Capabilities and host services

```swift
struct MhtPackerPlugin: WritablePackerPlugin
```

SDK 3 derives the `.create` capability from `WritablePackerPlugin`; plugins no
longer declare packer capability bits by hand. The MHT and MHTML extensions
still select this plugin. SDK 3 removed `canHandle(fileAt:)` and the old
content-detection capability, but this does not change tc4mac's behaviour:
the host never called that method and performs content detection itself.

Extraction and packing report progress through `PluginHostServices.progress`.
`PluginServer` emits those reports as keep-alive frames only when the host
grants that service. If a report returns `false`, or the host cancels the
request task, the plugin stops with `PluginError.cancelled`.

## Installing it

```
./make-plugin.sh
```

That builds `MHT.tc4mplugin`. In tc4mac open **Configuration ▸ Plugins ▸
Install…**, choose the bundle, then switch it on. `.mht` files then open in
a panel like any other archive, and the Pack dialog can create them.

## Licence

MIT. See `LICENSE`.
