import Foundation
import TCPluginSDK
import Testing

/// Drives the built plugin executable over the same pipe protocol tc4mac uses.
private final class ChildPluginClient: @unchecked Sendable {
    private let hostToPlugin = Pipe()
    private let pluginToHost = Pipe()
    private let readQueue = DispatchQueue(label: "tc4mac.sample-mht.integration")

    init() {
        _ = fcntl(hostToPlugin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    func launch(_ executable: URL) throws -> Process {
        let process = Process()
        process.executableURL = executable
        process.standardInput = hostToPlugin
        process.standardOutput = pluginToHost
        try process.run()
        try hostToPlugin.fileHandleForReading.close()
        try pluginToHost.fileHandleForWriting.close()
        return process
    }

    func send<T: Encodable>(id: Int, method: String, value: T) throws {
        let request = PluginWire.Request(
            id: id, method: method, payload: try PluginWire.encode(value))
        let frame = try PluginWire.checkedFrame(try PluginWire.encode(request))
        try hostToPlugin.fileHandleForWriting.write(contentsOf: frame)
    }

    func readResponse() async throws -> PluginWire.Response? {
        guard let frame = try await nextFrame() else { return nil }
        return try PluginWire.decode(PluginWire.Response.self, from: frame)
    }

    func readAllResponses(for id: Int) async throws -> [PluginWire.Response] {
        var responses: [PluginWire.Response] = []
        while let response = try await readResponse() {
            guard response.id == id else { continue }
            responses.append(response)
            if response.isFinal { break }
        }
        return responses
    }

    func stop(_ process: Process) {
        try? hostToPlugin.fileHandleForWriting.close()
        process.waitUntilExit()
        try? pluginToHost.fileHandleForReading.close()
    }

    private func nextFrame() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    guard let header = try self.readExact(4, allowCleanEnd: true) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let length = try PluginWire.frameLength(header)
                    guard let body = try self.readExact(length, allowCleanEnd: false) else {
                        throw PluginError.failed("truncated response frame")
                    }
                    continuation.resume(returning: body)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func readExact(_ count: Int, allowCleanEnd: Bool) throws -> Data? {
        var data = Data()
        while data.count < count {
            let chunk = try pluginToHost.fileHandleForReading
                .read(upToCount: count - data.count) ?? Data()
            if chunk.isEmpty {
                if allowCleanEnd, data.isEmpty { return nil }
                throw PluginError.failed("unexpected end of plugin output")
            }
            data.append(chunk)
        }
        return data
    }
}

@Suite("Plugin server integration", .serialized, .timeLimit(.minutes(1)))
struct PluginServerIntegrationTests {
    private static func pluginExecutable() throws -> URL {
        let executable = Bundle(for: ChildPluginClient.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("MhtPlugin")
        try #require(
            FileManager.default.isExecutableFile(atPath: executable.path),
            "missing plugin executable at \(executable.path)")
        return executable
    }

    @Test("the server sends no keep-alive when the host does not grant it")
    func noKeepAliveWithoutGrant() async throws {
        let client = ChildPluginClient()
        let process = try client.launch(try Self.pluginExecutable())
        defer { client.stop(process) }

        try client.send(
            id: 1,
            method: PluginWire.Method.hello,
            value: PluginWire.HostHello(hostVersion: "1.0.0", services: 0))
        let hello = try #require(try await client.readResponse())
        #expect(hello.isFinal)
        #expect(hello.error == nil)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mht-no-keep-alive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.html")
        let archive = directory.appendingPathComponent("page.mht")
        try Data("<h1>hello</h1>".utf8).write(to: source)

        try client.send(
            id: 2,
            method: PluginWire.Method.archivePack,
            value: PluginPayload.Pack(
                archive: archive.path,
                files: [PluginPayload.PackInput(
                    source: source.path, pathInArchive: "index.html")]))
        let responses = try await client.readAllResponses(for: 2)

        #expect(responses.count == 1)
        let response = try #require(responses.first)
        #expect(response.isFinal)
        #expect(response.error == nil)
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }

    @Test("the server negotiates capabilities, sends keep-alive, and handles cancel")
    func keepAliveAndCancel() async throws {
        let client = ChildPluginClient()
        let process = try client.launch(try Self.pluginExecutable())
        defer { client.stop(process) }

        try client.send(
            id: 1,
            method: PluginWire.Method.hello,
            value: PluginWire.HostHello(hostVersion: "1.0.0", services: 3))
        let helloResponse = try #require(try await client.readResponse())
        let hello = try PluginWire.decode(
            PluginWire.Hello.self, from: try #require(helloResponse.payload))
        #expect(hello.id == "com.tc4mac.sample.mht")
        #expect(hello.packerCapabilities == PackerCapabilities.create.rawValue)
        #expect(hello.packerExtensions == ["mht", "mhtml"])

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mht-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.html")
        let archive = directory.appendingPathComponent("cancelled.mht")
        try Data("<h1>cancel me</h1>".utf8).write(to: source)
        // Enough reports to fill the pipe keep the request in flight until
        // the host reads the first keep-alive and sends cancel.
        let files = (0..<2_000).map {
            PluginPayload.PackInput(
                source: source.path, pathInArchive: "pages/page-\($0).html")
        }

        try client.send(
            id: 2,
            method: PluginWire.Method.archivePack,
            value: PluginPayload.Pack(archive: archive.path, files: files))
        let keepAlive = try #require(try await client.readResponse())
        #expect(keepAlive.id == 2)
        #expect(!keepAlive.isFinal)
        #expect(keepAlive.error == nil)
        let progress = try PluginWire.decode(
            PluginPayload.Progress.self, from: try #require(keepAlive.payload))
        #expect(progress.source == "pages/page-0.html")

        try client.send(
            id: 3,
            method: PluginWire.Method.cancel,
            value: PluginPayload.Cancel(id: 2))
        let remaining = try await client.readAllResponses(for: 2)
        let final = try #require(remaining.last)
        #expect(final.isFinal)
        #expect(final.error?.kind == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }
}
