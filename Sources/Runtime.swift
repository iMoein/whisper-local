import Foundation
import AVFoundation
import CryptoKit
import Darwin

// Standalone native helper: no external Python or FFmpeg runtime.
struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
let fm = FileManager.default
func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}
func event(_ name: String, _ value: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    say(name + " " + String(decoding: data, as: UTF8.self))
}
final class Cancellation {
    private let lock = NSLock()
    private var stopped = false
    private var children: [Process] = []
    private var signals: [DispatchSourceSignal] = []
    init() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
            source.setEventHandler { [weak self] in self?.stop() }
            source.resume()
            signals.append(source)
        }
    }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func check() throws { if cancelled { throw Failure("Cancelled") } }
    func launch(_ path: String, _ args: [String], input: Any? = nil, output: Any? = nil, error: Any? = nil) throws -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardInput = input ?? FileHandle.nullDevice
        task.standardOutput = output ?? FileHandle.nullDevice
        task.standardError = error ?? FileHandle.standardError
        // Never resolve executables via PATH or load user-provided curl config.
        task.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { throw Failure("Cancelled") }
        try task.run()
        children.append(task)
        return task
    }
    func remove(_ task: Process) {
        lock.lock(); defer { lock.unlock() }
        children.removeAll { $0 === task }
    }
    func stop() {
        lock.lock(); stopped = true; let tasks = children; lock.unlock()
        for task in tasks where task.isRunning { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for task in tasks where task.isRunning { kill(task.processIdentifier, SIGKILL) }
        }
    }
}
let cancellation = Cancellation()
final class LineReader {
    let handle: FileHandle
    var buffer = Data()
    init(_ handle: FileHandle) { self.handle = handle }
    func next() throws -> String? {
        while true {
            try cancellation.check()
            if let i = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer.prefix(upTo: i), as: UTF8.self)
                buffer.removeSubrange(...i)
                return line.trimmingCharacters(in: .newlines)
            }
            let data = handle.availableData
            if data.isEmpty {
                if buffer.isEmpty { return nil }
                defer { buffer.removeAll() }
                return String(decoding: buffer, as: UTF8.self)
            }
            buffer.append(data)
        }
    }
}
struct Model {
    let name: String
    let size: Int64
    let sha: String
}
let models: [String: Model] = [
    "small": Model(name: "ggml-small-q5_1.bin", size: 190085487, sha: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"),
    "turbo": Model(name: "ggml-large-v3-turbo-q5_0.bin", size: 574041195, sha: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
    "large": Model(name: "ggml-large-v3.bin", size: 3095033483, sha: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2")
]
func size(_ url: URL) throws -> Int64 {
    let attrs = try fm.attributesOfItem(atPath: url.path)
    guard let n = attrs[.size] as? NSNumber else { throw Failure("Cannot determine file size") }
    return n.int64Value
}
func digest(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty {
        try cancellation.check()
        hash.update(data: data)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
func verify(_ url: URL, _ model: Model) throws -> Bool {
    guard try size(url) == model.size else { return false }
    return try digest(url) == model.sha
}
func download(_ modelID: String, _ directory: URL) throws {
    guard let model = models[modelID] else { throw Failure("Unknown model") }
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let target = directory.appendingPathComponent(model.name)
    let partial = directory.appendingPathComponent(model.name + ".download.part")
    let legacy = directory.appendingPathComponent(model.name + ".part")
    let lockURL = directory.appendingPathComponent(model.name + ".download.lock")
    let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("Cannot open model lock") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Another download is using this model.") }
    defer { flock(fd, LOCK_UN) }
    if fm.fileExists(atPath: target.path) {
        say("VERIFYING")
        guard try verify(target, model) else { throw Failure("An existing model is invalid; move it to a backup location before downloading.") }
        say("DONE"); return
    }
    guard !fm.fileExists(atPath: legacy.path) else { throw Failure("An external partial download exists. Finish or stop the other downloader first.") }
    let url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/" + model.name
    for attempt in 0..<12 {
        try cancellation.check()
        let n = fm.fileExists(atPath: partial.path) ? try size(partial) : 0
        guard n <= model.size else { throw Failure("Partial file exceeds expected size; move it aside before retrying.") }
        if n == model.size { break }
        let attrs = try fm.attributesOfFileSystem(forPath: directory.path)
        guard let free = attrs[.systemFreeSize] as? NSNumber, free.int64Value >= model.size - n + 32 * 1024 * 1024 else { throw Failure("Not enough free disk space.") }
        say("DOWNLOADING \(attempt + 1)")
        let task = try cancellation.launch("/usr/bin/curl", ["-q", "--proto", "=https", "--proto-redir", "=https", "--location", "--fail", "--continue-at", "-", "--connect-timeout", "30", "--speed-limit", "1024", "--speed-time", "90", "--silent", "--show-error", "--output", partial.path, url])
        task.waitUntilExit(); cancellation.remove(task)
        try cancellation.check()
        if fm.fileExists(atPath: partial.path), try size(partial) == model.size { break }
        if task.terminationStatus == 33 { throw Failure("Server refused resume; preserve the partial file and retry later.") }
        if attempt < 11 {
            say("RETRYING")
            for _ in 0..<(min(20, 2 + attempt * 2) * 10) { try cancellation.check(); Thread.sleep(forTimeInterval: 0.1) }
        }
    }
    guard fm.fileExists(atPath: partial.path), try size(partial) == model.size else { throw Failure("Transfer incomplete. Resume later without losing downloaded bytes.") }
    say("VERIFYING")
    guard try verify(partial, model) else {
        try fm.moveItem(at: partial, to: directory.appendingPathComponent(partial.lastPathComponent + ".corrupt-" + UUID().uuidString))
        throw Failure("Checksum mismatch. Corrupt file retained separately; retry download.")
    }
    try cancellation.check()
    // Atomic no-overwrite publication, compatible with the legacy lock and part files.
    guard link(partial.path, target.path) == 0 else { throw Failure("Cannot publish verified model; partial file retained.") }
    try fm.removeItem(at: partial)
    say("DONE")
}

struct Media {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let duration: Double
    init(_ path: String) throws {
        asset = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = asset.tracks(withMediaType: .audio).first else { throw Failure("No supported audio track. Use MP3, M4A, WAV, MP4 or MOV with a macOS-supported audio codec.") }
        self.track = track
        duration = asset.duration.seconds
        guard duration.isFinite, duration > 0 else { throw Failure("Invalid media duration") }
    }
    // Read bounded PCM buffers; the reader performs decoding, resampling and downmix.
    func pcm(start: Double, length: Double, receive: (Double, Data) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure("Cannot decode this audio format") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 16000), duration: CMTime(seconds: length, preferredTimescale: 16000))
        guard reader.startReading() else { throw reader.error ?? Failure("Audio reader failed") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while true {
            try cancellation.check()
            let hasSample = try autoreleasepool { () -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let desc = CMSampleBufferGetFormatDescription(sample),
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                      format.mSampleRate == 16000, format.mChannelsPerFrame == 1, format.mBitsPerChannel == 16,
                      let block = CMSampleBufferGetDataBuffer(sample) else { throw Failure("Unexpected native PCM format") }
                let count = CMBlockBufferGetDataLength(block)
                guard count > 0 else { return true }
                var bytes = Data(count: count)
                let result = bytes.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: raw.baseAddress!)
                }
                guard result == noErr, count % 2 == 0 else { throw Failure("Cannot read PCM audio") }
                let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard timestamp.isFinite else { throw Failure("Invalid audio timestamp") }
                try receive(timestamp, bytes)
                return true
            }
            if !hasSample { break }
        }
        try cancellation.check()
        guard reader.status == .completed else { throw reader.error ?? Failure("Audio decode incomplete") }
    }
    func chunk(start: Double, length: Double, to url: URL) throws {
        let frames = max(1, Int((length * 16000).rounded()))
        var samples = Data(count: frames * 2)
        try pcm(start: start, length: length) { timestamp, data in
            let offset = Int(((timestamp - start) * 16000).rounded())
            let source = max(0, -offset), dest = max(0, offset)
            let n = min(data.count / 2 - source, frames - dest)
            if n > 0 {
                samples.replaceSubrange(dest*2..<(dest+n)*2, with: data[source*2..<(source+n)*2])
            }
        }
        // Silent gaps are deliberately zero-filled to retain the original timeline.
        var wav = Data()
        func ascii(_ text: String) { wav.append(Data(text.utf8)) }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        ascii("RIFF"); u32(UInt32(samples.count + 36)); ascii("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        ascii("data"); u32(UInt32(samples.count)); wav.append(samples)
        try wav.write(to: url, options: .atomic)
    }
    func waveform() throws {
        // Stream 16 kHz PCM to the existing envelope renderer; memory is bounded.
        let total=max(1,Int((duration*16000).rounded()))
        var cursor=0
        let zeros=Data(count:32768)
        func silence(_ n:Int)throws{
            var remaining=n*2
            while remaining>0{
                try cancellation.check()
                let bytes=min(remaining,zeros.count)
                try FileHandle.standardOutput.write(contentsOf:zeros.prefix(bytes))
                remaining-=bytes
            }
        }
        try pcm(start:0,length:duration){ timestamp,data in
            let offset=Int((timestamp*16000).rounded())
            let dest=max(cursor,max(0,offset))
            guard dest<total else{return}
            if dest>cursor{try silence(dest-cursor);cursor=dest}
            let skip=max(0,dest-offset),n=min(data.count/2-skip,total-dest)
            if n>0{
                try FileHandle.standardOutput.write(contentsOf:data[skip*2..<(skip+n)*2])
                cursor+=n
            }
        }
        if cursor<total{try silence(total-cursor)}
    }
}
func stamp(_ time: Double) -> String {
    let ms = Int((max(0, time) * 1000).rounded())
    return String(format: "%02d:%02d:%02d,%03d", ms/3600000, ms/60000%60, ms/1000%60, ms%1000)
}
struct WorkerSegment: Decodable {
    let index: Int?
    let start: Double
    let end: Double
    let text: String
    let language: String?
}
struct WorkerResult: Decodable { let language: String; let segments: [WorkerSegment] }
func transcribe(_ args: [String]) throws {
    guard args.count == 6, let start = Double(args[1]), let model = models[args[3]] else { throw Failure("Invalid transcription arguments") }
    let media = try Media(args[0])
    let duration = media.duration
    guard start.isFinite, start >= 0, start < duration else { throw Failure("Invalid start time") }
    let output = URL(fileURLWithPath: args[2], isDirectory: true)
    let modelURL = URL(fileURLWithPath: args[4], isDirectory: true).appendingPathComponent(model.name)
    guard try size(modelURL) == model.size else { throw Failure("Selected model is not ready") }
    let language = args[5]
    // CommandLine.arguments[0] is absolute when invoked by the application.
    let enginePath = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("whisper-worker").path
    guard fm.isExecutableFile(atPath: enginePath) else { throw Failure("Bundled Whisper engine unavailable") }
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let sourceName = URL(fileURLWithPath: args[0]).deletingPathExtension().lastPathComponent
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stem = output.appendingPathComponent(sourceName + "-" + formatter.string(from: Date()) + "-" + UUID().uuidString.prefix(8)).path
    let temp = fm.temporaryDirectory.appendingPathComponent("whisper-local-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    func create(_ ext: String) throws -> FileHandle {
        let path = stem + "." + ext
        guard fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure("Cannot create output") }
        return try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    }
    let txt = try create("txt"), srt = try create("srt"), log = try create("log")
    defer { try? txt.close(); try? srt.close(); try? log.close() }
    try event("MEDIA", ["duration": duration, "start": start, "requested": language])
    say("OUTPUT " + stem)
    let input = Pipe(), out = Pipe()
    let worker = try cancellation.launch(enginePath, [modelURL.path, "2", "metal", language], input: input, output: out, error: log)
    let reader = LineReader(out.fileHandleForReading)
    defer {
        try? input.fileHandleForWriting.close()
        if worker.isRunning {
            if cancellation.cancelled { worker.terminate() }
            let deadline = Date().addingTimeInterval(3)
            while worker.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if worker.isRunning { kill(worker.processIdentifier, SIGKILL) }
        }
        worker.waitUntilExit(); cancellation.remove(worker)
    }
    guard try reader.next() == "READY" else { throw Failure("Engine initialization failed; see log") }
    say("PROGRESS 0"); try event("READY", [:])
    let begun = ProcessInfo.processInfo.systemUptime
    var pos = start, chunk = 0, index = 0
    while pos < duration {
        try cancellation.check()
        let length = min(60, duration-pos)
        let wav = temp.appendingPathComponent("audio.wav"), result = temp.appendingPathComponent("result.json")
        try? fm.removeItem(at: result)
        try media.chunk(start: pos, length: length, to: wav)
        try cancellation.check()
        try event("CHUNK", ["start": pos, "length": length])
        func absolute(_ seg: WorkerSegment, _ i: Int, _ lang: String) -> [String: Any] {
            let a = pos + min(length, max(0, seg.start))
            let b = max(a, pos + min(length, max(0, seg.end)))
            return ["id": "\(chunk)-\(i)", "start": a, "end": b, "text": seg.text.trimmingCharacters(in: .whitespacesAndNewlines), "language": lang]
        }
        try input.fileHandleForWriting.write(contentsOf: Data((wav.path + "\t" + result.path + "\n").utf8))
        var done = false
        while let line = try reader.next() {
            if line == "DONE" { done = true; break }
            if line == "ERROR" { throw Failure("Transcription failed; partial outputs retained") }
            if line.hasPrefix("SEGMENT ") {
                let seg = try JSONDecoder().decode(WorkerSegment.self, from: Data(line.dropFirst(8).utf8))
                let value = absolute(seg, seg.index ?? 0, seg.language ?? "")
                if !(value["text"] as? String ?? "").isEmpty { try event("LIVE", value) }
            } else if line.hasPrefix("PROGRESS "), let percent = Double(line.dropFirst(9)), percent.isFinite {
                say("PROGRESS " + String(min(99, max(0, Int((pos-start+length*percent/100)/(duration-start)*100)))))
            }
        }
        guard done else { throw Failure("Engine stopped unexpectedly") }
        try cancellation.check()
        let decoded = try JSONDecoder().decode(WorkerResult.self, from: Data(contentsOf: result))
        var committed: [[String: Any]] = []
        for (i, seg) in decoded.segments.enumerated() {
            let value = absolute(seg, i, decoded.language)
            guard let msg = value["text"] as? String, !msg.isEmpty,
                  let a = value["start"] as? Double, let b = value["end"] as? Double else { continue }
            committed.append(value); index += 1
            try txt.write(contentsOf: Data(("[\(stamp(a).prefix(8))] " + msg + "\n").utf8))
            try srt.write(contentsOf: Data(("\(index)\n\(stamp(a)) --> \(stamp(b))\n\(msg)\n\n").utf8))
        }
        try txt.synchronize(); try srt.synchronize()
        pos = min(duration, pos + length)
        try event("COMMIT", ["segments": committed, "processed": pos-start, "language": decoded.language, "seconds": ProcessInfo.processInfo.systemUptime-begun])
        chunk += 1
    }
    say("PROGRESS 100"); say("DONE " + stem + ".txt")
}
let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "download" where args.count == 3: try download(args[1], URL(fileURLWithPath: args[2], isDirectory: true))
    case "transcribe": try transcribe(Array(args.dropFirst()))
    case "waveform" where args.count == 2: try Media(args[1]).waveform()
    case "probe" where args.count == 2: say(String(try Media(args[1]).duration))
    case "test-chunk" where args.count == 5:
        guard let start = Double(args[2]), let length = Double(args[3]), start >= 0, length > 0, length <= 60 else { throw Failure("Invalid range") }
        try Media(args[1]).chunk(start: start, length: length, to: URL(fileURLWithPath: args[4]))
    case "self-test":
        let test = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: test) }
        try Data("abc".utf8).write(to: test)
        guard try digest(test) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" else { throw Failure("SHA256 self-test failed") }
        say("PASS native runtime SHA256")
    default: throw Failure("Invalid runtime command")
    }
} catch {
    if cancellation.cancelled { if args.first == "download" { say("PAUSED") }; exit(130) }
    if args.first == "waveform" { FileHandle.standardError.write(Data(error.localizedDescription.utf8)) }
    else { say("ERROR " + error.localizedDescription) }
    exit(1)
}
