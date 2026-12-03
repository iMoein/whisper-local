import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import CoreText
import AVFoundation

enum WorkspacePage: String, CaseIterable, Identifiable {
    case transcript, models, settings, about
    var id:String{rawValue}
}
struct LiveSegment: Codable, Identifiable, Equatable {
    let id:String
    let start:Double
    let end:Double
    let text:String
    let language:String
}
struct TranscriptProject: Codable {
    let schema:Int
    let mediaPath:String
    let duration:Double
    let start:Double
    let language:String
    let segments:[LiveSegment]
    let edits:[String:String]
    var processed:Double?=nil
    var finished:Bool?=nil
    var elapsed:Double?=nil
    var detectedLanguage:String?=nil
}
enum TranscriptExport {
    static func text(_ seg:LiveSegment,_ edits:[String:String])->String{edits[seg.id] ?? seg.text}
    static func clean(_ segments:[LiveSegment],_ edits:[String:String])->String{
        var result="",previous:Double?
        for seg in segments {
            let text=text(seg,edits).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty else{continue}
            if let end=previous{result += seg.start-end>=2.5 ? "\n\n":" "}
            result += text;previous=seg.end
        }
        return result.isEmpty ? "":result+"\n"
    }
    static func stamp(_ t:Double)->String{
        let ms=Int((max(0,min(t.isFinite ? t:0,3599999))*1000).rounded())
        return String(format:"%02d:%02d:%02d,%03d",ms/3600000,ms/60000%60,ms/1000%60,ms%1000)
    }
    static func subtitles(_ segments:[LiveSegment],_ edits:[String:String])->String{
        var result="",index=0
        for seg in segments{
            let value=text(seg,edits).components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}.joined(separator:"\n")
            guard !value.isEmpty else{continue}
            index+=1
            result += "\(index)\n"+stamp(seg.start)+" --> "+stamp(max(seg.start,seg.end))+"\n"+value+"\n\n"
        }
        return result
    }
}
struct MediaEvent: Decodable {let duration:Double;let start:Double;let requested:String}
struct CommitEvent: Decodable {let segments:[LiveSegment];let processed:Double;let language:String;let seconds:Double}
enum JobState { case idle, loading, running, stopping, done, stopped, failed }
final class Studio: ObservableObject {
    static let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Whisper Local",isDirectory:true).path
    static let resources=Bundle.main.resourceURL!.path
    static let engine=resources+"/Engine/whisper-worker"
    static let website=URL(string:"https://whisper.imoein.com")!
    static let repository=URL(string:"https://github.com/iMoein/whisper-local")!
    static let pythonPaths=["/opt/homebrew/bin/python3","/usr/local/bin/python3","/Library/Developer/CommandLineTools/usr/bin/python3","/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]
    static let ffmpegPaths=["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg","/opt/local/bin/ffmpeg"]
    static var python:String?{pythonPaths.first{FileManager.default.isExecutableFile(atPath:$0)}}
    static var ffmpeg:String?{ffmpegPaths.first{FileManager.default.isExecutableFile(atPath:$0) && FileManager.default.isExecutableFile(atPath:($0 as NSString).deletingLastPathComponent+"/ffprobe")}}
    @Published var modelDirectory=URL(fileURLWithPath:UserDefaults.standard.string(forKey:"modelDirectory") ?? root+"/Models",isDirectory:true)
    @Published var dependenciesReady=false
    let ids=["small","turbo","large"]
    let files=["ggml-small-q5_1.bin","ggml-large-v3-turbo-q5_0.bin","ggml-large-v3.bin"]
    let names=["Small Q5","Large V3 Turbo Q5","Large V3 Full"]
    let sizes:[Int64]=[190085487,574041195,3095033483]
    let languageCodes=["fa","en","auto","ar","tr","de","fr","es","nl","ru","zh","ja","ko","pt","it","hi","ur","az","uk","pl","ca","sv","id","fi","vi","he","el","ms","cs","ro","da","hu","ta","no","th","hr","bg","lt","la","mi","ml","cy","sk","te","lv","bn","sr","sl","kn","et","mk","br","eu","is","hy","ne","mn","bs","kk","sq","sw","gl","mr","pa","si","km","sn","yo","so","af","oc","ka","be","tg","sd","gu","am","yi","lo","uz","fo","ht","ps","tk","nn","mt","sa","lb","my","bo","tl","mg","as","tt","haw","ln","ha","ba","jw","su","yue"]
    @Published var speechLanguage=UserDefaults.standard.string(forKey:"speechLanguage") ?? "fa" {didSet{if !captureMode{UserDefaults.standard.set(speechLanguage,forKey:"speechLanguage")}}}
    @Published var page:WorkspacePage? = .transcript
    @Published var sidebarVisible=true
    @Published var inspectorVisible=true
    @Published var autoStarting=false
    private var autoStartSignature:[String]?
    private var jobSignature:[String]{[audio?.path ?? "",String(model),speechLanguage,start,destination.path,modelDirectory.path]}
    var startValid:Bool{guard let x=parseStart() else{return false};return duration<=0 || x<duration}
    var canRequestStart:Bool{
        audio != nil && startValid && volumeReady && dependenciesReady && !busy && !autoStarting && (selectedReady || (!downloadBusy && !externalPartial[model]))
    }
    @discardableResult func requestStart()->Bool{
        guard canRequestStart,confirmRestart() else{return false}
        if selectedReady{run();return true}
        autoStartSignature=jobSignature;autoStarting=true;beginDownload(model)
        if !downloadBusy{autoStartSignature=nil;autoStarting=false;return false}
        return true
    }
    func finishAutoStart(_ success:Bool){
        let shouldStart=success && autoStartSignature==jobSignature && selectedReady
        autoStartSignature=nil;autoStarting=false
        if shouldStart && saveProject(){run()}
    }
    @Published var duration:Double=0
    @Published var jobStart:Double=0
    @Published var processed:Double=0
    @Published var completed:[LiveSegment]=[]
    @Published var edits:[String:String]=[:]
    @Published var editingID:String?
    @Published var activeSegmentID:String?
    @Published var saveStatus=""
    @Published var saveFailed=false
    private var saveWork:DispatchWorkItem?
    private var playbackLimit:Double?
    private var playbackGeneration=0
    private var boundaryObserver:Any?
    var projectURL:URL?{stem.map{URL(fileURLWithPath:$0.path+".whisper.json")}}
    func segmentText(_ seg:LiveSegment)->String{TranscriptExport.text(seg,edits)}
    func edit(_ seg:LiveSegment,_ value:String){
        guard completed.contains(where:{$0.id==seg.id}) else{return}
        if value==seg.text{edits.removeValue(forKey:seg.id)}else{edits[seg.id]=value}
        scheduleSave()
    }
    func scheduleSave(){
        saveWork?.cancel()
        let work=DispatchWorkItem{[weak self] in _=self?.saveProject()}
        saveWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)
    }
    @discardableResult func saveProject()->Bool{
        saveWork?.cancel();saveWork=nil
        guard let url=projectURL,let audio=audio,!completed.isEmpty else{return edits.isEmpty}
        do{
            let project=TranscriptProject(schema:1,mediaPath:audio.path,duration:duration,start:jobStart,language:jobLanguage,segments:completed,edits:edits,processed:processed,finished:state == .done,elapsed:elapsed,detectedLanguage:detectedLanguage)
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            try encoder.encode(project).write(to:url,options:.atomic)
            saveFailed=false;saveStatus=tr("ویرایش‌ها ذخیره شدند","Project saved");return true
        }catch{
            saveFailed=true;saveStatus=tr("ذخیره پروژه ناموفق: ","Project save failed: ")+error.localizedDescription;return false
        }
    }
    func exportEdited(_ timed:Bool){
        guard !completed.isEmpty else{return}
        let panel=NSSavePanel();panel.canCreateDirectories=true;panel.directoryURL=destination
        panel.allowedContentTypes=[timed ? UTType(filenameExtension:"srt") ?? .plainText:.plainText]
        panel.nameFieldStringValue=(audio?.deletingPathExtension().lastPathComponent ?? "Transcript")+"-edited."+(timed ? "srt":"txt")
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let raw=stem.map{URL(fileURLWithPath:$0.path+(timed ? ".srt":".txt")).standardizedFileURL}
        guard url.standardizedFileURL != raw else{saveFailed=true;saveStatus=tr("فایل خام را بازنویسی نکنید.","Choose a different file from the raw transcript.");return}
        do{
            let text=timed ? TranscriptExport.subtitles(completed,edits):TranscriptExport.clean(completed,edits)
            try text.write(to:url,atomically:true,encoding:.utf8)
            saveFailed=false;saveStatus=tr("خروجی ویرایش‌شده ذخیره شد","Edited export saved")
        }catch{saveFailed=true;saveStatus=error.localizedDescription}
    }
    func openProject(){
        guard !busy,!autoStarting,saveProject() else{return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.json];panel.message=tr("فایل پروژه Whisper Local را انتخاب کنید","Choose a Whisper Local project")
        guard panel.runModal() == .OK,let url=panel.url else{return}
        _=loadProject(url)
    }
    @discardableResult func loadProject(_ url:URL)->Bool{
        guard !busy,!autoStarting,saveProject() else{return false}
        do{
            let project=try JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:url))
            guard project.schema==1,project.duration.isFinite,project.duration>0,project.start>=0,project.start<project.duration,
                Set(project.segments.map(\.id)).count==project.segments.count,
                project.segments.allSatisfy({$0.start.isFinite && $0.end.isFinite && $0.start>=0 && $0.end >= $0.start && $0.end<=project.duration+0.01}),
                url.lastPathComponent.hasSuffix(".whisper.json") else{throw CocoaError(.fileReadCorruptFile)}
            let source=URL(fileURLWithPath:project.mediaPath)
            guard FileManager.default.fileExists(atPath:source.path) else{saveFailed=true;saveStatus=tr("فایل صوتی اصلی در مسیر پروژه پیدا نشد.","Original media was not found at its saved path.");return false}
            setAudio(source)
            stem=URL(fileURLWithPath:String(url.path.dropLast(".whisper.json".count)))
            duration=project.duration;jobStart=project.start;start=Self.clock(project.start);jobLanguage=project.language
            completed=project.segments;edits=project.edits
            elapsed=project.elapsed ?? 0;detectedLanguage=project.detectedLanguage ?? (completed.last?.language ?? "")
            processed=min(sourceLength,max(0,project.processed ?? ((completed.map(\.end).max() ?? jobStart)-jobStart)))
            progress=sourceLength>0 ? min(100,processed/sourceLength*100):0
            state = project.finished==true ? .done:.stopped; if state == .done{progress=100};saveFailed=false;saveStatus=tr("پروژه برای ویرایش باز شد","Project reopened for editing");return true
        }catch{saveFailed=true;saveStatus=tr("باز کردن پروژه ناموفق: ","Could not open project: ")+error.localizedDescription;return false}
    }
    func confirmRestart()->Bool{
        guard !completed.isEmpty else{return true}
        guard saveProject() else{return false}
        let alert=NSAlert()
        alert.messageText=tr("تبدیل جدید آغاز شود؟","Start a new transcription?")
        alert.informativeText=tr("پروژه و متن قبلی محفوظ می‌مانند. تبدیل جدید فایل جداگانه خواهد داشت.","The previous project and raw transcript are preserved. A new transcription creates separate files.")
        alert.addButton(withTitle:tr("شروع جدید","Start new"));alert.addButton(withTitle:tr("انصراف","Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    func restartFromBeginning(){
        guard !busy,!autoStarting,audio != nil else{return}
        let old=start;start="00:00:00"
        guard canRequestStart else{start=old;return}
        if !requestStart(){start=old}
    }
    @Published var provisional:[LiveSegment]=[]
    @Published var detectedLanguage=""
    @Published var jobLanguage=""
    @Published var processingSeconds:Double=0
    @Published var playbackTime:Double=0
    @Published var playing=false
    let player=AVPlayer()
    private var playerObserver:Any?
    private var mediaTask:Task<Void,Never>?
    var segmentCount:Int{completed.count+provisional.count}
    var sourceLength:Double{max(0,duration-jobStart)}
    var coveredAudio:Double{min(sourceLength,max(processed,(provisional.map(\.end).max() ?? jobStart)-jobStart))}
    var remainingAudio:Double{max(0,sourceLength-coveredAudio)}
    var sourcePosition:Double{min(duration,jobStart+coveredAudio)}
    var eta:Double?{
        guard busy,processed>=10,processingSeconds>0,remainingAudio>0 else{return nil}
        return max(0,sourceLength-processed)*processingSeconds/processed
    }
    var effectiveLanguage:String{
        let requested=jobLanguage.isEmpty ? speechLanguage:jobLanguage
        if requested != "auto"{return languageName(requested)}
        return detectedLanguage.isEmpty ? tr("در انتظار تشخیص","Awaiting detection"):languageName(detectedLanguage)
    }
    static func clock(_ value:Double)->String{
        let n=Int(max(0,min(value.isFinite ? value:0,3599999)))
        return String(format:"%02d:%02d:%02d",n/3600,n/60%60,n%60)
    }
    func resetTranscript(){
        saveWork?.cancel();saveWork=nil;edits=[:];editingID=nil;saveStatus="";saveFailed=false;completed=[];provisional=[];processed=0;processingSeconds=0;detectedLanguage="";jobLanguage="";jobStart=0
    }
    func copyTranscript(){
        guard !completed.isEmpty else{return}
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TranscriptExport.clean(completed,edits),forType:.string)
    }
    func clearSegmentPlayback(){
        playbackGeneration+=1;playbackLimit=nil;activeSegmentID=nil
        if let observer=boundaryObserver{player.removeTimeObserver(observer);boundaryObserver=nil}
    }
    func playSegment(_ seg:LiveSegment){
        guard audio != nil else{return}
        if activeSegmentID==seg.id && playing{player.pause();playing=false;clearSegmentPlayback();return}
        clearSegmentPlayback();player.pause()
        let generation=playbackGeneration
        activeSegmentID=seg.id
        let end=min(duration>0 ? duration:seg.end,max(seg.start+0.12,seg.end))
        playbackTime=seg.start
        player.seek(to:CMTime(seconds:seg.start,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero){[weak self] ok in
            DispatchQueue.main.async{
                guard let self=self,self.playbackGeneration==generation else{return}
                guard ok,self.player.currentItem?.status != .failed else{
                    self.clearSegmentPlayback();self.saveFailed=true
                    self.saveStatus=self.tr("پخش این فایل در پلیر ممکن نیست.","This media cannot be played in the player.");return
                }
                self.playbackLimit=end
                self.boundaryObserver=self.player.addBoundaryTimeObserver(forTimes:[NSValue(time:CMTime(seconds:end,preferredTimescale:600))],queue:.main){[weak self] in
                    guard let self=self,self.playbackGeneration==generation else{return}
                    self.player.pause();self.playing=false;self.clearSegmentPlayback()
                }
                self.player.play();self.playing=true
            }
        }
    }
    func seek(_ seconds:Double){
        guard audio != nil else{return}
        clearSegmentPlayback()
        let time=max(0,min(seconds,duration>0 ? duration:seconds))
        player.seek(to:CMTime(seconds:time,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        playbackTime=time
    }
    func togglePlayback(){
        guard audio != nil else{return}
        if playing{player.pause();playing=false;clearSegmentPlayback()}
        else{clearSegmentPlayback();if playbackTime>=duration && duration>0{seek(0)};player.play();playing=true}
    }
    @Published var partialBytes:[Int64]=[0,0,0]
    @Published var externalPartial=[false,false,false]
    @Published var downloading:Int?
    @Published var downloadState=""
    @Published var downloadError=""
    private var downloadProc:Process?
    private var downloadBuffer=Data()
    private var pauseRequested=false
    let captureMode=CommandLine.arguments.contains("--capture-ui")
    var downloadBusy:Bool{downloadProc != nil}
    var displayModelPath:String{captureMode ? "~/Library/Application Support/Whisper Local/Models" : modelDirectory.path}
    var displayOutputPath:String{captureMode ? "~/Documents/Whisper Local" : destination.path}
    func languageName(_ code:String)->String{
        if code=="auto"{return tr("تشخیص خودکار","Auto-detect")}
        if code=="fa"{return tr("فارسی","Persian")}
        let loc=Locale(identifier:fa ? "fa_IR":"en_US")
        return (loc.localizedString(forLanguageCode:code) ?? code).capitalized(with:loc)+" ("+code.uppercased()+")"
    }
    @Published var fa=UserDefaults.standard.object(forKey:"interfaceFa") as? Bool ?? true { didSet {if !captureMode{UserDefaults.standard.set(fa,forKey:"interfaceFa")}} }
    @Published var model=UserDefaults.standard.object(forKey:"selectedModel") as? Int ?? 1 {didSet{if !captureMode{UserDefaults.standard.set(model,forKey:"selectedModel")}}}
    @Published var audio:URL?
    @Published var destination=URL(fileURLWithPath:UserDefaults.standard.string(forKey:"outputDirectory") ?? FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("Whisper Local",isDirectory:true).path,isDirectory:true)
    @Published var start="00:00:00"
    @Published var state:JobState = .idle
    @Published var progress=0.0
    @Published var error=""
    @Published var stem:URL?
    @Published var modelReady=[false,false,false]
    @Published var downloadBytes:Int64=0
    @Published var volumeReady=true
    @Published var elapsed=0.0
    @Published var lastLog=""
    private var startDate:Date?
    private var timer:AnyCancellable?
    private var proc:Process?
    private var pending=Data()
    private var stopRequested=false
    var busy:Bool { proc != nil }
    var selectedReady:Bool {modelReady.indices.contains(model) && modelReady[model]}
    init(){
        if !ids.indices.contains(model){model=1};if !languageCodes.contains(speechLanguage){speechLanguage="fa"}
        try? FileManager.default.createDirectory(atPath:Self.root+"/Models",withIntermediateDirectories:true)
        playerObserver=player.addPeriodicTimeObserver(forInterval:CMTime(seconds:0.25,preferredTimescale:600),queue:.main){[weak self] time in
            guard let self=self else{return}
            if time.seconds.isFinite && abs(self.playbackTime-time.seconds)>0.05{self.playbackTime=time.seconds}
            if let end=self.playbackLimit,self.player.rate>0,time.seconds>=end{
                self.player.pause();self.clearSegmentPlayback()
            }
            let active=self.player.rate>0;if self.playing != active{self.playing=active}
        }
        refresh()
        timer=Timer.publish(every:1.5,on:.main,in:.common).autoconnect().sink{[weak self] _ in self?.refresh()}
    }
    func tr(_ f:String,_ e:String)->String{fa ? f:e}
    func refresh(){
        volumeReady=FileManager.default.isExecutableFile(atPath:Self.engine) && FileManager.default.fileExists(atPath:modelDirectory.path)
        dependenciesReady=Self.python != nil && Self.ffmpeg != nil
        modelReady=files.enumerated().map{i,name in
            guard let a=try? FileManager.default.attributesOfItem(atPath:modelDirectory.path+"/"+name),let n=a[.size] as? NSNumber else{return false}
            return n.int64Value==sizes[i]
        }
        externalPartial=files.map{FileManager.default.fileExists(atPath:modelDirectory.appendingPathComponent($0+".part").path)}
        partialBytes=files.enumerated().map{i,name in
            if modelReady[i]{return sizes[i]}
            let suffix=externalPartial[i] ? ".part" : ".download.part"
            let a=try? FileManager.default.attributesOfItem(atPath:modelDirectory.appendingPathComponent(name+suffix).path)
            return min(sizes[i],(a?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        downloadBytes=partialBytes[2]
        if busy,let date=startDate{elapsed=Date().timeIntervalSince(date)}
    }
    func beginDownload(_ i:Int){
        guard !downloadBusy,!busy,!modelReady[i],!externalPartial[i],let python=Self.python else{return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:python)
        task.arguments=[Self.resources+"/download_model.py",ids[i],modelDirectory.path]
        task.standardOutput=pipe;task.standardError=pipe
        downloadProc=task;downloading=i;downloadState="DOWNLOADING";downloadError="";pauseRequested=false;downloadBuffer=Data()
        pipe.fileHandleForReading.readabilityHandler={[weak self] handle in
            let data=handle.availableData
            if data.isEmpty{handle.readabilityHandler=nil;return}
            DispatchQueue.main.async{self?.consumeDownload(data)}
        }
        task.terminationHandler={[weak self] task in DispatchQueue.main.async{
            guard let self=self else{return}
            self.downloadProc=nil;self.downloading=nil;self.refresh()
            if self.pauseRequested || task.terminationStatus==130{self.downloadState="PAUSED"}
            else if task.terminationStatus==0 && self.modelReady[i]{self.downloadState="DONE"}
            else{self.downloadState="ERROR";if self.downloadError.isEmpty{self.downloadError=self.tr("دانلود کامل نشد؛ دوباره ادامه دهید.","Download incomplete; resume to retry.")}}
            if self.autoStarting{self.finishAutoStart(task.terminationStatus==0 && self.modelReady[i] && !self.pauseRequested)}
        }}
        do{try task.run()}catch{downloadProc=nil;downloading=nil;downloadState="ERROR";downloadError=error.localizedDescription;finishAutoStart(false)}
    }
    func consumeDownload(_ data:Data){
        downloadBuffer.append(data)
        while let nl=downloadBuffer.firstIndex(of:10){
            let line=String(decoding:downloadBuffer.prefix(upTo:nl),as:UTF8.self);downloadBuffer.removeSubrange(...nl)
            if line.hasPrefix("ERROR "){downloadError=String(line.dropFirst(6))}
            else if line.hasPrefix("DOWNLOADING"){downloadState="DOWNLOADING"}
            else if ["VERIFYING","RETRYING","PAUSED","DONE"].contains(line){downloadState=line}
        }
    }
    func pauseDownload(){guard let p=downloadProc,p.isRunning else{return};pauseRequested=true;autoStartSignature=nil;autoStarting=false;downloadState="PAUSING";p.terminate()}
    var downloadTitle:String{
        switch downloadState {
        case "VERIFYING":return tr("در حال بررسی صحت فایل","Verifying SHA-256")
        case "RETRYING":return tr("تلاش مجدد پس از قطع ارتباط","Retrying connection")
        case "PAUSING":return tr("در حال توقف دانلود","Pausing download")
        case "PAUSED":return tr("دانلود متوقف شده؛ فایل ناقص محفوظ است","Paused; partial file preserved")
        case "DONE":return tr("مدل دانلود و تایید شد","Model downloaded and verified")
        case "ERROR":return tr("دانلود نیاز به بررسی دارد","Download needs attention")
        default:return tr("در حال دریافت مدل","Downloading model")
        }
    }
    func pickAudio(){
        guard !busy,!autoStarting else{return}
        let panel=NSOpenPanel()
        panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.audio,.movie,.mpeg4Movie]
        panel.message=tr("فایل صوتی یا ویدیویی را انتخاب کنید","Choose an audio or video file")
        if panel.runModal() == .OK,let url=panel.url{setAudio(url)}
    }
    func setAudio(_ url:URL){
        guard !busy,!autoStarting,url.isFileURL else{return}
        guard saveProject() else{return}
        mediaTask?.cancel();clearSegmentPlayback();player.pause();playing=false;playbackTime=0
        audio=url;state = .idle;error="";progress=0;stem=nil;elapsed=0;duration=0;resetTranscript();page = .transcript
        let asset=AVURLAsset(url:url)
        player.replaceCurrentItem(with:AVPlayerItem(asset:asset))
        mediaTask=Task { @MainActor [weak self] in
            if let d=try? await asset.load(.duration),d.seconds.isFinite,d.seconds>0,!Task.isCancelled,self?.audio==url{self?.duration=d.seconds}
        }
    }
    func pickModels(){
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=modelDirectory
        if panel.runModal() == .OK,let url=panel.url{modelDirectory=url;UserDefaults.standard.set(url.path,forKey:"modelDirectory");refresh()}
    }
    func openModels(){
        try? FileManager.default.createDirectory(at:modelDirectory,withIntermediateDirectories:true)
        NSWorkspace.shared.open(modelDirectory)
    }
    func pickDestination(){
        guard !busy,!autoStarting else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=destination
        if panel.runModal() == .OK,let url=panel.url{destination=url;UserDefaults.standard.set(url.path,forKey:"outputDirectory")}
    }
    func openFolder(){do{try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true);NSWorkspace.shared.open(destination)}catch{fail(error.localizedDescription)}}
    func openResult(_ ext:String){guard let stem=stem else{return};let url=URL(fileURLWithPath:stem.path+"."+ext);if FileManager.default.fileExists(atPath:url.path){NSWorkspace.shared.open(url)}}
    func parseStart()->Double?{TimecodeMask.seconds(start)}
    func fail(_ message:String){error=message;state = .failed}
    func run(){
        guard let audio=audio,!busy else{return}
        refresh()
        guard dependenciesReady,volumeReady,selectedReady else{fail(tr("مدل یا حافظه اکسترنال آماده نیست.","The model or external drive is not ready."));return}
        guard let seconds=parseStart() else{fail(tr("زمان شروع را مانند 19:30 یا 01:19:30 وارد کنید.","Enter a start time such as 19:30 or 01:19:30."));return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:Self.python!)
        task.arguments=[Self.resources+"/transcribe.py",audio.path,"--start",String(seconds),"--output",destination.path,"--model",ids[model],"--models",modelDirectory.path,"--engine",Self.engine,"--ffmpeg",Self.ffmpeg!,"--language",speechLanguage]
        task.standardOutput=pipe;task.standardError=pipe
        guard saveProject() else{return}
        clearSegmentPlayback();player.pause();playing=false;resetTranscript();jobStart=seconds;page = .transcript
        pending=Data();progress=0;error="";lastLog="";stem=nil;elapsed=0;state = .loading;stopRequested=false
        proc=task;startDate=Date()
        do{
            try task.run()
            DispatchQueue.global(qos:.userInitiated).async{[weak self] in
                let h=pipe.fileHandleForReading
                while true{
                    let data=h.availableData
                    if data.isEmpty{break}
                    DispatchQueue.main.async{self?.consume(data)}
                }
                task.waitUntilExit()
                let status=task.terminationStatus
                DispatchQueue.main.async{
                    guard let self=self else{return}
                    self.proc=nil;self.provisional=[]
                    if let date=self.startDate{self.elapsed=Date().timeIntervalSince(date)}
                    if self.stopRequested || status==130{self.state = .stopped}
                    else if status==0{self.state = .done;self.progress=100}
                    else{self.fail(self.lastLog.isEmpty ? self.tr("پردازش ناموفق بود. فایل گزارش را بررسی کنید.","Transcription failed. Check the log file."):self.lastLog)}
                    _=self.saveProject()
                }
            }
        }catch{proc=nil;fail(error.localizedDescription)}
    }
    func consume(_ data:Data){
        pending.append(data)
        while let nl=pending.firstIndex(of:10){
            let line=String(decoding:pending.prefix(upTo:nl),as:UTF8.self);pending.removeSubrange(...nl)
            if line.hasPrefix("OUTPUT "){stem=URL(fileURLWithPath:String(line.dropFirst(7)))}
            else if line.hasPrefix("MEDIA "),let event=decode(MediaEvent.self,line,6){
                duration=event.duration;jobStart=event.start;jobLanguage=event.requested;detectedLanguage=event.requested=="auto" ? "":event.requested
            }
            else if line.hasPrefix("READY "){if !stopRequested{state = .running}}
            else if line.hasPrefix("CHUNK "){provisional=[]}
            else if line.hasPrefix("LIVE "),let seg=decode(LiveSegment.self,line,5){
                if let i=provisional.firstIndex(where:{$0.id==seg.id}){provisional[i]=seg}else{provisional.append(seg)}
                if !seg.language.isEmpty{detectedLanguage=seg.language}
            }
            else if line.hasPrefix("COMMIT "),let event=decode(CommitEvent.self,line,7){
                completed.append(contentsOf:event.segments);provisional=[];processed=event.processed;processingSeconds=event.seconds;scheduleSave()
                if !event.language.isEmpty{detectedLanguage=event.language}
            }
            else if line.hasPrefix("PROGRESS "),let n=Double(line.dropFirst(9)){
                progress=max(0,min(100,n));if busy && !stopRequested{state = .running}
            }else if !line.hasPrefix("DONE "){lastLog=line}
        }
    }
    func decode<T:Decodable>(_ type:T.Type,_ line:String,_ offset:Int)->T?{
        try? JSONDecoder().decode(type,from:Data(line.dropFirst(offset).utf8))
    }
    func stop(){guard let p=proc else{return};stopRequested=true;state = .stopping;if p.isRunning{p.terminate()}}
    var stateTitle:String{
        switch state{
        case .idle:return tr("آماده شروع","Ready to transcribe")
        case .loading:return tr("در حال بارگذاری مدل","Loading model")
        case .running:return tr("در حال تبدیل صوت به متن","Transcribing")
        case .stopping:return tr("در حال توقف امن","Stopping safely")
        case .done:return tr("تبدیل تکمیل شد","Transcription complete")
        case .stopped:return tr("پردازش متوقف شد","Transcription stopped")
        case .failed:return tr("نیاز به بررسی","Attention required")
        }
    }
    var elapsedText:String{let n=Int(elapsed);return String(format:"%02d:%02d:%02d",n/3600,n/60%60,n%60)}
}

struct Panel<Content:View>:View {
    let content:Content
    init(@ViewBuilder content:()->Content){self.content=content()}
    var body:some View {
        content.padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(RoundedRectangle(cornerRadius:16).fill(Color(nsColor:.controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.primary.opacity(0.09),lineWidth:1))
    }
}
struct ChoiceItem:Identifiable {
    let id:String
    let title:String
    var subtitle:String=""
    var icon:String=""
}
struct ChoiceRow:View {
    let title:String
    let icon:String
    let value:String
    let items:[ChoiceItem]
    let selection:String
    let fa:Bool
    let enabled:Bool
    let searchable:Bool
    let choose:(String)->Void
    @State private var open=false
    @State private var query=""
    @FocusState private var searchFocus:Bool
    @Environment(\.colorScheme) var scheme
    var font:Font{fa ? .custom("Vazirmatn-Regular",size:13):.system(size:13)}
    var filtered:[ChoiceItem]{
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return term.isEmpty ? items:items.filter{ $0.title.localizedCaseInsensitiveContains(term) || $0.subtitle.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)}
    }
    var body:some View {
        Button{query="";open=true}label:{
            HStack(spacing:10){
                Image(systemName:icon).font(.system(size:15)).foregroundStyle(.secondary).frame(width:22)
                VStack(alignment:.leading,spacing:4){
                    Text(title).font(font).foregroundStyle(.primary)
                    Text(value).font(font).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:8)
                Image(systemName:"chevron.up.chevron.down").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal,12).padding(.vertical,11)
                .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:10))
        .disabled(!enabled)
        .accessibilityLabel(title).accessibilityValue(value)
        .popover(isPresented:$open,arrowEdge:.bottom){
            VStack(alignment:.leading,spacing:9){
                Text(title).font(fa ? .custom("Vazirmatn-SemiBold",size:15):.system(size:15,weight:.semibold)).padding(.horizontal,4)
                if searchable{
                    HStack{
                        Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                        TextField(fa ? "جستجوی زبان…":"Search languages…",text:$query).textFieldStyle(.plain).focused($searchFocus).font(font)
                        if !query.isEmpty{Button{query=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)}
                    }.padding(9).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
                }
                ScrollView{
                    LazyVStack(spacing:2){
                        ForEach(filtered){item in
                            Button{choose(item.id);open=false}label:{
                                HStack(spacing:10){
                                    if !item.icon.isEmpty{Image(systemName:item.icon).frame(width:20).foregroundStyle(.secondary)}
                                    VStack(alignment:.leading,spacing:3){
                                        Text(item.title).font(font).foregroundStyle(.primary)
                                        if !item.subtitle.isEmpty{Text(item.subtitle).font(fa ? .custom("Vazirmatn-Regular",size:11):.system(size:11)).foregroundStyle(.secondary)}
                                    }
                                    Spacer()
                                    if selection==item.id{Image(systemName:"checkmark").font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentColor)}
                                }.padding(9).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background(selection==item.id ? (scheme == .dark ? Color(white:0.24):Color(white:0.91)):Color.clear,in:RoundedRectangle(cornerRadius:8))
                                .accessibilityAddTraits(selection==item.id ? .isSelected:[])
                        }
                        if filtered.isEmpty{Text(fa ? "نتیجه‌ای یافت نشد":"No results").font(font).foregroundStyle(.secondary).padding(20)}
                    }
                }.frame(height:searchable ? 300:CGFloat(min(5,items.count))*52)
            }.padding(14).frame(width:315)
                .environment(\.layoutDirection,fa ? .rightToLeft:.leftToRight)
                .onAppear{if searchable{searchFocus=true}}
        }
    }
}
enum TimecodeMask {
    static func digits(_ text:String)->String{
        text.compactMap{c in c.wholeNumberValue.flatMap{$0 < 10 ? String($0):nil}}.joined()
    }
    static func grouped(_ raw:String)->String{
        let d=Array(digits(raw).prefix(6))
        return stride(from:0,to:d.count,by:2).map{String(d[$0..<min($0+2,d.count)])}.joined(separator:":")
    }
    static func canonical(_ raw:String)->String{
        let d=String(digits(raw).prefix(6))
        return grouped(String(repeating:"0",count:6-d.count)+d)
    }
    static func local(_ text:String,_ fa:Bool)->String{
        guard fa else{return text}
        let chars=Array("۰۱۲۳۴۵۶۷۸۹")
        return text.map{c in c.wholeNumberValue.flatMap{$0<10 ? String(chars[$0]):nil} ?? String(c)}.joined()
    }
    static func seconds(_ text:String)->Double?{
        let d=digits(text)
        guard d.count<=6 else{return nil}
        let parts=canonical(d).split(separator:":").compactMap{Int($0)}
        guard parts.count==3,parts[1]<60,parts[2]<60 else{return nil}
        return Double(parts[0]*3600+parts[1]*60+parts[2])
    }
}
struct MaskedTimeInput:NSViewRepresentable {
    @Binding var value:String
    let fa:Bool
    @Environment(\.isEnabled) var enabled
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->NSTextField{
        let field=NSTextField()
        field.isBordered=true;field.isBezeled=true;field.bezelStyle = .roundedBezel
        field.alignment = .center;field.baseWritingDirection = .leftToRight
        field.delegate=context.coordinator
        field.cell?.usesSingleLineMode=true
        field.setAccessibilityLabel(fa ? "زمان شروع؛ ساعت، دقیقه و ثانیه":"Start time; hours, minutes, seconds")
        return field
    }
    func updateNSView(_ field:NSTextField,context:Context){
        context.coordinator.parent=self
        field.isEnabled=enabled
        field.font=fa ? NSFont(name:"Vazirmatn-Medium",size:16):NSFont.monospacedDigitSystemFont(ofSize:16,weight:.medium)
        field.placeholderString=TimecodeMask.local("00:00:00",fa)
        if field.currentEditor()==nil{
            let display=TimecodeMask.local(TimecodeMask.canonical(value),fa)
            if field.stringValue != display{field.stringValue=display}
        }
    }
    final class Coordinator:NSObject,NSTextFieldDelegate{
        var parent:MaskedTimeInput
        init(_ parent:MaskedTimeInput){self.parent=parent}
        func controlTextDidBeginEditing(_ notification:Notification){
            if let field=notification.object as? NSTextField{
                DispatchQueue.main.async{if let editor=field.currentEditor() as? NSTextView{editor.selectAll(nil)}}
            }
        }
        func controlTextDidChange(_ notification:Notification){
            guard let field=notification.object as? NSTextField,let editor=field.currentEditor() as? NSTextView else{return}
            let raw=editor.string
            let pos=min(editor.selectedRange().location,(raw as NSString).length)
            let prefix=(raw as NSString).substring(to:pos)
            let before=TimecodeMask.digits(prefix).count
            let formatted=TimecodeMask.local(TimecodeMask.grouped(raw),parent.fa)
            if formatted != raw{
                editor.string=formatted
                var offset=0;var seen=0
                for c in formatted {
                    if seen>=before{break}
                    offset+=1
                    if c.wholeNumberValue != nil{seen+=1}
                }
                editor.setSelectedRange(NSRange(location:min(offset,(formatted as NSString).length),length:0))
            }
            parent.value=TimecodeMask.canonical(raw)
        }
        func controlTextDidEndEditing(_ notification:Notification){
            guard let field=notification.object as? NSTextField else{return}
            let canonical=TimecodeMask.canonical(field.stringValue)
            parent.value=canonical
            field.stringValue=TimecodeMask.local(canonical,parent.fa)
        }
    }
}
struct TimecodeField:View {
    @Binding var value:String
    let fa:Bool
    let maximum:Double
    var invalid:Bool{
        guard let seconds=TimecodeMask.seconds(value) else{return true}
        return maximum>0 && seconds>=maximum
    }
    var body:some View{
        VStack(alignment:.leading,spacing:6){
            MaskedTimeInput(value:$value,fa:fa).frame(height:30)
                .environment(\.layoutDirection,.leftToRight)
            if invalid{Text(fa ? "زمان شروع معتبر نیست.":"Enter a valid start time.").font(fa ? .custom("Vazirmatn-Regular",size:11):.system(size:11)).foregroundStyle(.red)}
        }
    }
}

// One width allocator for all three panes; no nested AppKit split view caches.
struct WorkspaceWidths {
    static let divider:CGFloat=8
    let sidebar:CGFloat
    let inspector:CGFloat
    let detail:CGFloat
    let transcript:CGFloat
    init(total:CGFloat,showSidebar:Bool,showInspector:Bool,sidebarWanted:CGFloat,inspectorWanted:CGFloat){
        let handles=(showSidebar ? Self.divider:0)+(showInspector ? Self.divider:0)
        let available=max(0,total-handles)
        let centerFloor=min(340,available)
        let inspectorFloor=showInspector ? min(250,max(0,available-centerFloor)):0
        sidebar=showSidebar ? max(0,min(max(160,min(260,sidebarWanted)),available-centerFloor-inspectorFloor)):0
        inspector=showInspector ? max(0,min(max(250,min(370,inspectorWanted)),available-sidebar-centerFloor)):0
        detail=max(0,total-sidebar-(showSidebar ? Self.divider:0))
        transcript=max(0,detail-inspector-(showInspector ? Self.divider:0))
    }
}
struct StudioView:View {
    @ObservedObject var s:Studio
    @State private var hovering=false
    @Environment(\.colorScheme) var scheme
    var accent:Color{scheme == .dark ? Color(red:0.35,green:0.83,blue:0.85):Color(red:0.04,green:0.43,blue:0.47)}
    var numberFont:Font{uiFont(15,.medium).monospacedDigit()}
    func t(_ f:String,_ e:String)->String{s.tr(f,e)}
    func uiFont(_ size:CGFloat,_ weight:Font.Weight = .regular)->Font{
        guard s.fa else{return .system(size:size,weight:weight)}
        let name=weight == .semibold || weight == .bold ? "Vazirmatn-SemiBold" : weight == .medium ? "Vazirmatn-Medium" : "Vazirmatn-Regular"
        return NSFont(name:name,size:size) != nil ? .custom(name,size:size) : .system(size:size,weight:weight)
    }
    func label(_ icon:String,_ title:String)->some View {
        Label(title,systemImage:icon).font(uiFont(15,.semibold))
    }
    func pill(_ text:String,_ color:Color)->some View{
        Text(text).font(uiFont(11,.medium)).foregroundStyle(color)
            .padding(.horizontal,9).padding(.vertical,5).background(color.opacity(0.10),in:Capsule())
    }
    @FocusState private var editorFocus:String?
    @State private var followLive=true
    @State private var search=""
    @State private var sidebarWanted:CGFloat=194
    @State private var inspectorWanted:CGFloat=308
    @State private var sidebarDrag:CGFloat?
    @State private var inspectorDrag:CGFloat?

    var body:some View {
        GeometryReader{geo in
            let showInspector=s.inspectorVisible && (s.page ?? .transcript) == .transcript
            let w=WorkspaceWidths(total:geo.size.width,showSidebar:s.sidebarVisible,showInspector:showInspector,sidebarWanted:sidebarWanted,inspectorWanted:inspectorWanted)
            HStack(spacing:0){
                if s.sidebarVisible{
                    List{
                        Section{
                            sidebarRow(.transcript,t("رونویسی","Transcription"),"waveform.and.mic")
                            sidebarRow(.models,t("مدل‌ها","Models"),"cpu")
                            sidebarRow(.settings,t("تنظیمات","Settings"),"gearshape")
                            sidebarRow(.about,t("درباره","About"),"info.circle")
                        }
                    }.listStyle(.sidebar)
                        .scrollContentBackground(.hidden)
                        .frame(width:w.sidebar,height:geo.size.height)
                        .background(.regularMaterial)
                        .clipped()
                    resizeDivider(isSidebar:true,actual:w.sidebar)
                }
                Group{
                    switch s.page ?? .transcript{
                    case .transcript: workspace(w)
                    case .models: management
                    case .settings: preferences
                    case .about: aboutPage
                    }
                }
                .frame(width:w.detail,height:geo.size.height)
                .clipped()
            }.frame(width:geo.size.width,height:geo.size.height,alignment:.leading)
                .clipped()
        }
        .tint(accent)
        .font(uiFont(14))
        .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .environment(\.locale,Locale(identifier:s.fa ? "fa_IR":"en_US"))
        .frame(minWidth:780,minHeight:580)
    }

    func resizeDivider(isSidebar:Bool,actual:CGFloat)->some View{
        Rectangle().fill(Color.clear)
            .overlay(Rectangle().fill(Color(nsColor:.separatorColor)).frame(width:1))
            .frame(width:WorkspaceWidths.divider)
            .contentShape(Rectangle())
            .onHover{hover in if hover{NSCursor.resizeLeftRight.set()}else{NSCursor.arrow.set()}}
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
                .onChanged{value in
                    let direction:CGFloat=s.fa ? -1:1
                    if isSidebar{
                        if sidebarDrag==nil{sidebarDrag=actual}
                        sidebarWanted=max(160,min(260,(sidebarDrag ?? actual)+direction*value.translation.width))
                    }else{
                        if inspectorDrag==nil{inspectorDrag=actual}
                        inspectorWanted=max(250,min(370,(inspectorDrag ?? actual)-direction*value.translation.width))
                    }
                }
                .onEnded{_ in if isSidebar{sidebarDrag=nil}else{inspectorDrag=nil}})
            .accessibilityLabel(isSidebar ? t("تغییر عرض سایدبار","Resize sidebar"):t("تغییر عرض تنظیمات","Resize inspector"))
            .accessibilityAdjustableAction{direction in
                let delta:CGFloat=direction == .increment ? 12:-12
                if isSidebar{sidebarWanted=max(160,min(260,actual+delta))}
                else{inspectorWanted=max(250,min(370,actual+delta))}
            }
    }

    func sidebarRow(_ page:WorkspacePage,_ title:String,_ icon:String)->some View{
        Button{
            s.page=page
        }label:{
            HStack(spacing:9){Image(systemName:icon).font(.system(size:14)).frame(width:19);Text(title).font(uiFont(13,s.page==page ? .semibold:.regular))}
                .foregroundStyle(s.page==page ? accent:(scheme == .dark ? Color.white:Color.black))
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.vertical,5)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .listRowBackground(s.page==page ? accent.opacity(0.15):Color.clear)
        .accessibilityAddTraits(s.page==page ? .isSelected:[])
    }
    func workspace(_ w:WorkspaceWidths)->some View{
        VStack(spacing:0){
            HStack(alignment:.center,spacing:12){
                VStack(alignment:.leading,spacing:4){
                    Text(t("استودیوی رونویسی","Transcription studio")).font(uiFont(24,.semibold))
                    Text(s.audio?.lastPathComponent ?? t("فایل صوتی یا ویدیویی را وارد کنید","Import an audio or video file")).font(uiFont(12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength:12)
                if s.busy {
                    Button(role:.destructive){s.stop()}label:{Label(t("توقف","Stop"),systemImage:"stop.fill")}
                        .buttonStyle(.bordered).controlSize(.large).disabled(s.state == .stopping)
                }else if s.autoStarting{
                    Button{s.pauseDownload()}label:{Label(t("توقف دانلود","Pause download"),systemImage:"pause.fill")}.buttonStyle(.bordered)
                }else{
                    Button{_=s.requestStart()}label:{Label(s.selectedReady ? t("شروع تبدیل","Transcribe"):t("دانلود و تبدیل","Download & transcribe"),systemImage:s.selectedReady ? "play.fill":"arrow.down.circle")}
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!s.canRequestStart)
                        .keyboardShortcut(.return,modifiers:[.command])
                }
                Menu{
                    Button(t("شروع تبدیل از ابتدا","Transcribe from beginning")){s.restartFromBeginning()}
                        .disabled(s.busy || s.autoStarting || s.audio==nil)
                    Button(t("باز کردن پروژه","Open project")){s.openProject()}.disabled(s.busy || s.autoStarting)
                }label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).fixedSize()
                Button{s.inspectorVisible.toggle()}label:{Image(systemName:s.fa ? "sidebar.left":"sidebar.right")}
                    .buttonStyle(.bordered).controlSize(.large)
                    .help(t("نمایش تنظیمات پردازش","Toggle inspector"))
                    .accessibilityLabel(t("نمایش تنظیمات پردازش","Toggle inspector"))
            }.padding(.horizontal,22).padding(.vertical,17)
            Divider()
            HStack(spacing:0){
                VStack(spacing:0){
                    timeline(w.transcript)
                    Divider()
                    transcriptArea
                    Divider()
                    playerBar
                }.frame(width:w.transcript).frame(maxHeight:.infinity).clipped()
                if s.inspectorVisible{
                    resizeDivider(isSidebar:false,actual:w.inspector)
                    inspector.frame(width:w.inspector).frame(maxHeight:.infinity).clipped()
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
        }.background(Color(nsColor:.windowBackgroundColor))
    }

    var importSection:some View{
        VStack(alignment:.leading,spacing:9){
            Button{ s.pickAudio() }label:{
                HStack(spacing:9){
                    Image(systemName:s.audio == nil ? "plus.circle":"waveform").font(.system(size:22))
                    VStack(alignment:.leading,spacing:4){
                        Text(s.audio?.lastPathComponent ?? t("انتخاب فایل","Choose media")).font(uiFont(12,.medium)).lineLimit(2)
                        Text(s.duration>0 ? localizedDigits(Studio.clock(s.duration)):"MP3 · M4A · WAV · MP4").font(uiFont(11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(5)
            }.buttonStyle(.bordered).disabled(s.busy || s.autoStarting)
            .onDrop(of:[UTType.fileURL.identifier],isTargeted:$hovering){providers in
                guard !s.busy,!s.autoStarting,let provider=providers.first else{return false}
                _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}}
                return true
            }
            VStack(alignment:.leading,spacing:7){
                Text(t("شروع از","Start at")).font(uiFont(12,.medium))
                TimecodeField(value:$s.start,fa:s.fa,maximum:s.duration).disabled(s.busy || s.autoStarting)
                HStack{
                    Button{ s.start="00:00:00" }label:{Label(t("صفر کردن زمان","Reset time"),systemImage:"backward.end")}.disabled(s.busy || s.autoStarting || s.start=="00:00:00")
                    if s.audio != nil && !s.completed.isEmpty{Button(t("شروع از ابتدا","Start over")){s.restartFromBeginning()}.disabled(s.busy || s.autoStarting)}
                }.buttonStyle(.bordered)
                Text(t("ساعت:دقیقه:ثانیه؛ مثلا ۰۰:۱۹:۳۰","HH:MM:SS; for example 00:19:30")).font(uiFont(11)).foregroundStyle(.secondary)
            }
        }
    }

    func timeline(_ width:CGFloat)->some View{
        VStack(alignment:.leading,spacing:12){
            HStack(spacing:8){
                Image(systemName:s.state == .failed ? "exclamationmark.circle.fill":s.state == .done ? "checkmark.circle.fill":s.busy ? "waveform":"circle")
                    .foregroundStyle(s.state == .failed ? Color.red:s.state == .done ? Color.green:accent)
                Text(s.autoStarting ? t("در حال دریافت مدل","Downloading required model"):s.stateTitle).font(uiFont(13,.medium))
                Spacer()
                Text(s.effectiveLanguage).font(uiFont(12)).foregroundStyle(.secondary)
                Text(localizedDigits("\(s.autoStarting ? Int(100*Double(s.partialBytes[s.model])/Double(s.sizes[s.model])):Int(s.progress))%")).font(uiFont(17,.semibold).monospacedDigit())
            }
            if s.autoStarting{ProgressView(value:Double(s.partialBytes[s.model]),total:Double(s.sizes[s.model]))}else if s.state == .loading || s.state == .stopping{ProgressView()}else{ProgressView(value:s.progress,total:100).accessibilityLabel(t("پیشرفت پردازش","Transcription progress"))}
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:14,alignment:.topLeading),count:width<490 ? 2:4),alignment:.leading,spacing:10){
                metric(t("پردازش‌شده","Audio processed"),Studio.clock(s.coveredAudio))
                metric(t("باقی‌مانده صوت","Audio remaining"),s.duration>0 ? Studio.clock(s.remainingAudio):"—")
                metric(t("زمان پردازش","Elapsed"),Studio.clock(s.elapsed))
                metric(t("برآورد پایان","ETA"),s.eta.map(Studio.clock) ?? "—")
            }
            if s.duration>0{
                Text(t("موقعیت در فایل: ","Source position: ")+localizedDigits(Studio.clock(s.sourcePosition)+" / "+Studio.clock(s.duration)))
                    .font(uiFont(11)).foregroundStyle(.secondary).monospacedDigit()
            }
            if s.state == .failed{Text(s.error).font(uiFont(12)).foregroundStyle(.red).textSelection(.enabled).lineLimit(4)}
        }.padding(18)
    }
    func metric(_ caption:String,_ value:String)->some View{
        VStack(alignment:.leading,spacing:5){
            Text(caption).font(uiFont(11)).foregroundStyle(.secondary).lineLimit(2)
            Text(localizedDigits(value)).font(numberFont).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText()).environment(\.layoutDirection,.leftToRight)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    var matchingSegments:[LiveSegment]{
        let all=s.completed+s.provisional
        return search.isEmpty ? all:all.filter{s.segmentText($0).localizedCaseInsensitiveContains(search) || s.editingID==$0.id}
    }
    var transcriptArea:some View{
        VStack(spacing:0){
            HStack(spacing:8){
                Text(t("متن","Transcript")).font(uiFont(15,.semibold))
                Text(localizedDigits(String(s.completed.count))).font(uiFont(12).monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength:2)
                if s.busy{
                    Toggle(t("دنبال کردن متن","Follow live"),isOn:$followLive).toggleStyle(.switch).controlSize(.small).font(uiFont(11))
                }
                if !s.completed.isEmpty{
                    Button{s.exportEdited(false)}label:{Image(systemName:"square.and.arrow.down")}.buttonStyle(.bordered)
                        .help(t("ذخیره متن یکپارچه","Save clean text"))
                }
                Menu{
                    Button(t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)")){s.exportEdited(false)}.disabled(s.completed.isEmpty)
                    Button(t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)")){s.exportEdited(true)}.disabled(s.completed.isEmpty)
                    Button(t("ذخیره پروژه","Save project")){_=s.saveProject()}.disabled(s.completed.isEmpty)
                    Divider()
                    Button(t("کپی متن ویرایش‌شده","Copy edited text")){s.copyTranscript()}.disabled(s.completed.isEmpty)
                    Button(t("متن خام (TXT)","Raw transcript (TXT)")){s.openResult("txt")}.disabled(s.stem==nil)
                    Button(t("زیرنویس خام (SRT)","Raw subtitles (SRT)")){s.openResult("srt")}.disabled(s.stem==nil)
                    Button(t("باز کردن گزارش","Open log")){s.openResult("log")}.disabled(s.stem==nil)
                }label:{Label(t("خروجی","Export"),systemImage:"square.and.arrow.up")}
                .menuStyle(.borderlessButton).fixedSize()
            }.padding(.horizontal,18).padding(.top,13).padding(.bottom,9)
            if !s.saveStatus.isEmpty{
                Label(s.saveStatus,systemImage:s.saveFailed ? "exclamationmark.triangle":"checkmark.icloud")
                    .font(uiFont(11)).foregroundStyle(s.saveFailed ? Color.red:Color.secondary)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.bottom,6)
            }
            if !s.completed.isEmpty || !s.provisional.isEmpty{
                HStack{
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("جستجو در متن","Search transcript"),text:$search).textFieldStyle(.plain)
                    if !search.isEmpty{Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.borderless)}
                }.padding(8).background(.quaternary,in:RoundedRectangle(cornerRadius:8)).padding(.horizontal,18).padding(.bottom,10)
            }
            if s.segmentCount==0{
                VStack(spacing:12){
                    Spacer()
                    if s.busy{ProgressView().controlSize(.large)}
                    else{Image(systemName:"text.bubble").font(.system(size:44,weight:.light)).foregroundStyle(.secondary)}
                    Text(s.busy ? t("در انتظار اولین بخش متن","Waiting for first segment"):s.state == .done ? t("گفتاری شناسایی نشد","No speech recognized"):t("متن شما اینجا ظاهر می‌شود","Your transcript appears here"))
                        .font(uiFont(19,.semibold))
                    Text(s.busy ? t("بخش‌های شناسایی‌شده هنگام پردازش نمایش داده می‌شوند.","Recognized segments appear as processing continues."):t("فایل را وارد کنید، مدل و زبان را انتخاب کنید و تبدیل را شروع کنید.","Import a file, choose a model and language, then start transcription."))
                        .font(uiFont(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:320)
                    if s.audio==nil && !s.busy && !s.autoStarting{Button{ s.pickAudio() }label:{Label(t("انتخاب فایل","Choose file"),systemImage:"plus")}.buttonStyle(.borderedProminent).controlSize(.large)}
                    Spacer()
                }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(20)
            }else{
                ScrollViewReader{proxy in
                    ScrollView{
                        LazyVStack(alignment:.leading,spacing:0){
                            ForEach(matchingSegments){seg in
                                segmentRow(seg)
                                Divider().padding(.leading,12)
                            }
                            Color.clear.frame(height:1).id("end")
                        }.padding(.horizontal,18).padding(.vertical,6)
                    }.onChange(of:s.segmentCount){_,_ in if followLive && search.isEmpty && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
                    .onChange(of:s.processed){_,_ in if followLive && search.isEmpty && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.textBackgroundColor))
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:nil){providers in
            guard !s.busy,!s.autoStarting,let provider=providers.first else{return false}
            _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}};return true
        }
    }
    func segmentRow(_ seg:LiveSegment)->some View{
        let pending=s.provisional.contains(where:{$0.id==seg.id})
        let rtl=["fa","ar","he","ur","ps","sd","yi"].contains(seg.language)
        let active=s.activeSegmentID==seg.id && s.playing
        let editing=s.editingID==seg.id && !pending
        let font:Font=rtl ? .custom("Vazirmatn-Regular",size:16):.system(size:16)
        return VStack(alignment:.leading,spacing:9){
            HStack(spacing:8){
                Button{ s.playSegment(seg) }label:{Image(systemName:active ? "pause.circle.fill":"play.circle.fill").font(.system(size:21))}
                    .buttonStyle(.plain).foregroundStyle(accent).help(t("پخش همین بخش","Play this segment"))
                Text(localizedDigits(TranscriptExport.stamp(seg.start).replacingOccurrences(of:",",with:"."))+" – "+localizedDigits(TranscriptExport.stamp(seg.end).replacingOccurrences(of:",",with:".")))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .font(uiFont(11,.medium).monospacedDigit()).environment(\.layoutDirection,.leftToRight).foregroundStyle(.secondary)
                Spacer(minLength:2)
                if pending{Text(t("موقت","Live draft")).font(uiFont(10)).foregroundStyle(.secondary)}
                else{
                    if s.edits[seg.id] != nil{Image(systemName:"pencil.circle").foregroundStyle(accent).help(t("ویرایش شده","Edited"))}
                    Button{
                        if editing{s.editingID=nil;_=s.saveProject()}
                        else{s.editingID=seg.id;followLive=false;if s.activeSegmentID != seg.id || !s.playing{s.playSegment(seg)};editorFocus=seg.id}
                    }label:{Image(systemName:editing ? "checkmark":"pencil")}
                        .buttonStyle(.bordered).help(editing ? t("پایان ویرایش","Finish editing"):t("ویرایش متن","Edit text"))
                    if s.edits[seg.id] != nil{
                        Button{s.edit(seg,seg.text)}label:{Image(systemName:"arrow.uturn.backward")}
                            .buttonStyle(.plain).help(t("بازگرداندن متن خام","Restore original text"))
                    }
                }
            }
            if editing{
                TextField(t("متن بخش","Segment text"),text:Binding(get:{s.segmentText(seg)},set:{s.edit(seg,$0)}),axis:.vertical)
                    .textFieldStyle(.roundedBorder).font(font).lineLimit(2...20).focused($editorFocus,equals:seg.id)
                    .multilineTextAlignment(rtl ? .trailing:.leading)
                    .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
            }else{
                Button{ s.playSegment(seg) }label:{
                    Text(s.segmentText(seg).isEmpty ? t("متن حذف شده","Text removed"):s.segmentText(seg))
                        .font(font).lineSpacing(6)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(pending ? 0.75:1)
                    .help(t("برای شنیدن این قسمت روی متن کلیک کنید","Click text to listen to this segment"))
            }
        }.padding(12)
            .background(active ? accent.opacity(0.10):Color.clear,in:RoundedRectangle(cornerRadius:8))
            .id(seg.id)
    }
    var playerBar:some View{
        HStack(spacing:12){
            Button{ s.seek(max(0,s.playbackTime-10)) }label:{Image(systemName:"gobackward.10")}.buttonStyle(.plain)
                .help(t("۱۰ ثانیه عقب","Back 10 seconds"))
            Button{ s.togglePlayback() }label:{Image(systemName:s.playing ? "pause.fill":"play.fill").font(.system(size:16,weight:.semibold)).frame(width:22)}
                .buttonStyle(.bordered).accessibilityLabel(s.playing ? t("توقف پخش","Pause playback"):t("پخش","Play"))
            Button{ s.seek(s.playbackTime+10) }label:{Image(systemName:"goforward.10")}.buttonStyle(.plain)
                .help(t("۱۰ ثانیه جلو","Forward 10 seconds"))
            Text(localizedDigits(Studio.clock(s.playbackTime))).font(uiFont(11).monospacedDigit())
            Slider(value:Binding(get:{min(s.playbackTime,max(1,s.duration))},set:{s.seek($0)}),in:0...max(1,s.duration))
                .accessibilityLabel(t("موقعیت پخش","Playback position"))
            Text(localizedDigits(Studio.clock(s.duration))).font(uiFont(11).monospacedDigit()).foregroundStyle(.secondary)
        }.padding(14).disabled(s.audio==nil || s.duration<=0)
            .environment(\.layoutDirection,.leftToRight)
    }

    func groupTitle(_ title:String,_ icon:String)->some View {
        Label(title,systemImage:icon).font(uiFont(14,.semibold)).foregroundStyle(.primary)
    }
    var languageItems:[ChoiceItem]{
        let first=["fa","auto","en"]
        let rest=s.languageCodes.filter{!first.contains($0)}.sorted{s.languageName($0).localizedCompare(s.languageName($1)) == .orderedAscending}
        return (first+rest).map{code in ChoiceItem(id:code,title:s.languageName(code),subtitle:code=="auto" ? t("تشخیص زبان هر بخش صوت","Detect language from the audio") : Locale(identifier:"en").localizedString(forLanguageCode:code)?.capitalized ?? code,icon:code=="auto" ? "sparkle.magnifyingglass":"")}
    }
    func speechChoice()->some View{
        ChoiceRow(title:t("زبان گفتار","Speech language"),icon:"character.bubble",value:s.languageName(s.speechLanguage),items:languageItems,selection:s.speechLanguage,fa:s.fa,enabled:!s.busy && !s.autoStarting,searchable:true){s.speechLanguage=$0}
    }
    func modelChoice()->some View{
        ChoiceRow(title:t("مدل تشخیص گفتار","Recognition model"),icon:"cpu",value:s.names[s.model],items:(0..<3).map{i in ChoiceItem(id:String(i),title:s.names[i],subtitle:prettyBytes(s.sizes[i])+" · "+(s.modelReady[i] ? t("آماده","Ready"):t("نیاز به دانلود","Download required")),icon:["bolt","gauge.with.dots.needle.67percent","waveform.path.ecg"][i])},selection:String(s.model),fa:s.fa,enabled:!s.busy && !s.autoStarting,searchable:false){if let i=Int($0){s.model=i}}
    }
    func interfaceChoice()->some View{
        ChoiceRow(title:t("زبان رابط کاربری","Interface language"),icon:"globe",value:s.fa ? "فارسی":"English",items:[ChoiceItem(id:"fa",title:"فارسی",subtitle:"Persian · RTL"),ChoiceItem(id:"en",title:"English",subtitle:"English · LTR")],selection:s.fa ? "fa":"en",fa:s.fa,enabled:true,searchable:false){s.fa=$0=="fa"}
    }
    func prettyBytes(_ n:Int64)->String{
        let val=ByteCountFormatter.string(fromByteCount:n,countStyle:.file)
        return localizedDigits(val)
    }
    func localizedDigits(_ x:String)->String{
        guard s.fa else{return x}
        let digits=Array("۰۱۲۳۴۵۶۷۸۹")
        return x.map{c in c.wholeNumberValue.flatMap{$0<10 ? String(digits[$0]):nil} ?? String(c)}.joined()
    }
    func pageHeader(_ title:String,_ subtitle:String,_ icon:String)->some View{
        HStack(spacing:14){
            Image(systemName:icon).font(.system(size:26,weight:.medium)).foregroundStyle(accent).frame(width:52,height:52).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:13))
            VStack(alignment:.leading,spacing:4){
                Text(title).font(uiFont(25,.semibold))
                Text(subtitle).font(uiFont(13)).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
    var inspector:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                HStack{
                    Text(t("تنظیمات پردازش","Transcription settings")).font(uiFont(17,.semibold))
                    Spacer()
                    Image(systemName:"slider.horizontal.3").foregroundStyle(.secondary)
                }
                VStack(alignment:.leading,spacing:10){
                    groupTitle(t("فایل ورودی","Source"),"waveform")
                    importSection
                }
                Divider()
                VStack(alignment:.leading,spacing:10){
                    groupTitle(t("تشخیص گفتار","Recognition"),"sparkle.magnifyingglass")
                    speechChoice()
                    modelChoice()
                    Label(s.selectedReady ? t("مدل آماده پردازش است","Model ready for transcription"):s.externalPartial[s.model] ? t("دانلود مدل در جریان است","External download in progress"):t("مدل هنگام شروع قابل دانلود است","Download this model when starting"),systemImage:s.selectedReady ? "checkmark.circle.fill":"arrow.down.circle")
                        .font(uiFont(12)).foregroundStyle(s.selectedReady ? Color.green:Color.orange)
                    Button{ s.page = .models }label:{Label(t("مدیریت مدل‌ها","Manage models"),systemImage:"arrow.up.right")}.buttonStyle(.bordered).controlSize(.regular)
                }
                Divider()
                VStack(alignment:.leading,spacing:10){
                    groupTitle(t("ذخیره خروجی","Output"),"folder")
                    HStack{ForEach(["TXT","SRT","LOG"],id:\.self){ext in Text(ext).font(.system(size:11,weight:.medium)).padding(.horizontal,7).padding(.vertical,4).background(.quaternary,in:RoundedRectangle(cornerRadius:5))};Spacer()}
                    Text(s.displayOutputPath).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                    HStack{
                        Button(t("تغییر پوشه","Change")){s.pickDestination()}.disabled(s.busy || s.autoStarting)
                        Button{ s.openFolder() }label:{Label("Finder",systemImage:"arrow.up.right.square")}
                    }.buttonStyle(.bordered)
                }
                if !s.dependenciesReady || !s.volumeReady{
                    Label(t("وابستگی‌ها یا پوشه مدل در دسترس نیستند.","Dependencies or model folder unavailable."),systemImage:"exclamationmark.triangle").font(uiFont(12)).foregroundStyle(.orange)
                    Link(t("راهنمای نصب","Installation guide"),destination:Studio.repository)
                }
                if s.autoStarting{
                    Label(t("پس از تایید مدل، تبدیل آغاز می‌شود.","Transcription starts once the model is verified."),systemImage:"arrow.down.circle").font(uiFont(12)).foregroundStyle(.secondary)
                    Button(t("نمایش دانلود","Show download")){s.page = .models}
                }
            }.padding(20)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(nsColor:.controlBackgroundColor))
    }
    var management:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:22){
                pageHeader(t("کتابخانه مدل‌ها","Model library"),t("مدل مناسب را انتخاب کنید؛ دانلود و بررسی صحت در همین برنامه انجام می‌شود.","Choose a model. Download and verification happen in the app."),"cpu")
                HStack(spacing:12){
                    Label(t("مدل‌های آماده: ","Installed: ")+localizedDigits(String(s.modelReady.filter{$0}.count))+" / "+localizedDigits("3"),systemImage:"checkmark.circle")
                    Spacer()
                    Text(t("پردازش محلی با Metal","Local Metal inference")).foregroundStyle(.secondary)
                }.font(uiFont(12)).foregroundStyle(scheme == .dark ? Color.white:Color.primary).padding(12).background(scheme == .dark ? Color(white:0.16):Color(white:0.94),in:RoundedRectangle(cornerRadius:10))
                ForEach(0..<3,id:\.self){i in modelRow(i)}
                if !s.downloadState.isEmpty{Text(s.downloadTitle).font(uiFont(13,.medium)).foregroundStyle(s.downloadState=="ERROR" ? Color.red:Color.secondary)}
                if !s.downloadError.isEmpty{Text(s.downloadError).font(uiFont(12)).foregroundStyle(.red).textSelection(.enabled)}
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("مدل‌های موجود و محل ذخیره","Existing models & storage"),"externaldrive")
                        Text(t("اگر قبلا مدل را دریافت کرده‌اید، پوشه حاوی فایل‌های GGML را انتخاب کنید. هیچ دانلود تکراری لازم نیست.","Already have compatible GGML files? Choose their folder instead of downloading again.")).font(uiFont(13)).foregroundStyle(.secondary)
                        Text(s.displayModelPath).font(.system(size:11)).foregroundStyle(.secondary).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                        HStack{
                            Button(t("انتخاب پوشه مدل‌ها","Choose model folder")){s.pickModels()}.disabled(s.busy || s.downloadBusy)
                            Button(t("باز کردن پوشه","Open folder")){s.openModels()}
                            Spacer()
                            Link(t("دریافت دستی","Manual download"),destination:URL(string:"https://huggingface.co/ggerganov/whisper.cpp/tree/main")!)
                        }.buttonStyle(.bordered)
                    }
                }
            }.padding(26).frame(maxWidth:850,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(Color(nsColor:.windowBackgroundColor))
    }
    func modelRow(_ i:Int)->some View{
        let headlines=[t("سبک و سریع","Lightweight"),t("تعادل سرعت و دقت","Balanced"),t("بیشترین دقت","Highest accuracy")]
        let descriptions=[t("برای فایل‌های کوتاه و دستگاه‌های با حافظه محدود.","For short files and memory-constrained Macs."),t("پیشنهاد برای استفاده روزمره و جلسات طولانی.","Recommended for everyday use and longer recordings."),t("مدل کامل بدون فشرده‌سازی Q5؛ نیازمند حافظه بیشتر.","Full model without Q5 quantization; requires more memory.")]
        return Panel{
            VStack(alignment:.leading,spacing:14){
                HStack(alignment:.top,spacing:12){
                    Image(systemName:["bolt.fill","gauge.with.dots.needle.67percent","waveform.path.ecg"][i]).font(.system(size:22,weight:.medium)).foregroundStyle(accent).frame(width:46,height:46).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:11))
                    VStack(alignment:.leading,spacing:5){
                        HStack(spacing:7){
                            Text(s.names[i]).font(.system(size:17,weight:.semibold))
                            if i==1{Text(t("پیشنهادی","Recommended")).font(uiFont(11,.medium)).foregroundStyle(accent)}
                        }
                        Text(headlines[i]+" · "+prettyBytes(s.sizes[i])).font(uiFont(12,.medium)).foregroundStyle(.secondary)
                        Text(descriptions[i]).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    if s.modelReady[i]{Label(t("آماده","Installed"),systemImage:"checkmark.circle.fill").font(uiFont(12)).foregroundStyle(.green)}
                }
                if !s.modelReady[i] && (s.partialBytes[i]>0 || s.downloading==i){
                    ProgressView(value:Double(s.partialBytes[i]),total:Double(s.sizes[i]))
                    HStack{
                        Text(prettyBytes(s.partialBytes[i])+" / "+prettyBytes(s.sizes[i]))
                        Spacer()
                        Text(localizedDigits(String(format:"%.1f%%",100*Double(s.partialBytes[i])/Double(s.sizes[i]))))
                    }.font(uiFont(12)).foregroundStyle(.secondary)
                }
                HStack(spacing:10){
                    if s.modelReady[i]{
                        Button{s.model=i}label:{Label(s.model==i ? t("مدل انتخاب‌شده","Selected model"):t("استفاده از مدل","Use model"),systemImage:s.model==i ? "checkmark":"arrow.right.circle")}
                            .buttonStyle(.bordered).disabled(s.busy || s.autoStarting || s.model==i)
                    }else if s.externalPartial[i]{
                        Label(t("دانلود توسط ابزار دیگر؛ فایل ناقص محفوظ است","External download; partial file preserved"),systemImage:"arrow.down.circle").font(uiFont(12)).foregroundStyle(.secondary)
                    }else if s.downloading==i{
                        Button(t("توقف موقت","Pause")){s.pauseDownload()}.disabled(s.downloadState=="PAUSING").buttonStyle(.bordered)
                        Text(s.downloadTitle).font(uiFont(12)).foregroundStyle(.secondary)
                    }else{
                        Button{s.model=i;s.beginDownload(i)}label:{Label(s.partialBytes[i]>0 ? t("ادامه دانلود","Resume download"):t("دانلود مدل","Download model"),systemImage:"arrow.down.circle")}
                            .buttonStyle(.borderedProminent).disabled(s.busy || s.downloadBusy || Studio.python==nil || !s.volumeReady)
                    }
                    Spacer()
                    if s.model==i && !s.modelReady[i]{Text(t("مدل انتخاب‌شده","Selected model")).font(uiFont(11)).foregroundStyle(.secondary)}
                }
            }
        }
    }
    var preferences:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                pageHeader(t("تنظیمات","Settings"),t("تجربه کار با ویسپر لوکال را شخصی‌سازی کنید.","Personalize your Whisper Local experience."),"gearshape")
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("رابط کاربری","Appearance"),"paintbrush")
                        interfaceChoice()
                        Text(t("ظاهر روشن یا تیره از تنظیمات سیستم macOS پیروی می‌کند.","Light and dark appearance follow macOS.")).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("پردازش و فایل‌ها","Transcription & files"),"waveform")
                        speechChoice()
                        modelChoice()
                        Divider()
                        folderRow(t("پوشه خروجی","Output folder"),s.displayOutputPath,!s.busy && !s.autoStarting){s.pickDestination()}
                        Divider()
                        folderRow(t("پوشه مدل‌ها","Model folder"),s.displayModelPath,!s.busy && !s.downloadBusy){s.pickModels()}
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("اطلاعات محصول","Product information"),"info.circle")
                        LabeledContent(t("نسخه برنامه","Version")){Text(localizedDigits("1.7.0")+" · Apple Silicon").font(uiFont(13))}
                        Divider()
                        LabeledContent(t("توسعه‌دهنده","Developer")){Link("imoein.com",destination:URL(string:"https://imoein.com")!)}
                        LabeledContent(t("وب‌سایت محصول","Product website")){Link("whisper.imoein.com",destination:Studio.website)}
                        Divider()
                        Label(t("پردازش روی دستگاه؛ بدون ارسال صوت به سرویس ابری","On-device processing; no audio sent to a cloud service"),systemImage:"lock.shield").font(uiFont(12)).foregroundStyle(.secondary)
                        Button{ s.page = .about }label:{Label(t("درباره محصول","About the product"),systemImage:"arrow.up.right")}.buttonStyle(.bordered)
                    }
                }
            }.padding(26).frame(maxWidth:760,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(Color(nsColor:.windowBackgroundColor))
    }
    func folderRow(_ title:String,_ path:String,_ enabled:Bool,_ action:@escaping()->Void)->some View{
        Button(action:action){
            HStack(spacing:10){
                Image(systemName:"folder").foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:4){
                    Text(title).font(uiFont(13,.medium))
                    Text(path).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).environment(\.layoutDirection,.leftToRight)
                }
                Spacer()
                Image(systemName:"chevron.forward").font(.caption).foregroundStyle(.secondary)
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:9)).disabled(!enabled)
    }
    var aboutPage:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:22){
                HStack(alignment:.center,spacing:20){
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:92,height:92)
                    VStack(alignment:.leading,spacing:6){
                        Text("Whisper Local").font(.system(size:32,weight:.semibold))
                        Text(t("صدای شما، متن شما، دستگاه شما.","Your voice. Your text. Your device.")).font(uiFont(18,.medium))
                        Text(t("نسخه ","Version ")+localizedDigits("1.7.0")+" · Apple Silicon · Public Preview").font(uiFont(12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(.vertical,10)
                Text(t("ویسپر لوکال یک استودیوی متن‌باز برای تبدیل گفتار به متن است؛ طراحی‌شده برای دانشجویان، پژوهشگران و افرادی که می‌خواهند فایل‌های صوتی و ویدیویی خود را با حفظ حریم خصوصی به متن قابل استفاده تبدیل کنند.","Whisper Local is an open-source transcription studio for students, researchers and anyone who wants to turn audio and video into usable text while retaining control over their files.")).font(uiFont(15)).lineSpacing(6)
                Panel{
                    VStack(alignment:.leading,spacing:14){
                        groupTitle(t("خصوصی، بومی و متن‌باز","Private, native and open source"),"lock.shield")
                        Text(t("صوت و متن روی دستگاه باقی می‌مانند. مدل‌ها یک‌بار دریافت می‌شوند و پس از آن موتور Whisper با شتاب‌دهی Metal بدون نیاز به API ابری کار می‌کند.","Audio and transcripts remain on your Mac. Download models once, then use the Metal-accelerated Whisper engine without a cloud transcription API.")).font(uiFont(13)).foregroundStyle(.secondary)
                        Divider()
                        Label(t("رابط دوزبانه فارسی و انگلیسی با پشتیبانی از راست‌چین","Bilingual Persian and English interface with RTL support"),systemImage:"character.bubble").font(uiFont(13))
                        Label(t("رونویسی زنده، متن زمان‌دار و خروجی‌های محلی","Live transcription, timestamps and local exports"),systemImage:"text.bubble").font(uiFont(13))
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("تولید و توسعه","Created & developed"),"hammer")
                        Text(t("محصولی مستقل از imoein.com","An independent product by imoein.com")).font(uiFont(14,.medium))
                        Link("imoein.com",destination:URL(string:"https://imoein.com")!)
                        Link("whisper.imoein.com",destination:Studio.website)
                        Link(t("سورس عمومی، انتشارها و گزارش مشکلات","Public source, releases and issue tracker"),destination:Studio.repository)
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:10){
                        groupTitle(t("مجوز و وضعیت انتشار","License & release status"),"doc.text")
                        Text("Apache License 2.0").font(.system(size:15,weight:.semibold))
                        Text(t("موتور Whisper.cpp با مجوز MIT و فونت وزیرمتن با مجوز OFL منتشر شده‌اند. نسخه فعلی پیش‌نمایش عمومی است و هنوز تایید Notarization اپل ندارد.","Whisper.cpp is MIT-licensed and Vazirmatn is OFL-licensed. This public preview is not yet notarized by Apple.")).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                }
            }.padding(30).frame(maxWidth:820,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(Color(nsColor:.windowBackgroundColor))
    }

}
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate,NSToolbarDelegate,NSToolbarItemValidation{
    let studio=Studio()
    var window:NSWindow!
    var toolbarObserver:AnyCancellable?
    var brandAccessory:NSTitlebarAccessoryViewController?
    let sidebarID=NSToolbarItem.Identifier("toggleSidebar")
    let openID=NSToolbarItem.Identifier("openMedia")
    let copyID=NSToolbarItem.Identifier("copyTranscript")
    let modelsID=NSToolbarItem.Identifier("manageModels")
    let aboutID=NSToolbarItem.Identifier("about")
    @objc func toggleSidebar(){studio.sidebarVisible.toggle()}
    @objc func toggleInspector(){studio.inspectorVisible.toggle()}
    @objc func openMedia(){studio.pickAudio()}
    @objc func openProject(){studio.openProject()}
    @objc func saveProject(){_=studio.saveProject()}
    @objc func restartTranscript(){studio.restartFromBeginning()}
    @objc func copyText(){studio.copyTranscript()}
    @objc func manageModels(){studio.page = .models}
    @objc func showInfo(){studio.page = .about}
    func toolbarAllowedItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier]{[sidebarID,openID,copyID,modelsID,aboutID,.flexibleSpace,.space]}
    func toolbarDefaultItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier]{[openID,.flexibleSpace,modelsID,copyID,aboutID,sidebarID]}
    func toolbar(_ toolbar:NSToolbar,itemForItemIdentifier id:NSToolbarItem.Identifier,willBeInsertedIntoToolbar flag:Bool)->NSToolbarItem?{
        let item=NSToolbarItem(itemIdentifier:id)
        var icon:String;var label:String;var action:Selector
        switch id{
        case sidebarID:icon=studio.fa ? "sidebar.right":"sidebar.left";label=studio.tr("نمایش یا پنهان کردن سایدبار","Toggle sidebar");action=#selector(toggleSidebar)
        case openID:icon="folder";label=studio.tr("باز کردن فایل","Open media");action=#selector(openMedia)
        case copyID:icon="doc.on.doc";label=studio.tr("کپی متن","Copy transcript");action=#selector(copyText)
        case modelsID:icon="cpu";label=studio.tr("مدل‌ها","Models");action=#selector(manageModels)
        case aboutID:icon="info.circle";label=studio.tr("درباره","About");action=#selector(showInfo)
        default:return nil
        }
        item.label=label;item.paletteLabel=label;item.toolTip=label;item.image=NSImage(systemSymbolName:icon,accessibilityDescription:label)
        item.target=self;item.action=action
        return item
    }
    func validateToolbarItem(_ item:NSToolbarItem)->Bool{
        if item.itemIdentifier==openID{return !studio.busy && !studio.autoStarting}
        if item.itemIdentifier==copyID{return !studio.completed.isEmpty}
        return true
    }
    func installBrand(){
        if let old=brandAccessory,let index=window.titlebarAccessoryViewControllers.firstIndex(where:{$0 === old}){window.removeTitlebarAccessoryViewController(at:index)}
        let vc=NSTitlebarAccessoryViewController()
        let box=NSView(frame:NSRect(x:0,y:0,width:178,height:34))
        let image=NSImageView(image:NSApp.applicationIconImage)
        image.imageScaling = .scaleProportionallyUpOrDown
        let title=NSTextField(labelWithString:"Whisper Local")
        title.font = .systemFont(ofSize:13,weight:.semibold)
        title.textColor = .labelColor
        image.translatesAutoresizingMaskIntoConstraints=false;title.translatesAutoresizingMaskIntoConstraints=false
        box.addSubview(image);box.addSubview(title)
        let rtl=studio.fa
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant:26),image.heightAnchor.constraint(equalToConstant:26),
            image.centerYAnchor.constraint(equalTo:box.centerYAnchor),title.centerYAnchor.constraint(equalTo:box.centerYAnchor),
            rtl ? image.trailingAnchor.constraint(equalTo:box.trailingAnchor,constant:-10):image.leadingAnchor.constraint(equalTo:box.leadingAnchor,constant:10),
            rtl ? title.trailingAnchor.constraint(equalTo:image.leadingAnchor,constant:-8):title.leadingAnchor.constraint(equalTo:image.trailingAnchor,constant:8)
        ])
        vc.view=box;vc.layoutAttribute=rtl ? .right:.left
        window.titleVisibility = .hidden
        window.addTitlebarAccessoryViewController(vc);brandAccessory=vc
    }
    func installToolbar(){
        let bar=NSToolbar(identifier:"WhisperLocalToolbar.v2")
        bar.delegate=self;bar.allowsUserCustomization=true;bar.autosavesConfiguration=true;bar.displayMode = .iconOnly
        window.toolbar=bar;window.toolbarStyle = .unified
    }
    func installMenu(){
        let main=NSMenu()
        let appItem=NSMenuItem();main.addItem(appItem);let appMenu=NSMenu()
        appMenu.addItem(withTitle:studio.tr("درباره Whisper Local","About Whisper Local"),action:#selector(showInfo),keyEquivalent:"").target=self
        appMenu.addItem(.separator());appMenu.addItem(withTitle:studio.tr("خروج از Whisper Local","Quit Whisper Local"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");appItem.submenu=appMenu
        let fileItem=NSMenuItem();main.addItem(fileItem);let fileMenu=NSMenu(title:studio.tr("فایل","File"))
        fileMenu.addItem(withTitle:studio.tr("باز کردن فایل","Open media"),action:#selector(openMedia),keyEquivalent:"o").target=self
        fileMenu.addItem(withTitle:studio.tr("باز کردن پروژه","Open project"),action:#selector(openProject),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("ذخیره پروژه","Save project"),action:#selector(saveProject),keyEquivalent:"s").target=self
        fileMenu.addItem(withTitle:studio.tr("شروع تبدیل از ابتدا","Transcribe from beginning"),action:#selector(restartTranscript),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("بستن پنجره","Close Window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w");fileItem.submenu=fileMenu
        let editItem=NSMenuItem();main.addItem(editItem);let editMenu=NSMenu(title:studio.tr("ویرایش","Edit"))
        for (title,action,key) in [(studio.tr("برش","Cut"),#selector(NSText.cut(_:)),"x"),(studio.tr("کپی","Copy"),#selector(NSText.copy(_:)),"c"),(studio.tr("چسباندن","Paste"),#selector(NSText.paste(_:)),"v"),(studio.tr("انتخاب همه","Select All"),#selector(NSText.selectAll(_:)),"a")]{editMenu.addItem(withTitle:title,action:action,keyEquivalent:key)}
        editItem.submenu=editMenu
        let viewItem=NSMenuItem();main.addItem(viewItem);let viewMenu=NSMenu(title:studio.tr("نمایش","View"))
        let sidebarItem=viewMenu.addItem(withTitle:studio.tr("نمایش یا پنهان کردن سایدبار","Toggle Sidebar"),action:#selector(toggleSidebar),keyEquivalent:"s")
        sidebarItem.target=self;sidebarItem.keyEquivalentModifierMask=[.command,.option]
        let inspectorItem=viewMenu.addItem(withTitle:studio.tr("نمایش یا پنهان کردن تنظیمات","Toggle Inspector"),action:#selector(toggleInspector),keyEquivalent:"i")
        inspectorItem.target=self;inspectorItem.keyEquivalentModifierMask=[.command,.option]
        viewItem.submenu=viewMenu;NSApp.mainMenu=main
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        for name in ["Regular","Medium","SemiBold"] {
            if let url=Bundle.main.url(forResource:"Vazirmatn-"+name,withExtension:"ttf",subdirectory:"Fonts"){
                CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
            }
        }
        let loaded=["Regular","Medium","SemiBold"].allSatisfy{NSFont(name:"Vazirmatn-"+$0,size:14) != nil}
        try? (loaded ? "Vazirmatn: all 3 weights loaded" : "Vazirmatn: registration incomplete").write(toFile:Studio.root+"/font-status.txt",atomically:true,encoding:.utf8)
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:790),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="Whisper Local";window.minSize=NSSize(width:800,height:620)
        window.isReleasedWhenClosed=false;window.delegate=self
        window.contentView=NSHostingView(rootView:StudioView(s:studio))
        installToolbar();installMenu();installBrand()
        toolbarObserver=studio.$fa.dropFirst().sink{[weak self] _ in DispatchQueue.main.async{self?.installMenu();self?.installToolbar();self?.installBrand()}}
        window.center();window.makeKeyAndOrderFront(nil);window.makeFirstResponder(nil);NSApp.activate(ignoringOtherApps:true)
        if studio.captureMode,let i=CommandLine.arguments.firstIndex(of:"--capture-ui"),CommandLine.arguments.count>i+1{
            let folder=URL(fileURLWithPath:CommandLine.arguments[i+1],isDirectory:true)
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            window.setContentSize(NSSize(width:1180,height:790))
            window.appearance=NSAppearance(named:CommandLine.arguments.contains("--capture-dark") ? .darkAqua:.aqua)
            studio.fa=true;studio.speechLanguage="fa";studio.model=1
            if CommandLine.arguments.contains("--capture-layout"){
                let cases=[(true,true),(false,true),(false,false),(true,false),(true,true)]
                let sequence=[true,false].flatMap{fa in [1180.0,800.0].flatMap{width in cases.map{(fa,width,$0.0,$0.1)}}}
                captureLayouts(folder,sequence,0)
                return
            }
            if let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1{
                studio.model=0;studio.speechLanguage="auto"
                studio.destination=folder.appendingPathComponent("test-output")
                studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[m+1]))
                studio.run()
                waitToCapture(folder,remaining:90)
            }else{
                waitToCapture(folder,remaining:0)
            }
        }
    }
    func captureLayouts(_ folder:URL,_ sequence:[(Bool,Double,Bool,Bool)],_ index:Int){
        guard index<sequence.count else{NSApp.terminate(nil);return}
        let (fa,width,side,inspector)=sequence[index]
        studio.fa=fa;studio.sidebarVisible=side;studio.inspectorVisible=inspector
        window.setContentSize(NSSize(width:width,height:720))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65){
            let name="layout-\(fa ? "fa":"en")-\(Int(width))-\(index)-\(side ? "side":"no-side")-\(inspector ? "inspector":"no-inspector").png"
            self.capture(folder.appendingPathComponent(name))
            self.captureLayouts(folder,sequence,index+1)
        }
    }
    func waitToCapture(_ folder:URL,remaining:Int){
        if studio.busy && remaining>0{
            DispatchQueue.main.asyncAfter(deadline:.now()+1){self.waitToCapture(folder,remaining:remaining-1)}
            return
        }
        if CommandLine.arguments.contains("--test-editor-integration"){
            guard studio.state == .done,let seg=studio.completed.first,let project=studio.projectURL else{
                try? "FAIL: no committed segments".write(to:folder.appendingPathComponent("editor-test.txt"),atomically:true,encoding:.utf8)
                NSApp.terminate(nil);return
            }
            studio.edit(seg,seg.text+" [edited]")
            guard studio.saveProject(),studio.loadProject(project),studio.edits[seg.id]==seg.text+" [edited]" else{
                try? "FAIL: project roundtrip".write(to:folder.appendingPathComponent("editor-test.txt"),atomically:true,encoding:.utf8)
                NSApp.terminate(nil);return
            }
            let edited=TranscriptExport.clean(studio.completed,studio.edits)
            let subtitles=TranscriptExport.subtitles(studio.completed,studio.edits)
            try? edited.write(to:folder.appendingPathComponent("edited.txt"),atomically:true,encoding:.utf8)
            try? subtitles.write(to:folder.appendingPathComponent("edited.srt"),atomically:true,encoding:.utf8)
            studio.editingID=seg.id;studio.playSegment(seg)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                self.capture(folder.appendingPathComponent("whisper-editor-fa.png"))
                let didPlay=self.studio.playing || self.studio.playbackTime>seg.start+0.05
                DispatchQueue.main.asyncAfter(deadline:.now()+max(2,seg.end-seg.start+1)){
                    let stopped = !self.studio.playing && self.studio.activeSegmentID==nil
                    let status="project roundtrip: PASS; edited export: PASS; playback started: \(didPlay); segment stopped: \(stopped)"
                    try? status.write(to:folder.appendingPathComponent("editor-test.txt"),atomically:true,encoding:.utf8)
                    self.studio.editingID=nil
                    self.studio.fa=false
                    DispatchQueue.main.asyncAfter(deadline:.now()+1){
                        self.capture(folder.appendingPathComponent("whisper-editor-en.png"))
                        NSApp.terminate(nil)
                    }
                }
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
            self.window.makeFirstResponder(nil)
            self.capture(folder.appendingPathComponent("whisper-local-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+2){
                self.window.makeFirstResponder(nil)
                self.capture(folder.appendingPathComponent("whisper-local-en.png"))
                self.studio.fa=true;self.studio.page = .models
                DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
                    self.capture(folder.appendingPathComponent("whisper-models-fa.png"))
                    self.studio.page = .settings
                    DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
                        self.capture(folder.appendingPathComponent("whisper-settings-fa.png"))
                        self.studio.page = .about
                        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
                            self.capture(folder.appendingPathComponent("whisper-about-fa.png"))
                            NSApp.terminate(nil)
                        }
                    }
                }
            }
        }
    }
    func capture(_ url:URL){
        guard let view=window.contentView?.superview else{return}
        view.layoutSubtreeIfNeeded();view.displayIfNeeded()
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{return}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:url)}
    }
    func windowShouldClose(_ sender:NSWindow)->Bool{
        if studio.busy || studio.downloadBusy{let a=NSAlert();a.messageText=studio.tr("ابتدا پردازش یا دانلود را متوقف کنید.","Pause the download or stop transcription first.");a.runModal();return false};return studio.saveProject()
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        if studio.busy || studio.downloadBusy{return .terminateCancel};return studio.saveProject() ? .terminateNow:.terminateCancel
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
if CommandLine.arguments.contains("--test-editor"){
    let a=LiveSegment(id:"a",start:0.1,end:1.75,text:"Original",language:"en")
    let b=LiveSegment(id:"b",start:5,end:6.25,text:"Second",language:"en")
    let edits=["a":"Edited"]
    precondition(TranscriptExport.clean([a,b],edits)=="Edited\n\nSecond\n")
    precondition(TranscriptExport.clean([a,b],["a":""])=="Second\n")
    precondition(TranscriptExport.subtitles([a,b],edits).contains("00:00:00,100 --> 00:00:01,750\nEdited"))
    precondition(TranscriptExport.subtitles([a,b],["a":""]).hasPrefix("1\n00:00:05,000"))
    let project=TranscriptProject(schema:1,mediaPath:"/example.wav",duration:7,start:0,language:"en",segments:[a,b],edits:edits)
    let restored=try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(project))
    precondition(restored.segments==[a,b] && restored.edits==edits)
    print("5 editor/export tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-layout"){
    var count=0
    for total:CGFloat in [780,800,1024,1180,1600]{
        for side in [true,false]{for inspector in [true,false]{
            for sw:CGFloat in [160,194,260]{for iw:CGFloat in [250,308,370]{
                let w=WorkspaceWidths(total:total,showSidebar:side,showInspector:inspector,sidebarWanted:sw,inspectorWanted:iw)
                let handles=(side ? WorkspaceWidths.divider:0)+(inspector ? WorkspaceWidths.divider:0)
                precondition(abs(w.sidebar+w.transcript+w.inspector+handles-total)<0.001)
                precondition(w.transcript>=340 && w.sidebar>=0 && w.inspector>=0)
                precondition(side || w.sidebar==0);precondition(inspector || w.inspector==0)
                count+=1
            }}
        }}
    }
    print("\(count) layout allocation tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-timecode"){
    let cases:[(String,String,Double?)]=[
        ("1930","00:19:30",1170),("۰۱:۱۹:۳۰","01:19:30",4770),("123456","12:34:56",45296),
        ("00:60:00","00:60:00",nil),("00:00:60","00:00:60",nil),("","00:00:00",0),
        ("١٩٣٠","00:19:30",1170),("5","00:00:05",5)
    ]
    for (input,expected,seconds) in cases {
        precondition(TimecodeMask.canonical(input)==expected && TimecodeMask.seconds(input)==seconds,"Timecode test failed: "+input)
    }
    print("8 timecode tests passed");exit(0)
}
let app=NSApplication.shared
let delegate=AppDelegate()
app.delegate=delegate
app.setActivationPolicy(.regular)
app.run()
