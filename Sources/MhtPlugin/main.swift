import TCPluginSDK

// The SDK owns framing, the hello handshake, concurrent dispatch, negotiated
// keep-alives, cancellation, and cleanup. The sample only implements MHTML.
await PluginServer(
    id: "com.tc4mac.sample.mht",
    displayName: "MHTML archives (sample)",
    packer: MhtPackerPlugin()
).run()
