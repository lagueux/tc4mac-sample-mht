import Foundation
import TCPluginSDK

/// The MHT packer plugin — the WCX sample, written against the public SDK
/// exactly as a third party would write one. It reads and writes, because a
/// sample that only unpacks teaches half the interface, and the half authors
/// get wrong is packing.
///
/// CHM, the other format in this family, is read-only for a real reason:
/// unpacking needs an LZX decompressor and writing one is a research
/// project, not a sample. That is what the capability protocol is for — the
/// Pack dialog offers MHT and not CHM without a special case anywhere.
public struct MhtPackerPlugin: WritablePackerPlugin {
    public init() {}

    public var extensions: [String] { ["mht", "mhtml"] }

    public func entries(in archive: URL) -> AsyncThrowingStream<ArchiveEntryHeader, Error> {
        AsyncThrowingStream { continuation in
            do {
                let modified = (try? FileManager.default.attributesOfItem(
                    atPath: archive.path)[.modificationDate]) as? Date
                for part in try MhtArchive.parse(try Data(contentsOf: archive)) {
                    continuation.yield(ArchiveEntryHeader(
                        path: part.path,
                        size: Int64(part.body.count),
                        modified: modified,
                        method: part.contentType))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: Self.mapped(error, archive: archive))
            }
        }
    }

    public func extract(
        _ entry: ArchiveEntryHeader, from archive: URL, to destination: URL,
        services: PluginHostServices
    ) async throws {
        try await report(
            PluginProgress(source: entry.path, destination: destination.path, percent: 0),
            through: services)
        let parts = try MhtArchive.parse(try Data(contentsOf: archive))
        guard let part = parts.first(where: { $0.path == entry.path }) else {
            throw PluginError.notFound(entry.path)
        }
        try await report(
            PluginProgress(
                source: entry.path, destination: destination.path,
                bytesTransferred: Int64(part.body.count),
                totalBytes: Int64(part.body.count), percent: 100),
            through: services)
        do {
            try part.body.write(to: destination)
        } catch {
            throw PluginError.failed(error.localizedDescription)
        }
    }

    public func pack(
        _ files: [PackerInputFile], into archive: URL, options: PackerOptions,
        services: PluginHostServices
    ) async throws {
        var parts: [MhtArchive.Part] = []
        for (index, file) in files.enumerated() {
            // The SDK turns this into a keep-alive only when the host granted
            // it. A false answer or a cancelled request stops the long loop.
            try await report(
                PluginProgress(
                    source: file.pathInArchive,
                    destination: archive.lastPathComponent,
                    percent: index * 100 / max(files.count, 1)),
                through: services)
            guard let body = try? Data(contentsOf: file.source) else {
                throw PluginError.notFound(file.source.path)
            }
            let name = options.savePaths
                ? file.pathInArchive
                : (file.pathInArchive as NSString).lastPathComponent
            parts.append(MhtArchive.Part(
                path: name,
                contentType: MhtArchive.contentType(forFileNamed: name),
                body: body))
        }
        let document = MhtArchive.build(parts, boundary: MhtArchive.makeBoundary())
        try await report(
            PluginProgress(
                source: archive.lastPathComponent,
                destination: archive.lastPathComponent,
                percent: 100),
            through: services)
        do {
            try document.write(to: archive, options: .atomic)
        } catch {
            throw PluginError.failed(error.localizedDescription)
        }
    }

    private func report(
        _ update: PluginProgress, through services: PluginHostServices
    ) async throws {
        guard !Task.isCancelled else { throw PluginError.cancelled }
        guard let progress = services.progress else { return }
        guard await progress.report(update) else { throw PluginError.cancelled }
    }

    private static func mapped(_ error: Error, archive: URL) -> PluginError {
        switch error {
        case MhtArchive.Failure.notMultipart:
            return .failed("\(archive.lastPathComponent) is not an MHTML document") // l10n:exempt: diagnostic
        case MhtArchive.Failure.noBoundary:
            return .failed("\(archive.lastPathComponent) has no MIME boundary") // l10n:exempt: diagnostic
        default:
            return .failed(error.localizedDescription)
        }
    }
}
