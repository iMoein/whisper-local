import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import CoreText
import AVFoundation

enum WorkspacePage: String, CaseIterable, Identifiable {
    case transcript, models, settings
    var id:String{rawValue}
}
struct LiveSegment: Codable, Identifiable, Equatable {
    let id:String
    let start:Double
    let end:Double
    let text:String
    let language:String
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
    @Published var showAbout=false
    @Published var duration:Double=0
    @Published var jobStart:Double=0
    @Published var processed:Double=0
    @Published var completed:[LiveSegment]=[]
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
        completed=[];provisional=[];processed=0;processingSeconds=0;detectedLanguage="";jobLanguage="";jobStart=0
    }
    func copyTranscript(){
        guard !completed.isEmpty else{return}
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(completed.map{$0.text}.joined(separator:"\n"),forType:.string)
    }
    func seek(_ seconds:Double){
        guard audio != nil else{return}
        let time=max(0,min(seconds,duration>0 ? duration:seconds))
        player.seek(to:CMTime(seconds:time,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        playbackTime=time
    }
    func togglePlayback(){
        guard audio != nil else{return}
        if playing{player.pause();playing=false}
        else{if playbackTime>=duration && duration>0{seek(0)};player.play();playing=true}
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
    @Published var start="00:00"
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
        }}
        do{try task.run()}catch{downloadProc=nil;downloading=nil;downloadState="ERROR";downloadError=error.localizedDescription}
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
    func pauseDownload(){guard let p=downloadProc,p.isRunning else{return};pauseRequested=true;downloadState="PAUSING";p.terminate()}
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
        let panel=NSOpenPanel()
        panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.audio,.movie,.mpeg4Movie]
        panel.message=tr("فایل صوتی یا ویدیویی را انتخاب کنید","Choose an audio or video file")
        if panel.runModal() == .OK,let url=panel.url{setAudio(url)}
    }
    func setAudio(_ url:URL){
        guard !busy,url.isFileURL else{return}
        mediaTask?.cancel();player.pause();playing=false;playbackTime=0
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
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=destination
        if panel.runModal() == .OK,let url=panel.url{destination=url;UserDefaults.standard.set(url.path,forKey:"outputDirectory")}
    }
    func openFolder(){do{try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true);NSWorkspace.shared.open(destination)}catch{fail(error.localizedDescription)}}
    func openResult(_ ext:String){guard let stem=stem else{return};let url=URL(fileURLWithPath:stem.path+"."+ext);if FileManager.default.fileExists(atPath:url.path){NSWorkspace.shared.open(url)}}
    func parseStart()->Double?{
        let normalized=start.map{ c in c.wholeNumberValue.map(String.init) ?? String(c)}.joined()
        let parts=normalized.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:":",omittingEmptySubsequences:false)
        guard parts.count==2 || parts.count==3 else{return nil}
        let nums=parts.compactMap{Double($0)}
        guard nums.count==parts.count,nums.allSatisfy({$0.isFinite && $0>=0}),nums.last!<60,parts.count==2 || nums[1]<60 else{return nil}
        return nums.reduce(0){$0*60+$1}
    }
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
        resetTranscript();jobStart=seconds;page = .transcript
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
                completed.append(contentsOf:event.segments);provisional=[];processed=event.processed;processingSeconds=event.seconds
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
struct StudioView:View {
    @ObservedObject var s:Studio
    @State private var hovering=false
    let accent=Color(red:0.08,green:0.54,blue:0.56)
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
    @State private var followLive=true
    @State private var search=""
    @State private var inspectorVisible=true
    @State private var columnVisibility:NavigationSplitViewVisibility = .all

    var body:some View {
        NavigationSplitView(columnVisibility:$columnVisibility){
            List{
                Section(t("فضای کار","Workspace")){
                    sidebarRow(.transcript,t("رونویسی","Transcription"),"waveform.and.mic")
                    sidebarRow(.models,t("مدل‌ها","Models"),"cpu")
                }
                Section(t("برنامه","Application")){
                    sidebarRow(.settings,t("تنظیمات","Settings"),"gearshape")
                    Button{ s.showAbout=true }label:{Label(t("درباره","About"),systemImage:"info.circle")}.buttonStyle(.plain)
                }
            }.listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min:170,ideal:194,max:260)
                .safeAreaInset(edge:.bottom){
                    VStack(alignment:.leading,spacing:9){
                        HStack(spacing:8){
                            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:30,height:30)
                            VStack(alignment:.leading,spacing:2){
                                Text("Whisper Local").font(.system(size:12,weight:.semibold))
                                Text("1.5.0").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Label(t("پردازش روی دستگاه","On-device processing"),systemImage:"lock.shield").font(uiFont(11)).foregroundStyle(.secondary)
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                }
        }detail:{
            switch s.page ?? .transcript{
            case .transcript: workspace
            case .models: management
            case .settings: preferences
            }
        }
        .navigationSplitViewStyle(.balanced)
        .id(s.fa)
        .tint(accent)
        .font(uiFont(14))
        .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .environment(\.locale,Locale(identifier:s.fa ? "fa_IR":"en_US"))
        .frame(minWidth:780,minHeight:580)
        .sheet(isPresented:$s.showAbout){aboutPanel}
    }

    func sidebarRow(_ page:WorkspacePage,_ title:String,_ icon:String)->some View{
        Button{
            s.page=page
        }label:{
            Label(title,systemImage:icon)
                .font(uiFont(13,s.page==page ? .semibold:.regular))
                .foregroundStyle(s.page==page ? accent:Color.primary)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.vertical,5)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .listRowBackground(s.page==page ? accent.opacity(0.13):Color.clear)
        .accessibilityAddTraits(s.page==page ? .isSelected:[])
    }
    var workspace:some View{
        VStack(spacing:0){
            HStack(alignment:.center,spacing:12){
                VStack(alignment:.leading,spacing:4){
                    Text(t("رونویسی زنده","Live transcription")).font(uiFont(24,.semibold))
                    Text(s.audio?.lastPathComponent ?? t("فایل صوتی یا ویدیویی را وارد کنید","Import an audio or video file")).font(uiFont(12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength:12)
                if s.busy {
                    Button(role:.destructive){s.stop()}label:{Label(t("توقف","Stop"),systemImage:"stop.fill")}
                        .buttonStyle(.bordered).controlSize(.large).disabled(s.state == .stopping)
                }else{
                    Button{s.run()}label:{Label(t("شروع تبدیل","Transcribe"),systemImage:"play.fill")}
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(s.audio==nil || !s.selectedReady || !s.volumeReady || !s.dependenciesReady)
                        .keyboardShortcut(.return,modifiers:[.command])
                }
                Button{inspectorVisible.toggle()}label:{Image(systemName:"sidebar.trailing")}
                    .buttonStyle(.bordered).controlSize(.large)
                    .help(t("نمایش تنظیمات پردازش","Toggle inspector"))
                    .accessibilityLabel(t("نمایش تنظیمات پردازش","Toggle inspector"))
            }.padding(.horizontal,22).padding(.vertical,17)
            Divider()
            HSplitView{
                VStack(spacing:0){
                    timeline
                    Divider()
                    transcriptArea
                    Divider()
                    playerBar
                }.frame(minWidth:340,maxWidth:.infinity,maxHeight:.infinity)
                if inspectorVisible{
                    ScrollView{
                        VStack(alignment:.leading,spacing:18){
                            Text(t("تنظیمات پردازش","Transcription settings")).font(uiFont(16,.semibold))
                            importSection
                            Divider()
                            VStack(alignment:.leading,spacing:9){
                                Text(t("زبان گفتار","Speech language")).font(uiFont(12,.medium))
                                Picker(t("زبان گفتار","Speech language"),selection:$s.speechLanguage){
                                    ForEach(s.languageCodes,id:\.self){code in Text(s.languageName(code)).tag(code)}
                                }.labelsHidden().disabled(s.busy)
                                Text(t("فارسی پیش‌فرض است. برای تشخیص زبان، حالت خودکار را انتخاب کنید.","Persian is the default. Choose Auto-detect to identify speech language.")).font(uiFont(11)).foregroundStyle(.secondary)
                            }
                            Divider()
                            VStack(alignment:.leading,spacing:9){
                                Text(t("مدل پردازش","Recognition model")).font(uiFont(12,.medium))
                                Picker(t("مدل پردازش","Recognition model"),selection:$s.model){
                                    ForEach(0..<s.names.count,id:\.self){i in Text(s.names[i]).tag(i)}
                                }.labelsHidden().disabled(s.busy)
                                Label(s.selectedReady ? t("مدل آماده است","Model ready"):t("مدل نصب نشده است","Model not installed"),systemImage:s.selectedReady ? "checkmark.circle.fill":"arrow.down.circle")
                                    .font(uiFont(11)).foregroundStyle(s.selectedReady ? Color.green:Color.orange)
                                Button{ s.page = .models }label:{Label(t("مدیریت مدل‌ها","Manage models"),systemImage:"cpu")}.buttonStyle(.bordered)
                            }
                            Divider()
                            VStack(alignment:.leading,spacing:9){
                                Text(t("خروجی","Output")).font(uiFont(12,.medium))
                                Text("TXT · SRT · LOG").font(.caption).foregroundStyle(.secondary)
                                Text(s.displayOutputPath).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).environment(\.layoutDirection,.leftToRight)
                                Button(t("تغییر پوشه","Change folder")){s.pickDestination()}.disabled(s.busy)
                                Button(t("نمایش در Finder","Show in Finder")){s.openFolder()}
                            }.buttonStyle(.bordered)
                            if !s.dependenciesReady || !s.volumeReady{
                                Label(t("وابستگی‌ها یا پوشه مدل در دسترس نیستند.","Dependencies or model folder unavailable."),systemImage:"exclamationmark.triangle").font(uiFont(12)).foregroundStyle(.orange)
                                Link(t("راهنمای نصب","Installation guide"),destination:Studio.repository)
                            }
                        }.padding(18)
                    }.frame(minWidth:250,idealWidth:285,maxWidth:360,maxHeight:.infinity)
                        .background(Color(nsColor:.controlBackgroundColor))
                }
            }
        }.background(Color(nsColor:.windowBackgroundColor))
    }

    var importSection:some View{
        VStack(alignment:.leading,spacing:9){
            Button{ s.pickAudio() }label:{
                HStack(spacing:9){
                    Image(systemName:s.audio == nil ? "plus.circle":"waveform").font(.system(size:22))
                    VStack(alignment:.leading,spacing:4){
                        Text(s.audio?.lastPathComponent ?? t("انتخاب فایل","Choose media")).font(uiFont(12,.medium)).lineLimit(2)
                        Text(s.duration>0 ? Studio.clock(s.duration):"MP3 · M4A · WAV · MP4").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(5)
            }.buttonStyle(.bordered).disabled(s.busy)
            .onDrop(of:[UTType.fileURL.identifier],isTargeted:$hovering){providers in
                guard !s.busy,let provider=providers.first else{return false}
                _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}}
                return true
            }
            HStack{
                Text(t("شروع از","Start at")).font(uiFont(12))
                Spacer()
                TextField("00:00",text:$s.start).textFieldStyle(.roundedBorder)
                    .font(.system(.body,design:.monospaced)).multilineTextAlignment(.center)
                    .frame(width:92).environment(\.layoutDirection,.leftToRight).disabled(s.busy)
            }
        }
    }

    var timeline:some View{
        VStack(alignment:.leading,spacing:12){
            HStack(spacing:8){
                Image(systemName:s.state == .failed ? "exclamationmark.circle.fill":s.state == .done ? "checkmark.circle.fill":s.busy ? "waveform":"circle")
                    .foregroundStyle(s.state == .failed ? Color.red:s.state == .done ? Color.green:accent)
                Text(s.stateTitle).font(uiFont(13,.medium))
                Spacer()
                Text(s.effectiveLanguage).font(uiFont(12)).foregroundStyle(.secondary)
                Text("\(Int(s.progress))%").font(.system(size:16,weight:.semibold,design:.monospaced))
            }
            if s.state == .loading || s.state == .stopping{ProgressView()}else{ProgressView(value:s.progress,total:100).accessibilityLabel(t("پیشرفت پردازش","Transcription progress"))}
            HStack(alignment:.top,spacing:14){
                metric(t("پردازش‌شده","Audio processed"),Studio.clock(s.coveredAudio))
                metric(t("باقی‌مانده صوت","Audio remaining"),s.duration>0 ? Studio.clock(s.remainingAudio):"—")
                metric(t("زمان پردازش","Elapsed"),Studio.clock(s.elapsed))
                metric(t("برآورد پایان","ETA"),s.eta.map(Studio.clock) ?? "—")
            }
            if s.duration>0{
                Text(t("موقعیت در فایل: ","Source position: ")+Studio.clock(s.sourcePosition)+" / "+Studio.clock(s.duration))
                    .font(uiFont(11)).foregroundStyle(.secondary).monospacedDigit()
            }
            if s.state == .failed{Text(s.error).font(uiFont(12)).foregroundStyle(.red).textSelection(.enabled).lineLimit(4)}
        }.padding(18)
    }
    func metric(_ caption:String,_ value:String)->some View{
        VStack(alignment:.leading,spacing:5){
            Text(caption).font(uiFont(11)).foregroundStyle(.secondary).lineLimit(2)
            Text(value).font(.system(size:15,weight:.medium,design:.monospaced)).monospacedDigit()
                .contentTransition(.numericText()).environment(\.layoutDirection,.leftToRight)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    var matchingSegments:[LiveSegment]{
        let all=s.completed+s.provisional
        return search.isEmpty ? all:all.filter{$0.text.localizedCaseInsensitiveContains(search)}
    }
    var transcriptArea:some View{
        VStack(spacing:0){
            HStack(spacing:8){
                Text(t("متن","Transcript")).font(uiFont(15,.semibold))
                Text("\(s.completed.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength:2)
                if s.busy{
                    Toggle(t("دنبال کردن متن","Follow live"),isOn:$followLive).toggleStyle(.switch).controlSize(.small).font(uiFont(11))
                }
                Menu{
                    Button(t("کپی متن","Copy transcript")){s.copyTranscript()}.disabled(s.completed.isEmpty)
                    Button(t("باز کردن TXT","Open TXT")){s.openResult("txt")}.disabled(s.stem==nil)
                    Button(t("باز کردن SRT","Open SRT")){s.openResult("srt")}.disabled(s.stem==nil)
                    Button(t("باز کردن گزارش","Open log")){s.openResult("log")}.disabled(s.stem==nil)
                }label:{Label(t("خروجی","Export"),systemImage:"square.and.arrow.up")}
                .menuStyle(.borderlessButton).fixedSize()
            }.padding(.horizontal,18).padding(.top,13).padding(.bottom,9)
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
                    if s.audio==nil && !s.busy{Button{ s.pickAudio() }label:{Label(t("انتخاب فایل","Choose file"),systemImage:"plus")}.buttonStyle(.borderedProminent).controlSize(.large)}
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
                    }.onChange(of:s.segmentCount){_,_ in if followLive && search.isEmpty{proxy.scrollTo("end",anchor:.bottom)}}
                    .onChange(of:s.processed){_,_ in if followLive && search.isEmpty{proxy.scrollTo("end",anchor:.bottom)}}
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.textBackgroundColor))
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:nil){providers in
            guard !s.busy,let provider=providers.first else{return false}
            _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}};return true
        }
    }
    func segmentRow(_ seg:LiveSegment)->some View{
        let pending=s.provisional.contains(where:{$0.id==seg.id})
        let rtl=["fa","ar","he","ur","ps","sd","yi"].contains(seg.language)
        return VStack(alignment:.leading,spacing:8){
            HStack{
                Button{ s.seek(seg.start) }label:{Label(Studio.clock(seg.start),systemImage:"play.circle").font(.system(size:11,weight:.medium,design:.monospaced))}
                    .buttonStyle(.plain).foregroundStyle(accent).help(t("رفتن به زمان در فایل","Seek to timestamp"))
                Spacer()
                if pending{Text(t("در حال تثبیت","Live draft")).font(uiFont(10)).foregroundStyle(.secondary)}
                if !seg.language.isEmpty{Text(seg.language.uppercased()).font(.caption2).foregroundStyle(.secondary)}
            }
            Text(seg.text)
                .font(rtl ? .custom("Vazirmatn-Regular",size:16):.system(size:16))
                .lineSpacing(6).textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
                .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
                .opacity(pending ? 0.75:1)
        }.padding(.vertical,13).id(seg.id)
    }
    var playerBar:some View{
        HStack(spacing:12){
            Button{ s.seek(max(0,s.playbackTime-10)) }label:{Image(systemName:"gobackward.10")}.buttonStyle(.plain)
                .help(t("۱۰ ثانیه عقب","Back 10 seconds"))
            Button{ s.togglePlayback() }label:{Image(systemName:s.playing ? "pause.fill":"play.fill").font(.system(size:16,weight:.semibold)).frame(width:22)}
                .buttonStyle(.bordered).accessibilityLabel(s.playing ? t("توقف پخش","Pause playback"):t("پخش","Play"))
            Button{ s.seek(s.playbackTime+10) }label:{Image(systemName:"goforward.10")}.buttonStyle(.plain)
                .help(t("۱۰ ثانیه جلو","Forward 10 seconds"))
            Text(Studio.clock(s.playbackTime)).font(.caption.monospacedDigit())
            Slider(value:Binding(get:{min(s.playbackTime,max(1,s.duration))},set:{s.seek($0)}),in:0...max(1,s.duration))
                .accessibilityLabel(t("موقعیت پخش","Playback position"))
            Text(Studio.clock(s.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.padding(14).disabled(s.audio==nil || s.duration<=0)
            .environment(\.layoutDirection,.leftToRight)
    }

    var management:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:16){
                Text(t("مدل‌های گفتار","Speech models")).font(uiFont(27,.semibold))
                Text(t("مدل‌ها را دانلود کنید یا پوشه‌ای را که از قبل دارید انتخاب کنید.","Download models or choose an existing model directory.")).font(uiFont(13)).foregroundStyle(.secondary)
                modelPanel
            }.padding(24).frame(maxWidth:720,alignment:.leading).frame(maxWidth:.infinity,alignment:.topLeading)
        }
    }
    var preferences:some View{
        Form{
            Section(t("رابط کاربری","Interface")){
                Picker(t("زبان برنامه","App language"),selection:$s.fa){Text("فارسی").tag(true);Text("English").tag(false)}
            }
            Section(t("پردازش و فایل‌ها","Transcription and files")){
                Picker(t("زبان گفتار","Speech language"),selection:$s.speechLanguage){
                    ForEach(s.languageCodes,id:\.self){code in Text(s.languageName(code)).tag(code)}
                }.disabled(s.busy)
                LabeledContent(t("پوشه خروجی","Output folder")){Button(t("انتخاب","Choose")){s.pickDestination()}.disabled(s.busy)}
                Text(s.displayOutputPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                LabeledContent(t("پوشه مدل‌ها","Model folder")){Button(t("انتخاب","Choose")){s.pickModels()}.disabled(s.busy || s.downloadBusy)}
                Text(s.displayModelPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section(t("درباره","About")){
                Link("whisper.imoein.com",destination:Studio.website)
                Link("GitHub",destination:Studio.repository)
                Button(t("درباره Whisper Local","About Whisper Local")){s.showAbout=true}
            }
        }.formStyle(.grouped).frame(maxWidth:740).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
    }
    var modelPanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:11){
                label("cpu",t("مدیریت مدل‌ها","Model library"))
                ForEach(0..<3,id:\.self){i in modelRow(i)}
                HStack{
                    Button(t("پوشه مدل‌ها","Model folder")){s.pickModels()}.disabled(s.busy || s.downloadBusy)
                    Button(t("باز کردن","Open")){s.openModels()}
                    Spacer()
                    Link(t("دریافت مدل","Get models"),destination:URL(string:"https://huggingface.co/ggerganov/whisper.cpp/tree/main")!)
                }.buttonStyle(.bordered).font(uiFont(11))
                Text(s.displayModelPath).font(.system(size:10,design:.monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).environment(\.layoutDirection,.leftToRight)
                if !s.downloadState.isEmpty{
                    Text(s.downloadTitle).font(uiFont(11,.medium)).foregroundStyle(s.downloadState=="ERROR" ? .red:.secondary)
                }
                if !s.downloadError.isEmpty{
                    Text(s.downloadError).font(uiFont(11)).foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
                }
                Label(t("مدل کامل ممکن است روی رم ۸ گیگ کند باشد.","Full model may be demanding on 8 GB RAM."),systemImage:"info.circle").font(uiFont(11)).foregroundStyle(.secondary)
            }
        }
    }
    func modelRow(_ i:Int)->some View{
        let details=[t("سبک و سریع • 190 MB","Light & fast · 190 MB"),t("تعادل سرعت و دقت • 574 MB","Balanced · 574 MB"),t("بیشترین دقت • 3.10 GB","Highest accuracy · 3.10 GB")]
        return VStack(alignment:.leading,spacing:7){
            Button{s.model=i}label:{
                HStack(spacing:10){
                    Image(systemName:s.model==i ? "largecircle.fill.circle":"circle").foregroundStyle(s.model==i ? accent:.secondary)
                    VStack(alignment:.leading,spacing:4){
                        Text(s.names[i]).font(.system(size:13,weight:.semibold))
                        Text(details[i]).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:4)
                    pill(s.modelReady[i] ? t("آماده","Ready"):t("نصب نشده","Not installed"),s.modelReady[i] ? accent:.orange)
                }
            }.buttonStyle(.plain).disabled(s.busy)
            if !s.modelReady[i]{
                if s.partialBytes[i]>0 || s.downloading==i{
                    HStack{
                        Text(ByteCountFormatter.string(fromByteCount:s.partialBytes[i],countStyle:.file)).font(uiFont(11))
                        Spacer()
                        Text(String(format:"%.1f%%",100*Double(s.partialBytes[i])/Double(s.sizes[i]))).font(.caption.monospacedDigit())
                    }.foregroundStyle(.secondary)
                    ProgressView(value:Double(s.partialBytes[i]),total:Double(s.sizes[i]))
                }
                HStack{
                    if s.externalPartial[i]{
                        Label(t("دانلود توسط ابزار دیگر","External download"),systemImage:"arrow.down.circle").font(uiFont(11)).foregroundStyle(.secondary)
                    }else if s.downloading==i{
                        Button(t("توقف موقت","Pause")){s.pauseDownload()}.disabled(s.downloadState=="PAUSING")
                        Spacer()
                        Text(s.downloadTitle).font(uiFont(11)).foregroundStyle(.secondary)
                    }else{
                        Button{ s.beginDownload(i) }label:{Label(s.partialBytes[i]>0 ? t("ادامه دانلود","Resume download"):t("دانلود مدل","Download model"),systemImage:"arrow.down.circle")}
                            .disabled(s.busy || s.downloadBusy || Studio.python==nil)
                    }
                }.buttonStyle(.bordered).controlSize(.small)
            }
        }.padding(10).background(s.model==i ? accent.opacity(0.08):Color.clear,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(s.model==i ? accent:Color.primary.opacity(0.08),lineWidth:1))
    }
    var aboutPanel:some View{
        VStack(spacing:16){
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:84,height:84)
            Text("Whisper Local").font(.system(size:28,weight:.semibold))
            Text("Version 1.5.0 · Apple Silicon").font(.system(size:12)).foregroundStyle(.secondary)
            Text(t("استودیوی متن‌باز تبدیل گفتار به متن؛ تولید و توسعه در imoein.com","An open-source local transcription studio, created and developed at imoein.com.")).font(uiFont(14)).multilineTextAlignment(.center)
            Divider()
            Link("whisper.imoein.com",destination:Studio.website).environment(\.layoutDirection,.leftToRight)
            Link(t("کد منبع و انتشارها در GitHub","Source code and releases on GitHub"),destination:Studio.repository)
            Text(t("مجوز پروژه: Apache License 2.0","Project license: Apache License 2.0")).font(uiFont(13,.medium))
            Text(t("موتور Whisper.cpp با مجوز MIT و فونت وزیرمتن با مجوز OFL منتشر شده‌اند.","Whisper.cpp is MIT-licensed; Vazirmatn is OFL-licensed.")).font(uiFont(11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(t("بستن","Close")){s.showAbout=false}.keyboardShortcut(.cancelAction)
        }.padding(30).frame(width:480).font(uiFont(14)).environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
    }
}
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate,NSToolbarDelegate,NSToolbarItemValidation{
    let studio=Studio()
    var window:NSWindow!
    var toolbarObserver:AnyCancellable?
    let openID=NSToolbarItem.Identifier("openMedia")
    let copyID=NSToolbarItem.Identifier("copyTranscript")
    let modelsID=NSToolbarItem.Identifier("manageModels")
    let aboutID=NSToolbarItem.Identifier("about")
    @objc func openMedia(){studio.pickAudio()}
    @objc func copyText(){studio.copyTranscript()}
    @objc func manageModels(){studio.page = .models}
    @objc func showInfo(){studio.showAbout=true}
    func toolbarAllowedItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier]{[openID,copyID,modelsID,aboutID,.flexibleSpace,.space]}
    func toolbarDefaultItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier]{[openID,.flexibleSpace,modelsID,copyID,aboutID]}
    func toolbar(_ toolbar:NSToolbar,itemForItemIdentifier id:NSToolbarItem.Identifier,willBeInsertedIntoToolbar flag:Bool)->NSToolbarItem?{
        let item=NSToolbarItem(itemIdentifier:id)
        var icon:String;var label:String;var action:Selector
        switch id{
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
        if item.itemIdentifier==openID{return !studio.busy}
        if item.itemIdentifier==copyID{return !studio.completed.isEmpty}
        return true
    }
    func installToolbar(){
        let bar=NSToolbar(identifier:"WhisperLocalToolbar")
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
        fileMenu.addItem(withTitle:studio.tr("بستن پنجره","Close Window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w");fileItem.submenu=fileMenu
        let editItem=NSMenuItem();main.addItem(editItem);let editMenu=NSMenu(title:studio.tr("ویرایش","Edit"))
        for (title,action,key) in [(studio.tr("برش","Cut"),#selector(NSText.cut(_:)),"x"),(studio.tr("کپی","Copy"),#selector(NSText.copy(_:)),"c"),(studio.tr("چسباندن","Paste"),#selector(NSText.paste(_:)),"v"),(studio.tr("انتخاب همه","Select All"),#selector(NSText.selectAll(_:)),"a")]{editMenu.addItem(withTitle:title,action:action,keyEquivalent:key)}
        editItem.submenu=editMenu;NSApp.mainMenu=main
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
        installToolbar();installMenu()
        toolbarObserver=studio.$fa.dropFirst().sink{[weak self] _ in DispatchQueue.main.async{self?.installMenu();self?.installToolbar()}}
        window.center();window.makeKeyAndOrderFront(nil);window.makeFirstResponder(nil);NSApp.activate(ignoringOtherApps:true)
        if studio.captureMode,let i=CommandLine.arguments.firstIndex(of:"--capture-ui"),CommandLine.arguments.count>i+1{
            let folder=URL(fileURLWithPath:CommandLine.arguments[i+1],isDirectory:true)
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            window.setContentSize(NSSize(width:1180,height:790))
            window.appearance=NSAppearance(named:.aqua)
            studio.fa=true;studio.speechLanguage="fa";studio.model=1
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
    func waitToCapture(_ folder:URL,remaining:Int){
        if studio.busy && remaining>0{
            DispatchQueue.main.asyncAfter(deadline:.now()+1){self.waitToCapture(folder,remaining:remaining-1)}
            return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
            self.window.makeFirstResponder(nil)
            self.capture(folder.appendingPathComponent("whisper-local-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+2){
                self.window.makeFirstResponder(nil)
                self.capture(folder.appendingPathComponent("whisper-local-en.png"))
                NSApp.terminate(nil)
            }
        }
    }
    func capture(_ url:URL){
        guard let view=window.contentView else{return}
        view.layoutSubtreeIfNeeded();view.displayIfNeeded()
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{return}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:url)}
    }
    func windowShouldClose(_ sender:NSWindow)->Bool{
        if studio.busy || studio.downloadBusy{let a=NSAlert();a.messageText=studio.tr("ابتدا پردازش یا دانلود را متوقف کنید.","Pause the download or stop transcription first.");a.runModal();return false};return true
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        if studio.busy || studio.downloadBusy{return .terminateCancel};return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
let app=NSApplication.shared
let delegate=AppDelegate()
app.delegate=delegate
app.setActivationPolicy(.regular)
app.run()
