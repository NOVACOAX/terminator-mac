import AppKit
import SwiftUI
import TerminatorKit

/// Tails a file with a vnode dispatch source (writes are debounced by 100 ms) and renders the
/// result through `TerminalText`. All file work happens on a private queue; the main actor only
/// receives finished `AttributedString`s.
final class FileTail: @unchecked Sendable {
    private static let initialBytes: UInt64 = 128 * 1024
    private static let keptBytes = 256 * 1024
    private static let maxLines = 2000

    private let url: URL
    private let queue = DispatchQueue(label: "terminator.filetail", qos: .utility)
    private let onUpdate: @Sendable (AttributedString) -> Void
    // Confined to `queue`.
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var offset: UInt64 = 0
    private var buffer = Data()
    private var pending = false
    private var stopped = false

    init(url: URL, onUpdate: @escaping @Sendable (AttributedString) -> Void) {
        self.url = url
        self.onUpdate = onUpdate
    }

    func start() {
        queue.async { self.open(initial: true) }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.source?.cancel()
            self.source = nil
        }
    }

    private func open(initial: Bool) {
        guard !stopped else { return }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            // Not there yet (e.g. a run that has not written anything): look again in a second.
            queue.asyncAfter(deadline: .now() + 1) { self.open(initial: initial) }
            return
        }
        fd = descriptor
        var st = stat()
        let size = fstat(descriptor, &st) == 0 ? UInt64(st.st_size) : 0
        offset = initial && size > Self.initialBytes ? size - Self.initialBytes : 0
        if !initial { offset = 0 }
        buffer = Data()
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let event = src.data
            if event.contains(.delete) || event.contains(.rename) {
                src.cancel()  // rotated or removed: reopen from the start
                self.queue.asyncAfter(deadline: .now() + 0.2) { self.open(initial: false) }
                return
            }
            self.scheduleDrain()
        }
        src.setCancelHandler { Darwin.close(descriptor) }
        source = src
        src.resume()
        drain()
    }

    private func scheduleDrain() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
            self.pending = false
            self.drain()
        }
    }

    private func drain() {
        guard fd >= 0, !stopped else { return }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return }
        let size = UInt64(st.st_size)
        if size < offset {  // truncated
            offset = 0
            buffer = Data()
        }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var read = 0
        while true {
            let n = pread(fd, &chunk, chunk.count, off_t(offset))
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            offset += UInt64(n)
            read += n
        }
        if buffer.count > Self.keptBytes {
            var cut = buffer.count - Self.keptBytes
            if let newline = buffer[cut...].firstIndex(of: 0x0A) { cut = newline + 1 }
            buffer = Data(buffer[cut...])
        }
        if read > 0 || offset == 0 {
            onUpdate(TerminalText.render(String(decoding: buffer, as: UTF8.self), maxLines: Self.maxLines))
        }
    }
}

@MainActor @Observable
final class LogTailer {
    var text = AttributedString()
    var hasOutput = false
    private var tail: FileTail?
    private let url: URL

    init(url: URL) {
        self.url = url
    }

    func start() {
        guard tail == nil else { return }
        let tail = FileTail(url: url) { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                self.text = text
                self.hasOutput = !text.characters.isEmpty
            }
        }
        self.tail = tail
        tail.start()
    }

    func stop() {
        tail?.stop()
        tail = nil
    }
}

/// Live, monospaced view of a log file that follows the bottom unless the user scrolls up.
struct LogView: View {
    let url: URL
    var emptyMessage = "Nothing printed yet."
    @State private var tailer: LogTailer

    init(url: URL, emptyMessage: String = "Nothing printed yet.") {
        self.url = url
        self.emptyMessage = emptyMessage
        _tailer = State(initialValue: LogTailer(url: url))
    }

    var body: some View {
        ScrollView {
            Text(tailer.text)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .textSelection(.enabled)
        }
        .defaultScrollAnchor(.bottom)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if !tailer.hasOutput {
                Text(.init(emptyMessage))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        .onAppear { tailer.start() }
        .onDisappear { tailer.stop() }
    }
}
