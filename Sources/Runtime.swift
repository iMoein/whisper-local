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
struct PreparationInput: Codable {
    let name:String
    let size:Int64
    let sha:String
    let url:String
}
struct PreparationRecipe: Codable {
    let kind:String
    let inputs:[PreparationInput]
    let header:String?
    let headerSHA:String?
    let tensorCount:Int?
    var downloadSize:Int64{inputs.reduce(0){$0+$1.size}}
    static func safeName(_ name:String)->Bool{!name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && URL(fileURLWithPath:name).lastPathComponent==name}
    static func validSHA(_ sha:String)->Bool{sha.count==64 && sha.allSatisfy{"0123456789abcdef".contains($0)}}
    static func validURL(_ value:String)->Bool{
        guard let c=URLComponents(string:value),c.scheme=="https",c.host=="huggingface.co",c.user==nil,c.password==nil,c.port==nil,c.path.contains("/resolve/") else{return false}
        return true
    }
    var valid:Bool{
        guard !inputs.isEmpty,inputs.count<=8,Set(inputs.map(\.name)).count==inputs.count,inputs.allSatisfy({Self.safeName($0.name) && $0.size>0 && $0.size<20_000_000_000 && Self.validSHA($0.sha) && Self.validURL($0.url)}) else{return false}
        if kind=="q5_0"{return inputs.count==1 && inputs[0].name.hasSuffix(".bin")}
        if kind=="safetensors-fp16",let h=header,let sha=headerSHA,let count=tensorCount{
            return Self.safeName(h) && Self.validSHA(sha) && count>0 && count<=3000 && inputs.allSatisfy{$0.name.hasSuffix(".safetensors")}
        }
        return false
    }
}
struct CatalogEntry: Codable {
    let id:String
    let name:String
    let title:String
    let size:Int64
    let sha:String
    let downloadURL:String?
    let group:String
    let license:String
    let source:String
    var preparation:PreparationRecipe?=nil
    var obtainable:Bool{downloadURL != nil || preparation != nil}
    var downloadSize:Int64{downloadURL != nil ? size:(preparation?.downloadSize ?? size)}
}
enum ModelCatalog {
    static let builtin:[CatalogEntry] = [
        CatalogEntry(id:"small",name:"ggml-small-q5_1.bin",title:"Small Q5",size:190085487,sha:"ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",downloadURL:"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin",group:"general",license:"MIT",source:"ggerganov/whisper.cpp"),
        CatalogEntry(id:"turbo",name:"ggml-large-v3-turbo-q5_0.bin",title:"Large V3 Turbo Q5",size:574041195,sha:"394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",downloadURL:"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin",group:"general",license:"MIT",source:"ggerganov/whisper.cpp"),
        CatalogEntry(id:"large",name:"ggml-large-v3.bin",title:"Large V3 Full",size:3095033483,sha:"64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2",downloadURL:"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin",group:"general",license:"MIT",source:"ggerganov/whisper.cpp")
    ]
    static func load(_ url:URL)->[CatalogEntry]{
        guard let data=try? Data(contentsOf:url),let extra=try? JSONDecoder().decode([CatalogEntry].self,from:data) else{return builtin}
        var result=builtin
        for e in extra {
            guard !e.id.isEmpty,!e.name.isEmpty,e.name.hasSuffix(".bin"),URL(fileURLWithPath:e.name).lastPathComponent==e.name,!e.name.contains("/"),!e.name.contains("\\"),e.size>0,e.sha.count==64,e.sha.allSatisfy({"0123456789abcdef".contains($0)}),!result.contains(where:{$0.id==e.id || $0.name==e.name}) else{continue}
            if !PreparationRecipe.safeName(e.id){continue}
            if let url=e.downloadURL,!PreparationRecipe.validURL(url){continue}
            if let prep=e.preparation,!prep.valid{continue}
            result.append(e)
        }
        return result
    }
}
typealias Model=CatalogEntry
let modelCatalogURL=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Models.json")
let models=Dictionary(uniqueKeysWithValues:ModelCatalog.load(modelCatalogURL).map{($0.id,$0)})
func size(_ url: URL) throws -> Int64 {
    let attrs = try fm.attributesOfItem(atPath: url.path)
    guard let n = attrs[.size] as? NSNumber else { throw Failure("Cannot determine file size") }
    return n.int64Value
}
func digest(_ url: URL, progress:((Int64)->Void)?=nil) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256(), count:Int64=0
    progress?(0)
    while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty {
        try cancellation.check()
        hash.update(data: data);count+=Int64(data.count);progress?(count)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
func verify(_ url: URL, _ model: Model) throws -> Bool {
    guard regularSize(url)==model.size else{return false}
    return try digest(url) == model.sha
}
// One optional SSD model, selected by its pinned digest. Never trust a cached
// file without hashing it; keep the external source and model library untouched.
final class ModelCacheLease {
    let fd:Int32
    init(_ directory:URL)throws{
        try safeDirectory(directory)
        let fd=open(directory.appendingPathComponent(".lock").path,O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw Failure("Cannot open model cache lock")}
        guard flock(fd,LOCK_EX|LOCK_NB)==0 else{close(fd);throw Failure("Model cache in use")}
        self.fd=fd
    }
    deinit{flock(fd,LOCK_UN);close(fd)}
}
let modelCacheDirectory=fm.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("Whisper Local/VerifiedModels",isDirectory:true)
func cacheFiles(_ directory:URL)throws->[URL]{
    try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil).filter{url in
        let name=url.lastPathComponent
        return regularSize(url) != nil && (name==".incoming" || (name.hasSuffix(".bin") && PreparationRecipe.validSHA(String(name.dropLast(4)))))
    }
}
func clearModelCache()throws{
    let lease=try ModelCacheLease(modelCacheDirectory)
    defer{withExtendedLifetime(lease){}}
    for url in try cacheFiles(modelCacheDirectory){try fm.removeItem(at:url)}
    say("DONE")
}
func startupProgress(_ total:Int64,_ announce:Bool)->(Int64)->Void{
    var last:Double = -1
    return { bytes in
        guard announce,total>0 else{return}
        let now=ProcessInfo.processInfo.systemUptime
        if bytes==0 || bytes>=total || now-last>=0.25{
            last=now;say("STARTUP_PROGRESS "+String(min(1,Double(bytes)/Double(total))))
        }
    }
}
func verifiedTranscriptionModel(_ source:URL,_ model:Model,useCache:Bool,directory:URL=modelCacheDirectory,announce:Bool=true,reserve:Int64=10*1024*1024*1024)throws->(url:URL,lease:ModelCacheLease?){
    guard regularSize(source)==model.size else{throw Failure("Selected model has an invalid size.")}
    func stage(_ name:String){if announce{say("STARTUP "+name)}}
    func original()throws->(URL,ModelCacheLease?){
        stage("verify")
        guard try digest(source,progress:startupProgress(model.size,announce))==model.sha else{throw Failure("Selected model failed SHA-256 verification; select the correct verified file.")}
        return (source,nil)
    }
    guard useCache,PreparationRecipe.validSHA(model.sha) else{return try original()}
    do{
        let lease=try ModelCacheLease(directory)
        let target=directory.appendingPathComponent(model.sha+".bin")
        if regularSize(target)==model.size{
            stage("verify-cache")
            if try digest(target,progress:startupProgress(model.size,announce))==model.sha{
                for file in try cacheFiles(directory) where file.standardizedFileURL.path != target.standardizedFileURL.path{try? fm.removeItem(at:file)}
                return (target,lease)
            }
        }
        try cancellation.check()
        // Only this app's cache files can be removed. Source files are never moved.
        for file in try cacheFiles(directory){try fm.removeItem(at:file)}
        let attrs=try fm.attributesOfFileSystem(forPath:directory.path)
        guard let free=attrs[.systemFreeSize] as? NSNumber,free.int64Value>=model.size+reserve else{throw Failure("Insufficient SSD space for cache")}
        stage("copy-cache")
        let part=directory.appendingPathComponent(".incoming")
        let fd=open(part.path,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw Failure("Cannot create private model cache")}
        let out=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? out.close();try? fm.removeItem(at:part)}
        let input=try FileHandle(forReadingFrom:source)
        defer{try? input.close()}
        var hash=SHA256(),count:Int64=0
        let progress=startupProgress(model.size,announce);progress(0)
        while let data=try input.read(upToCount:8*1024*1024),!data.isEmpty{
            try cancellation.check()
            try out.write(contentsOf:data);hash.update(data:data);count+=Int64(data.count);progress(count)
        }
        let sha=hash.finalize().map{String(format:"%02x",$0)}.joined()
        guard count==model.size,sha==model.sha else{throw Failure("Source model failed verification")}
        try out.synchronize();try out.close();try cancellation.check()
        try fm.moveItem(at:part,to:target)
        return (target,lease)
    }catch{
        try cancellation.check()
        if announce{say("CACHE_BYPASS")}
        return try original()
    }
}
enum ProcessingProfile:String,CaseIterable{
    case light,balanced,fast
    var threads:Int{
        switch self{case .light:return 1;case .balanced:return min(2,ProcessInfo.processInfo.activeProcessorCount);case .fast:return max(1,min(8,ProcessInfo.processInfo.activeProcessorCount))}
    }
    static func read(_ url:URL?,fallback:ProcessingProfile)->ProcessingProfile{
        guard let url=url,regularSize(url).map({$0>0 && $0<=32})==true,
              let value=try? String(contentsOf:url,encoding:.utf8),let profile=Self(rawValue:value.trimmingCharacters(in:.whitespacesAndNewlines)) else{return fallback}
        return profile
    }
    func cooldown(_ seconds:Double)->Double{self == .light ? min(8,max(0.5,seconds*0.15)):0}
}
func fetchArtifact(_ model:Model,_ directory:URL,completed:Int64=0,total:Int64?=nil,announceDone:Bool=true)throws {
    guard let url=model.downloadURL else{throw Failure("No download source")}
    let transferTotal=total ?? model.size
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
        if announceDone{say("DONE")}; return
    }
    if fm.fileExists(atPath:partial.path),regularSize(partial)==nil{throw Failure("Invalid partial file")}
    guard !fm.fileExists(atPath: legacy.path) else { throw Failure("An external partial download exists. Finish or stop the other downloader first.") }
    for attempt in 0..<12 {
        try cancellation.check()
        let n = fm.fileExists(atPath: partial.path) ? try size(partial) : 0
        guard n <= model.size else { throw Failure("Partial file exceeds expected size; move it aside before retrying.") }
        if n == model.size { break }
        let attrs = try fm.attributesOfFileSystem(forPath: directory.path)
        guard let free = attrs[.systemFreeSize] as? NSNumber, free.int64Value >= model.size - n + 32 * 1024 * 1024 else { throw Failure("Not enough free disk space.") }
        say("DOWNLOADING \(attempt + 1)")
        let task = try cancellation.launch("/usr/bin/curl", ["-q", "--proto", "=https", "--proto-redir", "=https", "--location", "--fail", "--continue-at", "-", "--connect-timeout", "30", "--speed-limit", "1024", "--speed-time", "90", "--silent", "--show-error", "--output", partial.path, url])
        while task.isRunning {
            if cancellation.cancelled{task.terminate();break}
            say("TRANSFER "+String(completed+min(model.size,regularSize(partial) ?? 0))+" "+String(transferTotal))
            Thread.sleep(forTimeInterval:0.4)
        }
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
    say("TRANSFER "+String(completed+model.size)+" "+String(transferTotal))
    if announceDone{say("DONE")}
}

// Native model preparation from checksum-pinned public weights. No model code is executed.
let resourcesURL = URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
func regularSize(_ url:URL)->Int64? {
    guard let a=try? fm.attributesOfItem(atPath:url.path),a[.type] as? FileAttributeType == .typeRegular,let n=a[.size] as? NSNumber else{return nil}
    return n.int64Value
}
func safeDirectory(_ url:URL)throws {
    try fm.createDirectory(at:url,withIntermediateDirectories:true)
    let a=try fm.attributesOfItem(atPath:url.path)
    guard a[.type] as? FileAttributeType == .typeDirectory else{throw Failure("Invalid model preparation directory")}
}
func freeSpace(_ directory:URL,_ needed:Int64)throws {
    let a=try fm.attributesOfFileSystem(forPath:directory.path)
    guard let n=a[.systemFreeSize] as? NSNumber,n.int64Value>=needed+32*1024*1024 else{throw Failure("Not enough free storage. Select a model folder with more free space.")}
}
func matches(_ url:URL,_ input:PreparationInput)throws->Bool {
    guard regularSize(url)==input.size else{return false}
    return try digest(url)==input.sha
}
func verifiedInput(_ input:PreparationInput,_ search:[URL])throws->URL? {
    var seen=Set<String>()
    for dir in search {
        try cancellation.check()
        let url=dir.appendingPathComponent(input.name)
        guard seen.insert(url.standardizedFileURL.path).inserted,regularSize(url)==input.size else{continue}
        say("VERIFYING")
        if try matches(url,input){return url}
    }
    return nil
}
func little<T:FixedWidthInteger>(_ x:T)->Data {
    var v=x.littleEndian;return withUnsafeBytes(of:&v){Data($0)}
}
func readExact(_ f:FileHandle,_ count:Int)throws->Data {
    guard let d=try f.read(upToCount:count),d.count==count else{throw Failure("Incomplete model weights")}
    return d
}
struct SafeTensor:Decodable {
    let dtype:String
    let shape:[Int]
    let data_offsets:[UInt64]
}
let tensorMap:[String:String] = [
    "self_attn.k_proj":"attn.key","self_attn.q_proj":"attn.query","self_attn.v_proj":"attn.value","self_attn.out_proj":"attn.out",
    "self_attn_layer_norm":"attn_ln","encoder_attn.k_proj":"cross_attn.key","encoder_attn.q_proj":"cross_attn.query","encoder_attn.v_proj":"cross_attn.value","encoder_attn.out_proj":"cross_attn.out","encoder_attn_layer_norm":"cross_attn_ln",
    "fc1":"mlp.0","fc2":"mlp.2","final_layer_norm":"mlp_ln","encoder.layer_norm.bias":"encoder.ln_post.bias","encoder.layer_norm.weight":"encoder.ln_post.weight","encoder.embed_positions.weight":"encoder.positional_embedding","decoder.layer_norm.bias":"decoder.ln.bias","decoder.layer_norm.weight":"decoder.ln.weight","decoder.embed_positions.weight":"decoder.positional_embedding","decoder.embed_tokens.weight":"decoder.token_embedding.weight"
]
func tensorName(_ key:String)throws->String {
    guard key.hasPrefix("model.") else{throw Failure("Unsupported tensor name")}
    let n=String(key.dropFirst(6)),parts=n.components(separatedBy:".")
    guard parts.count>=2 else{throw Failure("Invalid tensor name")}
    if parts[1]=="layers" {
        guard parts.count>=5,let m=tensorMap[parts[3..<(parts.count-1)].joined(separator:".")] else{throw Failure("Unsupported tensor mapping")}
        return [parts[0],"blocks",parts[2],m,parts.last!].joined(separator:".")
    }
    return tensorMap[n] ?? n
}
func convertTensorData(_ data:Data,from32:Bool,to32:Bool)->Data {
    if from32==to32{return data}
    if from32{
        var output=[UInt16](repeating:0,count:data.count/4)
        data.withUnsafeBytes { src in
            for i in output.indices {
                let v=src.loadUnaligned(fromByteOffset:i*4,as:UInt32.self)
                output[i]=Float16(Float(bitPattern:UInt32(littleEndian:v))).bitPattern.littleEndian
            }
        }
        return output.withUnsafeBytes{Data($0)}
    }
    var output=[UInt32](repeating:0,count:data.count/2)
    data.withUnsafeBytes { src in
        for i in output.indices {
            let v=src.loadUnaligned(fromByteOffset:i*2,as:UInt16.self)
            output[i]=Float(Float16(bitPattern:UInt16(littleEndian:v))).bitPattern.littleEndian
        }
    }
    return output.withUnsafeBytes{Data($0)}
}
func convertSafetensors(_ recipe:PreparationRecipe,_ inputs:[URL],_ output:URL)throws {
    guard let header=recipe.header,let checksum=recipe.headerSHA,let expected=recipe.tensorCount else{throw Failure("Missing model format metadata")}
    let h=resourcesURL.appendingPathComponent("ModelHeaders").appendingPathComponent(header)
    guard try digest(h)==checksum else{throw Failure("Model format metadata failed verification")}
    let prefix=try Data(contentsOf:h)
    guard prefix.count<2*1024*1024,prefix.count>48 else{throw Failure("Invalid model header")}
    guard fm.createFile(atPath:output.path,contents:nil,attributes:[.posixPermissions:0o600]) else{throw Failure("Cannot create prepared model")}
    let out=try FileHandle(forWritingTo:output);defer{try? out.close()}
    try out.write(contentsOf:prefix)
    var seen=Set<String>()
    var count=0
    for shard in inputs{
        let sf=try FileHandle(forReadingFrom:shard);defer{try? sf.close()}
        let headerSize=UInt64(littleEndian:try readExact(sf,8).withUnsafeBytes{$0.loadUnaligned(as:UInt64.self)})
        guard headerSize>0,headerSize<20*1024*1024,let length=regularSize(shard) else{throw Failure("Invalid tensor header")}
        let bytes=try readExact(sf,Int(headerSize))
        guard var raw=try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else{throw Failure("Invalid tensor table")}
        raw.removeValue(forKey:"__metadata__")
        let tensors=try JSONDecoder().decode([String:SafeTensor].self,from:JSONSerialization.data(withJSONObject:raw))
        let base=8+headerSize
        guard base<=UInt64(length) else{throw Failure("Truncated tensor table")}
        for key in tensors.keys.sorted(){
            try cancellation.check()
            guard let t=tensors[key],t.dtype=="F32" || t.dtype=="F16",t.data_offsets.count==2,t.shape.count>0,t.shape.count<=3,t.shape.allSatisfy({$0>0 && $0<=100000}) else{throw Failure("Unsupported tensor data")}
            let name=try tensorName(key);guard seen.insert(name).inserted else{throw Failure("Duplicate tensor")}
            var shape=t.shape
            let bias=["encoder.conv1.bias","encoder.conv2.bias"].contains(name)
            if bias{shape.append(1)}
            let fp32=shape.count<2 || bias || name=="encoder.positional_embedding" || name=="decoder.positional_embedding"
            let from32=t.dtype=="F32",inputStride=from32 ? 4:2
            let n=shape.reduce(UInt64(1)){$0*UInt64($1)}
            let start=t.data_offsets[0],end=t.data_offsets[1]
            guard end>=start,end-start==n*UInt64(inputStride),end<=UInt64(length)-base else{throw Failure("Invalid tensor offsets")}
            let nameBytes=Data(name.utf8)
            try out.write(contentsOf:little(Int32(shape.count)));try out.write(contentsOf:little(Int32(nameBytes.count)));try out.write(contentsOf:little(Int32(fp32 ? 0:1)))
            for dim in shape.reversed(){try out.write(contentsOf:little(Int32(dim)))}
            try out.write(contentsOf:nameBytes);try sf.seek(toOffset:base+start)
            var remaining=n
            while remaining>0{
                try cancellation.check()
                let take=Int(min(remaining,UInt64(2*1024*1024)))
                let input=try readExact(sf,take*inputStride)
                try out.write(contentsOf:convertTensorData(input,from32:from32,to32:fp32))
                remaining-=UInt64(take)
            }
            count+=1
            if count%10==0 || count==expected{say("PREPARING_PROGRESS "+String(count)+" "+String(expected))}
        }
    }
    guard count==expected else{throw Failure("Incomplete tensor set")}
    try out.synchronize()
}
func prepareModel(_ model:Model,_ recipe:PreparationRecipe,_ directory:URL,_ search:[URL])throws {
    try safeDirectory(directory)
    let target=directory.appendingPathComponent(model.name)
    let lockURL=directory.appendingPathComponent(model.name+".download.lock")
    let fd=open(lockURL.path,O_CREAT | O_RDWR | O_NOFOLLOW,0o600)
    guard fd>=0 else{throw Failure("Cannot lock model folder")}
    defer{close(fd)}
    guard flock(fd,LOCK_EX | LOCK_NB)==0 else{throw Failure("Another task is preparing this model")}
    defer{flock(fd,LOCK_UN)}
    if fm.fileExists(atPath:target.path){
        say("VERIFYING");guard try verify(target,model) else{throw Failure("Existing model is invalid; its file was preserved.")}
        say("DONE");return
    }
    let staging=directory.appendingPathComponent(".whisper-preparation",isDirectory:true)
    try safeDirectory(staging)
    let cache=staging.appendingPathComponent(model.id,isDirectory:true)
    try safeDirectory(cache)
    let output=cache.appendingPathComponent("prepared.bin")
    // Only our temporary output is discarded. Source weights and partial transfers are preserved on cancellation.
    if fm.fileExists(atPath:output.path){
        if try verify(output,model){
            try cancellation.check()
            guard link(output.path,target.path)==0 else{throw Failure("Cannot publish verified model")}
            try fm.removeItem(at:output);say("DONE");return
        }
        guard regularSize(output) != nil else{throw Failure("Invalid temporary model file")}
        try fm.removeItem(at:output)
    }
    var resolved:[URL?]=[]
    var needed=model.size
    let total=recipe.inputs.reduce(Int64(0)){$0+$1.size}
    for input in recipe.inputs{
        let found=try verifiedInput(input,[cache]+search)
        resolved.append(found)
        if found==nil {
            let part=cache.appendingPathComponent(input.name+".download.part")
            needed+=max(0,input.size-(regularSize(part) ?? 0))
        }
    }
    try freeSpace(directory,needed)
    var done:Int64=0
    var inputs:[URL]=[]
    for (i,input) in recipe.inputs.enumerated(){
        try cancellation.check()
        if let source=resolved[i] {inputs.append(source)}
        else{
            let entry=CatalogEntry(id:model.id,name:input.name,title:model.title,size:input.size,sha:input.sha,downloadURL:input.url,group:model.group,license:model.license,source:model.source)
            try fetchArtifact(entry,cache,completed:done,total:total,announceDone:false)
            inputs.append(cache.appendingPathComponent(input.name))
        }
        done+=input.size
        say("TRANSFER "+String(done)+" "+String(total))
    }
    try cancellation.check()
    try freeSpace(directory,model.size)
    say("PREPARING")
    if recipe.kind=="q5_0"{
        guard inputs.count==1 else{throw Failure("Invalid quantization recipe")}
        let executable=resourcesURL.appendingPathComponent("Engine/whisper-quantize")
        guard fm.isExecutableFile(atPath:executable.path) else{throw Failure("Bundled model preparation engine unavailable")}
        let task=try cancellation.launch(executable.path,[inputs[0].path,output.path,"q5_0"],error:FileHandle.nullDevice)
        task.waitUntilExit();cancellation.remove(task);try cancellation.check()
        guard task.terminationStatus==0 else{throw Failure("Could not prepare compact model")}
    }else if recipe.kind=="safetensors-fp16"{
        try convertSafetensors(recipe,inputs,output)
    }else{throw Failure("Unsupported model preparation")}
    say("VERIFYING")
    guard try verify(output,model) else{throw Failure("Prepared model failed integrity check; source files retained.")}
    try cancellation.check()
    guard link(output.path,target.path)==0 else{throw Failure("Cannot publish verified model; temporary file preserved")}
    try fm.removeItem(at:output)
    for input in recipe.inputs{
        let cached=cache.appendingPathComponent(input.name)
        if regularSize(cached)==input.size{try? fm.removeItem(at:cached)}
    }
    say("DONE")
}
func download(_ modelID:String,_ directory:URL,_ search:[URL])throws{
    guard let model=models[modelID] else{throw Failure("Unknown model")}
    if model.downloadURL != nil {try fetchArtifact(model,directory)}
    else if let recipe=model.preparation{try prepareModel(model,recipe,directory,search)}
    else{throw Failure("Model has no registered source")}
}

// Versioned, project-portable settings. Simple is the default and legacy behavior.
enum EnhancementProfile:String,Codable,CaseIterable,Identifiable{
    case gentle,balanced,strong
    var id:String{rawValue}
}
struct AudioEnhancement:Codable,Equatable{
    var enabled=false
    var engine="native-dsp-v1"
    var profile:EnhancementProfile = .balanced
    var denoise=true
    var clarity=true
    var normalize=true
    var declick=false
    static let simple=AudioEnhancement()
    var usesDeepFilter:Bool{engine != "native-dsp-v1" && denoise}
    var valid:Bool{["native-dsp-v1","deepfilter-v3-v1","hybrid-df3-v1"].contains(engine) && (!enabled || denoise || clarity || normalize || declick)}
    var signature:String{[engine,enabled ? "1":"0",profile.rawValue,denoise ? "1":"0",clarity ? "1":"0",normalize ? "1":"0",declick ? "1":"0"].joined(separator:":")}
    func encoded()->String{(try? JSONEncoder().encode(self)).map{String(decoding:$0,as:UTF8.self)} ?? ""}
}

// Native speech enhancement, deterministic 16 kHz PCM -> same-length PCM.
// Spectral noise estimation is conservative; not a trained neural model.
struct SpeechDSP {
    static let rate=16000.0
    static let n=512
    static let hop=256
    static let window=(0..<n).map{0.5-0.5*cos(2*Double.pi*Double($0)/Double(n))}
    static let reverse=(0..<n).map{v -> Int in
        var a=v,b=0
        for _ in 0..<9{b=(b<<1)|(a&1);a>>=1};return b
    }
    static let cosTable=(0..<n/2).map{cos(2*Double.pi*Double($0)/Double(n))}
    static let sinTable=(0..<n/2).map{sin(2*Double.pi*Double($0)/Double(n))}
    static func fft(_ r:inout [Double],_ im:inout [Double],inverse:Bool){
        for i in 0..<n{let j=reverse[i];if i<j{r.swapAt(i,j);im.swapAt(i,j)}}
        var m=2
        while m<=n{
            let half=m/2,step=n/m
            for offset in stride(from:0,to:n,by:m){
                for k in 0..<half{
                    let a=offset+k,b=a+half,c=cosTable[k*step],s=sinTable[k*step]*(inverse ? 1:-1)
                    let tr=c*r[b]-s*im[b],ti=s*r[b]+c*im[b],ar=r[a],ai=im[a]
                    r[a]=ar+tr;im[a]=ai+ti;r[b]=ar-tr;im[b]=ai-ti
                }
            };m*=2
        }
        if inverse{for i in 0..<n{r[i]/=Double(n);im[i]/=Double(n)}}
    }
    static func spectrum(_ x:[Double],_ start:Int)->([Double],[Double]){
        var r=[Double](repeating:0,count:n),i=r
        for k in 0..<n{let p=start+k;if p>=0 && p<x.count{r[k]=x[p]*window[k]}}
        fft(&r,&i,inverse:false);return(r,i)
    }
    static func process(_ data:Data,_ options:AudioEnhancement,progress:(Double)->Void={_ in})throws->Data{
        guard options.valid,data.count%2==0 else{throw Failure("Invalid enhancement settings or PCM")}
        guard options.enabled,!data.isEmpty else{return data}
        var x=data.withUnsafeBytes{raw in (0..<data.count/2).map{Double(Int16(littleEndian:raw.loadUnaligned(fromByteOffset:$0*2,as:Int16.self)))/32768}}
        try cancellation.check()
        if options.declick && x.count>2{
            // Only isolated high-amplitude impulses with quiet/similar neighbors.
            for j in 1..<(x.count-1){
                if j%16384==0{try cancellation.check()}
                let a=x[j-1],b=x[j+1],v=x[j]
                if abs(a-b)<0.035 && abs(v-(a+b)/2)>0.42 && abs(v)>4*max(0.04,max(abs(a),abs(b))){x[j]=(a+b)/2}
            }
        }
        if options.clarity{
            let hp=exp(-2*Double.pi*75/rate),presence=exp(-2*Double.pi*2400/rate)
            var last=0.0,y=0.0,low=0.0
            for j in x.indices{
                if j%16384==0{try cancellation.check()}
                let v=x[j];y=hp*(y+v-last);last=v
                low=presence*low+(1-presence)*y
                x[j]=y+0.20*(y-low)
            }
        }
        progress(0.10)
        if options.denoise{
            let count=max(1,(x.count+hop-1)/hop)
            let strideFrames=max(1,count/192)
            var powers=[[Double]](repeating:[],count:n/2+1)
            for f in stride(from:0,to:count,by:strideFrames){
                try cancellation.check()
                let (r,i)=spectrum(x,f*hop-hop)
                for k in 0...n/2{powers[k].append(r[k]*r[k]+i[k]*i[k])}
            }
            // Per-band lower percentile of the observed spectrum. Floor gains
            // deliberately retain speech and avoid hard gating/musical noise.
            let noise=powers.map{p -> Double in let q=p.sorted();return q[min(q.count-1,Int(Double(q.count-1)*0.20))]}
            let strength:Double=options.profile == .gentle ? 0.8:options.profile == .balanced ? 1.4:2.1
            let floorGain:Double=options.profile == .gentle ? 0.50:options.profile == .balanced ? 0.25:0.126
            var previous=[Double](repeating:1,count:n/2+1)
            var output=[Double](repeating:0,count:x.count),weight=output
            for f in 0...count{
                try cancellation.check()
                let start=f*hop-hop
                var (r,i)=spectrum(x,start)
                var gain=[Double](repeating:1,count:n/2+1)
                for k in 0...n/2{
                    let power=r[k]*r[k]+i[k]*i[k]
                    let target=sqrt(max(floorGain*floorGain,1-strength*noise[k]/max(power,1e-14)))
                    gain[k]=0.60*target+0.40*previous[k]
                }
                for k in 0...n/2{
                    let g=0.6*gain[k]+0.2*gain[max(0,k-1)]+0.2*gain[min(n/2,k+1)]
                    previous[k]=g;r[k]*=g;i[k]*=g
                    if k>0 && k<n/2{r[n-k]*=g;i[n-k]*=g}
                }
                fft(&r,&i,inverse:true)
                for k in 0..<n{let j=start+k;if j>=0 && j<x.count{let w=window[k];output[j]+=r[k]*w;weight[j]+=w*w}}
                if f%64==0{progress(0.10+0.76*Double(f)/Double(count))}
            }
            for j in x.indices{x[j]=weight[j]>1e-9 ? output[j]/weight[j]:0}
        }
        progress(0.88)
        if options.normalize{
            // Smooth speech-band compression; no makeup amplification of silence.
            var rms=0.0,gain=1.0
            let alpha=exp(-1/(0.12*rate)),attack=exp(-1/(0.015*rate)),release=exp(-1/(0.18*rate))
            for j in x.indices{
                if j%16384==0{try cancellation.check()}
                rms=alpha*rms+(1-alpha)*x[j]*x[j]
                let level=sqrt(rms)
                let target=level<0.008 ? 1:min(2.5,max(0.35,0.10/max(0.012,level)))
                let a=target<gain ? attack:release
                gain=a*gain+(1-a)*target
                x[j]=max(-0.80,min(0.80,x[j]*gain))
            }
        }
        var result=Data(count:data.count)
        result.withUnsafeMutableBytes{raw in
            for j in x.indices{
                let sample=Int16(max(-32768,min(32767,(x[j]*32768).rounded())))
                raw.storeBytes(of:sample.littleEndian,toByteOffset:j*2,as:Int16.self)
            }
        }
        try cancellation.check();progress(1);return result
    }
}

// Official DeepFilterNet3 CPU worker, with the original 48 kHz signal and explicit
// delay compensation. Each bounded transcription chunk has context and a flush tail.
struct DeepFilterEngine {
    static func process(_ pcm:Data,frames16:Int,profile:EnhancementProfile)throws->Data{
        let executable=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("deep-filter").path
        guard fm.isExecutableFile(atPath:executable) else{throw Failure("DeepFilterNet engine unavailable")}
        let temp=fm.temporaryDirectory.appendingPathComponent("whisper-df-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:temp)}
        let source=temp.appendingPathComponent("input.wav"),out=temp.appendingPathComponent("out",isDirectory:true)
        var input=pcm
        // Flush lookahead and round to whole hops; never lose source tail.
        let frames=pcm.count/2
        let flush=4800+(480-frames%480)%480
        input.append(Data(count:flush*2))
        try Media.writePCM(input,to:source,rate:48000)
        let limit=profile == .gentle ? "12":profile == .balanced ? "24":"48"
        let task=try cancellation.launch(executable,["-D","-a",limit,"-o",out.path,source.path])
        defer{cancellation.remove(task)}
        task.waitUntilExit()
        try cancellation.check()
        guard task.terminationStatus==0 else{throw Failure("DeepFilterNet processing failed (exit "+String(task.terminationStatus)+")")}
        let rendered=out.appendingPathComponent("input.wav")
        let result=try Media(rendered.path)
        let seconds=Double(frames16)/16000
        guard result.duration+0.001>=seconds else{throw Failure("DeepFilterNet output truncated")}
        return try result.samples(start:0,length:seconds)
    }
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
    func pcm(start: Double, length: Double, rate: Int = 16000, receive: (Double, Data) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure("Cannot decode this audio format") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: CMTimeScale(rate)), duration: CMTime(seconds: length, preferredTimescale: CMTimeScale(rate)))
        guard reader.startReading() else { throw reader.error ?? Failure("Audio reader failed") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while true {
            try cancellation.check()
            let hasSample = try autoreleasepool { () -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let desc = CMSampleBufferGetFormatDescription(sample),
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                      format.mSampleRate == Double(rate), format.mChannelsPerFrame == 1, format.mBitsPerChannel == 16,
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
    func samples(start: Double, length: Double, rate: Int = 16000) throws -> Data {
        let frames = max(1, Int((length * Double(rate)).rounded()))
        var samples = Data(count: frames * 2)
        try pcm(start: start, length: length, rate: rate) { timestamp, data in
            let offset = Int(((timestamp - start) * Double(rate)).rounded())
            let source = max(0, -offset), dest = max(0, offset)
            let n = min(data.count / 2 - source, frames - dest)
            if n > 0 {
                samples.replaceSubrange(dest*2..<(dest+n)*2, with: data[source*2..<(source+n)*2])
            }
        }
        return samples
    }
    func chunk(start:Double,length:Double,to url:URL)throws {
        try Self.writePCM(samples(start:start,length:length),to:url)
    }
    func enhancementPair(start:Double,length:Double,options:AudioEnhancement,progress:(Double)->Void)throws->(Data,Data){
        guard options.valid else{throw Failure("Invalid enhancement settings")}
        let left=min(0.75,start),right=min(0.75,max(0,duration-start-length))
        let padded=try samples(start:start-left,length:left+length+right)
        var enhanced:Data
        var post=options
        post.engine="native-dsp-v1"
        if options.enabled && options.usesDeepFilter{
            let fullRate=try samples(start:start-left,length:left+length+right,rate:48000)
            progress(0.08)
            enhanced=try DeepFilterEngine.process(fullRate,frames16:padded.count/2,profile:options.profile)
            progress(0.78)
            post.denoise=options.engine=="hybrid-df3-v1"
            if post.denoise || post.clarity || post.normalize || post.declick{
                enhanced=try SpeechDSP.process(enhanced,post){progress(0.78+0.22*$0)}
            }
            progress(1)
        }else{
            enhanced=try SpeechDSP.process(padded,post,progress:progress)
        }
        let trim=Int((left*16000).rounded()),frames=max(1,Int((length*16000).rounded()))
        func crop(_ data:Data)->Data{
            let offset=min(data.count,trim*2),end=min(data.count,offset+frames*2)
            var clipped=Data(data[offset..<end])
            if clipped.count<frames*2{clipped.append(Data(count:frames*2-clipped.count))}
            return clipped
        }
        return (crop(padded),crop(enhanced))
    }
    func enhancedChunk(start:Double,length:Double,to url:URL,options:AudioEnhancement,progress:(Double)->Void)throws{
        guard options.enabled else{try chunk(start:start,length:length,to:url);return}
        let pair=try enhancementPair(start:start,length:length,options:options,progress:progress)
        try Self.writePCM(pair.1,to:url)
    }
    static func writePCM(_ samples:Data,to url:URL,rate:Int=16000)throws{
        // Silent gaps are deliberately zero-filled to retain the original timeline.
        var wav = Data()
        func ascii(_ text: String) { wav.append(Data(text.utf8)) }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        ascii("RIFF"); u32(UInt32(samples.count + 36)); ascii("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate*2)); u16(2); u16(16)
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
struct WorkerWord: Decodable {let text:String;let start:Double;let end:Double}
struct WorkerSegment: Decodable {
    let index: Int?
    let start: Double
    let end: Double
    let text: String
    let language: String?
    let words:[WorkerWord]?
}
struct WorkerResult: Decodable { let language: String; let segments: [WorkerSegment] }
func transcribe(_ args: [String]) throws {
    guard [6,7,9].contains(args.count), let start = Double(args[1]), let model = models[args[3]] else { throw Failure("Invalid transcription arguments") }
    let options = args.count>=7 ? try JSONDecoder().decode(AudioEnhancement.self,from:Data(args[6].utf8)):.simple
    let control=args.count==9 ? URL(fileURLWithPath:args[7]):nil
    var profile=ProcessingProfile.read(control,fallback:.balanced)
    let useCache=args.count==9 && args[8]=="1"
    guard options.valid else{throw Failure("Unsupported or empty enhancement settings")}
    let media = try Media(args[0])
    let duration = media.duration
    guard start.isFinite, start >= 0, start < duration else { throw Failure("Invalid start time") }
    let output = URL(fileURLWithPath: args[2], isDirectory: true)
    let modelURL = URL(fileURLWithPath: args[4], isDirectory: true).appendingPathComponent(model.name)
    let sourceIsInternal=(try? modelURL.resourceValues(forKeys:[.volumeIsInternalKey]).volumeIsInternal)==true
    let verificationBegan=ProcessInfo.processInfo.systemUptime
    let verified=try verifiedTranscriptionModel(modelURL,model,useCache:useCache && !sourceIsInternal)
    let verificationSeconds=ProcessInfo.processInfo.systemUptime-verificationBegan
    defer{withExtendedLifetime(verified.lease){}}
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
    try log.write(contentsOf:Data(("[PIPELINE] "+options.encoded()+"\n").utf8))
    try event("MEDIA", ["duration": duration, "start": start, "requested": language])
    say("OUTPUT " + stem)
    let input = Pipe(), out = Pipe()
    say("STARTUP load")
    let loadingBegan=ProcessInfo.processInfo.systemUptime
    profile=ProcessingProfile.read(control,fallback:profile)
    say("PROFILE "+profile.rawValue)
    let worker = try cancellation.launch(enginePath, [verified.url.path, String(profile.threads), "metal", language,profile.rawValue], input: input, output: out, error: log)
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
    // Prepare only the bounded first raw chunk while Metal loads its model.
    // Avoid overlapping DeepFilterNet initialization with a large model.
    let firstWav=temp.appendingPathComponent("audio.wav")
    if !options.enabled{try media.chunk(start:start,length:min(60,duration-start),to:firstWav)}
    guard try reader.next() == "READY" else { throw Failure("Engine initialization failed; see log") }
    try log.write(contentsOf:Data(("[STARTUP] verification/cache seconds "+String(format:"%.2f",verificationSeconds)+"; engine/first raw audio seconds "+String(format:"%.2f",ProcessInfo.processInfo.systemUptime-loadingBegan)+"; SSD cache "+(verified.lease != nil ? "yes":"no")+"\n").utf8))
    say("PROGRESS 0"); try event("READY", [:])
    let begun = ProcessInfo.processInfo.systemUptime
    var pos = start, chunk = 0, index = 0
    var enhancementSeconds=0.0
    while pos < duration {
        try cancellation.check()
        let nextProfile=ProcessingProfile.read(control,fallback:profile)
        if nextProfile != profile{profile=nextProfile;say("PROFILE "+profile.rawValue)}
        let chunkBegan=ProcessInfo.processInfo.systemUptime
        let length = min(60, duration-pos)
        let wav = temp.appendingPathComponent("audio.wav"), result = temp.appendingPathComponent("result.json")
        try? fm.removeItem(at: result)
        if options.enabled{
            say("STAGE enhancement");say("ENHANCEMENT_PROGRESS 0")
            let started=ProcessInfo.processInfo.systemUptime
            try media.enhancedChunk(start:pos,length:length,to:wav,options:options){fraction in say("ENHANCEMENT_PROGRESS "+String(fraction))}
            enhancementSeconds+=ProcessInfo.processInfo.systemUptime-started
            say("ENHANCEMENT_SECONDS "+String(enhancementSeconds))
            try log.write(contentsOf:Data(("[ENHANCEMENT] "+stamp(pos)+" duration "+String(length)+"; total seconds "+String(enhancementSeconds)+"\n").utf8))
            say("STAGE transcription")
        }else if chunk>0{try media.chunk(start:pos,length:length,to:wav)}
        try cancellation.check()
        try event("CHUNK", ["start": pos, "length": length])
        func absolute(_ seg: WorkerSegment, _ i: Int, _ lang: String) -> [String: Any] {
            let a = pos + min(length, max(0, seg.start))
            let b = max(a, pos + min(length, max(0, seg.end)))
            var value:[String:Any]=["id": "\(chunk)-\(i)", "start": a, "end": b, "text": seg.text.trimmingCharacters(in: .whitespacesAndNewlines), "language": lang]
            if let words=seg.words{
                let valid=words.filter{!$0.text.isEmpty && $0.start.isFinite && $0.end.isFinite && $0.start>=seg.start && $0.end<=seg.end && $0.end>$0.start && $0.start>=0 && $0.end<=length}
                if !valid.isEmpty{value["words"]=valid.map{["text":$0.text,"start":pos+$0.start,"end":pos+$0.end] as [String:Any]}}
            }
            return value
        }
        try input.fileHandleForWriting.write(contentsOf: Data((wav.path + "\t" + result.path + "\t"+String(profile.threads)+"\t"+profile.rawValue+"\n").utf8))
        var done = false
        while let line = try reader.next() {
            if line == "DONE" { done = true; break }
            if line == "ERROR" || line.hasPrefix("ERROR ") { throw Failure("Engine error at "+stamp(pos)+": "+(line=="ERROR" ? "Inference failed":String(line.dropFirst(6)))+"; completed sections retained.") }
            if line.hasPrefix("SEGMENT ") {
                let seg:WorkerSegment
                do{seg=try JSONDecoder().decode(WorkerSegment.self,from:Data(line.dropFirst(8).utf8))}
                catch{say("WARN Live segment could not be decoded at "+stamp(pos)+"; final chunk will be verified.");continue}
                let value = absolute(seg, seg.index ?? 0, seg.language ?? "")
                if !(value["text"] as? String ?? "").isEmpty { try event("LIVE", value) }
            } else if line.hasPrefix("PROGRESS "), let percent = Double(line.dropFirst(9)), percent.isFinite {
                say("PROGRESS " + String(min(99, max(0, Int((pos-start+length*percent/100)/(duration-start)*100)))))
            }
        }
        guard done else { throw Failure("Engine stopped unexpectedly at "+stamp(pos)+"; completed sections retained.") }
        try cancellation.check()
        let decoded:WorkerResult
        do{
            let raw=try Data(contentsOf:result)
            let repaired=String(decoding:raw,as:UTF8.self)
            if String(data:raw,encoding:.utf8)==nil {
                say("WARN Invalid UTF-8 repaired in chunk at "+stamp(pos)+"; review replacement characters.")
                try log.write(contentsOf:Data(("[WARN] Repaired invalid UTF-8 in final chunk at "+stamp(pos)+"\n").utf8))
            }
            decoded=try JSONDecoder().decode(WorkerResult.self,from:Data(repaired.utf8))
        }catch{
            let reason="Could not read the engine result at "+stamp(pos)+": "+error.localizedDescription
            try? log.write(contentsOf:Data(("[ERROR] "+reason+"\n").utf8))
            throw Failure(reason+"; completed sections retained.")
        }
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
        if pos<duration{
            let deadline=ProcessInfo.processInfo.systemUptime+profile.cooldown(ProcessInfo.processInfo.systemUptime-chunkBegan)
            while ProcessInfo.processInfo.systemUptime<deadline && ProcessingProfile.read(control,fallback:profile) == .light{
                try cancellation.check();Thread.sleep(forTimeInterval:0.1)
            }
        }
    }
    say("PROGRESS 100"); say("DONE " + stem + ".txt")
}
// Preview uses the same decode, enhancement and recognition engine as a full run.
// Only a bounded, private temporary sample is written; no project is altered.
func previewEnhancement(_ args:[String])throws{
    guard args.count==8,let start=Double(args[1]),let requested=Double(args[2]),start.isFinite,requested.isFinite,start>=0,requested>0,requested<=60,let model=models[args[4]] else{throw Failure("Invalid preview parameters")}
    let settings=try JSONDecoder().decode(AudioEnhancement.self,from:Data(args[7].utf8))
    guard settings.valid,settings.enabled else{throw Failure("Enable at least one enhancement option")}
    let media=try Media(args[0])
    let length=min(requested,media.duration-start)
    guard length>0.1 else{throw Failure("Choose a sample within the recording")}
    let output=URL(fileURLWithPath:args[3],isDirectory:true)
    try safeDirectory(output)
    let raw=output.appendingPathComponent("original.wav"),enhanced=output.appendingPathComponent("enhanced.wav")
    let result=output.appendingPathComponent("preview.json")
    let modelURL=URL(fileURLWithPath:args[5],isDirectory:true).appendingPathComponent(model.name)
    say("PREVIEW_STAGE enhancement")
    let began=ProcessInfo.processInfo.systemUptime
    let pair=try media.enhancementPair(start:start,length:length,options:settings){_ in}
    try Media.writePCM(pair.0,to:raw)
    try Media.writePCM(pair.1,to:enhanced)
    let enhancementTime=ProcessInfo.processInfo.systemUptime-began
    try cancellation.check()
    say("PREVIEW_STAGE loading")
    guard try verify(modelURL,model) else{throw Failure("Selected model failed verification")}
    let engine=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("whisper-worker").path
    let input=Pipe(),out=Pipe()
    let worker=try cancellation.launch(engine,[modelURL.path,"2","metal",args[6]],input:input,output:out,error:FileHandle.standardError)
    let reader=LineReader(out.fileHandleForReading)
    defer{
        try? input.fileHandleForWriting.close()
        if worker.isRunning{
            worker.terminate()
            let deadline=Date().addingTimeInterval(3)
            while worker.isRunning && Date()<deadline{Thread.sleep(forTimeInterval:0.05)}
            if worker.isRunning{kill(worker.processIdentifier,SIGKILL)}
        }
        worker.waitUntilExit();cancellation.remove(worker)
    }
    guard try reader.next()=="READY" else{throw Failure("Preview engine initialization failed")}
    func recognize(_ file:URL,_ label:String)throws->(String,Double,String){
        try cancellation.check();say("PREVIEW_STAGE "+label)
        let started=ProcessInfo.processInfo.systemUptime
        let path=output.appendingPathComponent(label+".json")
        try input.fileHandleForWriting.write(contentsOf:Data((file.path+"\t"+path.path+"\n").utf8))
        var done=false
        while let line=try reader.next(){
            if line=="DONE"{done=true;break}
            if line=="ERROR" || line.hasPrefix("ERROR "){throw Failure("Sample recognition failed: "+label)}
        }
        guard done else{throw Failure("Sample engine stopped unexpectedly")}
        try cancellation.check()
        let raw=try Data(contentsOf:path)
        let decoded=try JSONDecoder().decode(WorkerResult.self,from:Data(String(decoding:raw,as:UTF8.self).utf8))
        return (decoded.segments.map(\.text).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines),ProcessInfo.processInfo.systemUptime-started,decoded.language)
    }
    let a=try recognize(raw,"original"),b=try recognize(enhanced,"enhanced")
    try cancellation.check()
    let data=try JSONSerialization.data(withJSONObject:["start":start,"length":length,"originalText":a.0,"enhancedText":b.0,"originalSeconds":a.1,"enhancedSeconds":b.1,"preparationSeconds":enhancementTime,"originalLanguage":a.2,"enhancedLanguage":b.2])
    try data.write(to:result,options:.atomic)
    say("PREVIEW_DONE")
}
func testSpeechDSP()throws{
    let frames=16000*3
    var noiseState:UInt64=12345
    var data=Data(count:frames*2)
    var reference=[Double](repeating:0,count:frames)
    data.withUnsafeMutableBytes{raw in
        for i in 0..<frames{
            let t=Double(i)/16000
            noiseState=noiseState &* 6364136223846793005 &+ 1
            let noise=(Double((noiseState>>33)&65535)/32768-1)*0.024
            let signal=t<0.7 ? 0:0.16*sin(2*Double.pi*440*t)+0.04*sin(2*Double.pi*880*t)
            reference[i]=signal
            raw.storeBytes(of:Int16((signal+noise)*32768).littleEndian,toByteOffset:i*2,as:Int16.self)
        }
    }
    guard try SpeechDSP.process(data,.simple)==data else{throw Failure("Simple mode changed PCM")}
    var o=AudioEnhancement();o.enabled=true;o.clarity=false;o.normalize=false
    let result=try SpeechDSP.process(data,o)
    guard result.count==data.count,result != data else{throw Failure("Enhancement failed length or change check")}
    func rms(_ d:Data,_ count:Int)->Double{d.withUnsafeBytes{raw in sqrt((0..<count).reduce(0.0){sum,i in let x=Double(raw.loadUnaligned(fromByteOffset:i*2,as:Int16.self))/32768;return sum+x*x}/Double(count))}}
    let before=rms(data,8000),after=rms(result,8000)
    guard after<before,rms(result,frames)>0.03 else{throw Failure("Noise reduction or signal retention check failed")}
    let quiet=Data(count:32000)
    o.normalize=true;o.clarity=true;o.declick=true
    guard try SpeechDSP.process(quiet,o)==quiet else{throw Failure("Silence altered")}
    for profile in EnhancementProfile.allCases{
        o.profile=profile
        guard try SpeechDSP.process(data,o).count==data.count else{throw Failure("Incorrect preset duration")}
    }
    o.engine="unsupported"
    guard !o.valid else{throw Failure("Unknown pipeline accepted")}
    say("PASS native DSP: Simple byte identity, noise RMS "+String(before)+" -> "+String(after)+", signal retention, silence, presets, exact frame count, engine validation")
}
let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "download" where args.count >= 3: try download(args[1], URL(fileURLWithPath: args[2], isDirectory: true), args.dropFirst(3).map{URL(fileURLWithPath:$0,isDirectory:true)})
    case "transcribe": try transcribe(Array(args.dropFirst()))
    case "clear-model-cache":try clearModelCache()
    case "test-performance":
        let root=fm.temporaryDirectory.appendingPathComponent("whisper-cache-test-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:root)}
        let source=root.appendingPathComponent("original.bin"),cache=root.appendingPathComponent("cache"),control=root.appendingPathComponent("profile")
        try Data("abc".utf8).write(to:source)
        let model=Model(id:"test",name:"original.bin",title:"Test",size:3,sha:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",downloadURL:nil,group:"test",license:"test",source:"test")
        do{
            let cold=try verifiedTranscriptionModel(source,model,useCache:true,directory:cache,announce:true,reserve:0)
            guard cold.url != source,try digest(cold.url)==model.sha,cold.lease != nil else{throw Failure("Cold cache failed")}
            let locked=try verifiedTranscriptionModel(source,model,useCache:true,directory:cache,announce:false,reserve:0)
            guard locked.url==source else{throw Failure("Concurrent cache lock failed")}
            withExtendedLifetime(cold.lease){}
        }
        do{
            let warm=try verifiedTranscriptionModel(source,model,useCache:true,directory:cache,announce:true,reserve:0)
            guard warm.url != source,try digest(warm.url)==model.sha else{throw Failure("Warm cache failed")}
            try Data("bad".utf8).write(to:warm.url)
            withExtendedLifetime(warm.lease){}
        }
        do{
            let repaired=try verifiedTranscriptionModel(source,model,useCache:true,directory:cache,announce:true,reserve:0)
            guard try digest(repaired.url)==model.sha else{throw Failure("Corrupt cache not repaired")}
            withExtendedLifetime(repaired.lease){}
        }
        try "light".write(to:control,atomically:true,encoding:.utf8)
        guard ProcessingProfile.read(control,fallback:.balanced) == .light,ProcessingProfile.light.threads==1,ProcessingProfile.light.cooldown(20)==3,ProcessingProfile.fast.cooldown(20)==0 else{throw Failure("Profile settings failed")}
        try "fast".write(to:control,atomically:true,encoding:.utf8)
        guard ProcessingProfile.read(control,fallback:.balanced) == .fast,ProcessingProfile.fast.threads>=ProcessingProfile.balanced.threads else{throw Failure("Live profile change failed")}
        guard try digest(source)==model.sha else{throw Failure("Original model changed")}
        say("PASS verified cache cold/warm, concurrent lock, corruption recovery, original retention and live profile settings")
    case "preview-enhancement": try previewEnhancement(Array(args.dropFirst()))
    case "test-enhancement": try testSpeechDSP()
    case "test-enhanced-chunk" where args.count==6:
        guard let start=Double(args[2]),let length=Double(args[3]),start.isFinite,length.isFinite,start>=0,length>0,length<=60 else{throw Failure("Invalid range")}
        let config=try JSONDecoder().decode(AudioEnhancement.self,from:Data(args[5].utf8))
        guard config.valid else{throw Failure("Invalid enhancement")}
        try Media(args[1]).enhancedChunk(start:start,length:length,to:URL(fileURLWithPath:args[4]),options:config){_ in}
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
