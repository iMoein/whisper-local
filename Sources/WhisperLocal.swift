import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import CoreText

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
    func setAudio(_ url:URL){guard !busy,url.isFileURL else{return}; audio=url; state = .idle; error=""; progress=0; stem=nil;elapsed=0}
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
        pending=Data();progress=0;error="";lastLog="";stem=nil;elapsed=0;state = .loading;stopRequested=false
        proc=task;startDate=Date()
        pipe.fileHandleForReading.readabilityHandler={[weak self] h in
            let data=h.availableData
            if data.isEmpty{h.readabilityHandler=nil;return}
            DispatchQueue.main.async{self?.consume(data)}
        }
        task.terminationHandler={[weak self] t in
            DispatchQueue.main.async{
                guard let self=self else{return}
                self.proc=nil
                if let date=self.startDate{self.elapsed=Date().timeIntervalSince(date)}
                if self.stopRequested || t.terminationStatus==130{self.state = .stopped}
                else if t.terminationStatus==0{self.state = .done;self.progress=100}
                else{self.fail(self.lastLog.isEmpty ? self.tr("پردازش ناموفق بود. فایل گزارش را بررسی کنید.","Transcription failed. Check the log file."):self.lastLog)}
            }
        }
        do{try task.run()}catch{proc=nil;fail(error.localizedDescription)}
    }
    func consume(_ data:Data){
        pending.append(data)
        while let nl=pending.firstIndex(of:10){
            let line=String(decoding:pending.prefix(upTo:nl),as:UTF8.self);pending.removeSubrange(...nl)
            if line.hasPrefix("OUTPUT "){stem=URL(fileURLWithPath:String(line.dropFirst(7)))}
            else if line.hasPrefix("PROGRESS "),let n=Double(line.dropFirst(9)){
                progress=max(0,min(100,n));if busy && !stopRequested{state = .running}
            }else if !line.hasPrefix("DONE "){lastLog=line}
        }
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
    @State private var showAbout=false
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
    var body:some View {
        VStack(spacing:0){
            header
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16){
                    if !s.volumeReady{
                        Label(t("پوشه مدل‌ها یا موتور در دسترس نیست.","Model folder or engine is unavailable."),systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if !s.dependenciesReady {
                        HStack{
                            Label(t("برای پردازش، Python 3 و FFmpeg لازم است.","Python 3 and FFmpeg are required."),systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Spacer()
                            Link(t("راهنمای نصب","Setup guide"),destination:Studio.repository)
                        }
                    }
                    HStack(alignment:.top,spacing:16){
                        VStack(alignment:.leading,spacing:16){sourcePanel; outputPanel}.frame(maxWidth:.infinity,alignment:.topLeading)
                        VStack(alignment:.leading,spacing:16){modelPanel; processingPanel}.frame(maxWidth:.infinity,alignment:.topLeading)
                    }
                    if s.stem != nil && !s.busy && (s.state == .done || s.state == .stopped || s.state == .failed){resultsPanel}
                }.padding(24)
            }
            Divider()
            footer
        }
        .background(Color(nsColor:.windowBackgroundColor))
        .tint(accent)
        .font(uiFont(14))
        .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .environment(\.locale,Locale(identifier:s.fa ? "fa_IR":"en_US"))
        .frame(minWidth:760,minHeight:620)
        .sheet(isPresented:$showAbout){aboutPanel}
    }
    var header:some View{
        HStack(spacing:14){
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:58,height:58)
            VStack(alignment:.leading,spacing:5){
                Text("Whisper Local").font(.system(size:25,weight:.semibold))
                Text(t("استودیوی شخصی تبدیل گفتار به متن","Your private transcription studio")).font(uiFont(12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button{showAbout=true}label:{Image(systemName:"info.circle").font(.system(size:18))}.buttonStyle(.borderless).help(t("درباره برنامه","About"))
            pill(t("پردازش محلی","Local processing"),accent)
            Picker(t("زبان رابط","Interface language"),selection:$s.fa){
                Text("English").font(.system(size:12)).tag(false); Text("فارسی").font(.custom("Vazirmatn-Medium",size:12)).tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width:150)
                .environment(\.layoutDirection,.leftToRight)
                .help(t("زبان رابط کاربری","Interface language"))
        }.padding(.horizontal,24).padding(.vertical,18)
    }
    var sourcePanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:13){
                label("waveform",t("۱. فایل ورودی","1. Source"))
                VStack(spacing:9){
                    Image(systemName:s.audio == nil ? "arrow.down.doc":"waveform.circle.fill").font(.system(size:32,weight:.light)).foregroundStyle(accent)
                    Text(s.audio?.lastPathComponent ?? t("فایل را اینجا رها کنید","Drop an audio or video file here"))
                        .font(uiFont(14,.medium)).lineLimit(2).multilineTextAlignment(.center)
                    if let url=s.audio {
                        Text(url.deletingLastPathComponent().path).font(uiFont(12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }else{Text("MP3 · M4A · WAV · MP4").font(uiFont(12)).foregroundStyle(.secondary)}
                    Button(t("انتخاب فایل","Browse files")){s.pickAudio()}.buttonStyle(.bordered).disabled(s.busy)
                }.frame(maxWidth:.infinity,minHeight:144)
                    .padding(12)
                    .background(accent.opacity(hovering ? 0.12:0.035),in:RoundedRectangle(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(accent.opacity(hovering ? 0.8:0.35),style:StrokeStyle(lineWidth:1.2,dash:[5,4])))
                    .onDrop(of:[UTType.fileURL.identifier],isTargeted:$hovering){providers in
                        guard !s.busy,let provider=providers.first else{return false}
                        _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}}
                        return true
                    }
                HStack{
                    VStack(alignment:.leading,spacing:4){
                        Text(t("زمان شروع","Start time")).font(uiFont(12,.medium))
                        Text(t("از این نقطه به بعد پردازش می‌شود.","Transcribe from this point onwards.")).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("00:00",text:$s.start).textFieldStyle(.roundedBorder).font(.system(.body,design:.monospaced)).multilineTextAlignment(.center).frame(width:100).environment(\.layoutDirection,.leftToRight).disabled(s.busy)
                }
                VStack(alignment:.leading,spacing:6){
                    HStack{
                        Label(t("زبان گفتار","Speech language"),systemImage:"character.bubble").font(uiFont(12))
                        Spacer()
                        Picker(t("زبان گفتار","Speech language"),selection:$s.speechLanguage){
                            ForEach(s.languageCodes,id:\.self){code in Text(s.languageName(code)).tag(code)}
                        }.labelsHidden().frame(maxWidth:200).disabled(s.busy)
                    }
                    Text(t("زبان گفتار مستقل از زبان رابط است؛ متن ترجمه نمی‌شود.","Speech language is independent of the interface. Audio is not translated.")).font(uiFont(11)).foregroundStyle(.secondary)
                }
            }
        }
    }
    var outputPanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:12){
                label("folder",t("۳. خروجی","3. Output"))
                HStack(spacing:8){pill("TXT",accent);pill("SRT",accent);pill("LOG",.secondary);Spacer()}
                Text(s.displayOutputPath).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                HStack{
                    Button{ s.pickDestination() }label:{Label(t("تغییر پوشه","Change folder"),systemImage:"folder")}.disabled(s.busy)
                    Button{ s.openFolder() }label:{Label(t("باز کردن","Open"),systemImage:"arrow.up.right.square")}
                    Spacer()
                }.buttonStyle(.bordered)
            }
        }
    }
    var modelPanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:11){
                label("cpu",t("۲. مدل پردازش","2. Model"))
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
    var processingPanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:12){
                HStack{label("chart.bar.xaxis",t("۴. وضعیت پردازش","4. Processing"));Spacer();Text(s.elapsedText).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)}
                HStack{Text(s.stateTitle).font(uiFont(13,.medium));Spacer();Text("\(Int(s.progress))%").font(.system(size:22,weight:.semibold,design:.rounded)).monospacedDigit()}
                if s.state == .loading || s.state == .stopping{ProgressView()}else{ProgressView(value:s.progress,total:100)}
                if s.state == .failed{
                    Text(s.error).font(uiFont(12)).foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
                }else if s.state == .stopped{
                    Text(t("بخش‌های تکمیل‌شده حفظ شده‌اند.","Completed segments have been preserved.")).font(uiFont(12)).foregroundStyle(.secondary)
                }else{
                    Text(t("موتور محلی • Metal • یک پردازش همزمان","Local engine · Metal · Single job")).font(uiFont(12)).foregroundStyle(.secondary)
                }
            }
        }
    }
    var resultsPanel:some View{
        Panel{
            HStack{
                label("doc.text",t("فایل‌های خروجی","Results"));Spacer()
                Button("TXT"){s.openResult("txt")};Button("SRT"){s.openResult("srt")};Button("LOG"){s.openResult("log")}
            }.buttonStyle(.bordered)
        }
    }
    var aboutPanel:some View{
        VStack(spacing:16){
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:84,height:84)
            Text("Whisper Local").font(.system(size:28,weight:.semibold))
            Text("Version 1.4.0 · Apple Silicon").font(.system(size:12)).foregroundStyle(.secondary)
            Text(t("استودیوی متن‌باز تبدیل گفتار به متن؛ تولید و توسعه در imoein.com","An open-source local transcription studio, created and developed at imoein.com.")).font(uiFont(14)).multilineTextAlignment(.center)
            Divider()
            Link("whisper.imoein.com",destination:Studio.website).environment(\.layoutDirection,.leftToRight)
            Link(t("کد منبع و انتشارها در GitHub","Source code and releases on GitHub"),destination:Studio.repository)
            Text(t("مجوز پروژه: Apache License 2.0","Project license: Apache License 2.0")).font(uiFont(13,.medium))
            Text(t("موتور Whisper.cpp با مجوز MIT و فونت وزیرمتن با مجوز OFL منتشر شده‌اند.","Whisper.cpp is MIT-licensed; Vazirmatn is OFL-licensed.")).font(uiFont(11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(t("بستن","Close")){showAbout=false}.keyboardShortcut(.cancelAction)
        }.padding(30).frame(width:480).font(uiFont(14)).environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
    }
    var footer:some View{
        HStack(spacing:12){
            VStack(alignment:.leading,spacing:4){
                Label(t("فایل‌های شما به سرور ارسال نمی‌شوند.","Your audio stays on this device."),systemImage:"lock.shield").font(uiFont(12)).foregroundStyle(.secondary)
                Text("Whisper Local 1.4.0 · Apple Silicon").font(uiFont(11)).foregroundStyle(.tertiary)
            }
            Spacer()
            if s.busy {
                Button(role:.destructive){s.stop()}label:{Label(t("توقف","Stop"),systemImage:"stop.fill")}.disabled(s.state == .stopping).controlSize(.large)
            }else{
                Button{ s.run() }label:{Label(t("شروع تبدیل","Start transcription"),systemImage:"play.fill").frame(minWidth:126)}
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(s.audio==nil || !s.selectedReady || !s.volumeReady || !s.dependenciesReady)
                    .keyboardShortcut(.return,modifiers:[.command])
            }
        }.padding(.horizontal,24).padding(.vertical,16)
    }
}
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate{
    let studio=Studio()
    var window:NSWindow!
    func applicationDidFinishLaunching(_ notification:Notification){
        for name in ["Regular","Medium","SemiBold"] {
            if let url=Bundle.main.url(forResource:"Vazirmatn-"+name,withExtension:"ttf",subdirectory:"Fonts"){
                CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
            }
        }
        let loaded=["Regular","Medium","SemiBold"].allSatisfy{NSFont(name:"Vazirmatn-"+$0,size:14) != nil}
        try? (loaded ? "Vazirmatn: all 3 weights loaded" : "Vazirmatn: registration incomplete").write(toFile:Studio.root+"/font-status.txt",atomically:true,encoding:.utf8)
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:730),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="Whisper Local";window.minSize=NSSize(width:780,height:650)
        window.isReleasedWhenClosed=false;window.delegate=self
        window.contentView=NSHostingView(rootView:StudioView(s:studio))
        window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        if studio.captureMode,let i=CommandLine.arguments.firstIndex(of:"--capture-ui"),CommandLine.arguments.count>i+1{
            let folder=URL(fileURLWithPath:CommandLine.arguments[i+1],isDirectory:true)
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            window.setContentSize(NSSize(width:1120,height:940))
            window.appearance=NSAppearance(named:.aqua)
            studio.fa=true;studio.speechLanguage="fa";studio.model=1
            DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
                self.capture(folder.appendingPathComponent("whisper-local-fa.png"))
                self.studio.fa=false
                DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
                    self.capture(folder.appendingPathComponent("whisper-local-en.png"))
                    NSApp.terminate(nil)
                }
            }
        }
        let main=NSMenu();let item=NSMenuItem();main.addItem(item)
        let menu=NSMenu();menu.addItem(withTitle:"Quit Whisper Local",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");item.submenu=menu;NSApp.mainMenu=main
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
