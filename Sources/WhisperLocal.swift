import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import CoreText
import AVFoundation
import Darwin

enum WorkspacePage: String, CaseIterable, Identifiable {
    case transcript, models, settings, about, monitor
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
    var modelID:String?=nil
    var lastRunPath:String?=nil
    var sourceSize:Int64?=nil
    var sourceModified:Double?=nil
    var approvedIDs:[String]?=nil
    var excludedIDs:[String]?=nil
    var lastEditedID:String?=nil
    var lastApprovedID:String?=nil
    var manualLocationChosen:Bool?=nil
    var rawStemPath:String?=nil
    var editedTXTPath:String?=nil
    var editedSRTPath:String?=nil
}
enum ProjectValidationError:Error {
    case extensionMismatch,unsupportedSchema,invalidTimeline,duplicateIDs,invalidSegment(Int),invalidCheckpoint
}
enum ProjectValidation {
    // AVFoundation and ffprobe can differ by a few codec frames. Accept only
    // a bounded end-of-media discrepancy, retaining every original timestamp.
    static let endTolerance:Double=0.1
    static func canonicalDuration(_ project:TranscriptProject)throws->Double{
        guard project.schema==1 else{throw ProjectValidationError.unsupportedSchema}
        guard project.duration.isFinite,project.duration>0,project.start.isFinite,project.start>=0,project.start<project.duration else{throw ProjectValidationError.invalidTimeline}
        guard Set(project.segments.map(\.id)).count==project.segments.count else{throw ProjectValidationError.duplicateIDs}
        var extent=project.duration
        for (index,seg) in project.segments.enumerated(){
            guard seg.start.isFinite,seg.end.isFinite,seg.start>=0,seg.end>=seg.start,seg.end<=project.duration+endTolerance else{throw ProjectValidationError.invalidSegment(index+1)}
            extent=max(extent,seg.end)
        }
        if let processed=project.processed{
            guard processed.isFinite,processed>=0,processed<=project.duration-project.start+endTolerance else{throw ProjectValidationError.invalidCheckpoint}
            extent=max(extent,project.start+processed)
        }
        return extent
    }
}
enum NoticeKind {case success,info,error}
enum NoticeSource:Hashable {case action,save,export,playback,transcription,download}
struct StudioNotice:Identifiable,Equatable{
    let id=UUID()
    let kind:NoticeKind
    let source:NoticeSource
    let title:String
    let message:String
}
enum ProjectSaveState {case none,dirty,saved,failed}
enum ReviewFilter:String,CaseIterable {case all,unreviewed,edited,approved,excluded}
enum TranscriptReview {
    static func at(_ time:Double,_ segments:[LiveSegment])->LiveSegment?{
        guard time.isFinite,time>=0 else{return nil}
        // A half-open interval prevents highlighting the previous line at a shared boundary.
        return segments.last(where:{$0.start<=time && time<$0.end})
    }
    static func matches(_ filter:ReviewFilter,id:String,edits:[String:String],approved:Set<String>)->Bool{
        switch filter{
        case .all:return true
        case .unreviewed:return !approved.contains(id)
        case .edited:return edits[id] != nil
        case .approved:return approved.contains(id)
        case .excluded:return false
        }
    }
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
struct UpdateRelease:Decodable {
    struct Asset:Decodable {
        let name:String
        let browser_download_url:String
        let size:Int64
    }
    let tag_name:String
    let draft:Bool
    let prerelease:Bool
    let body:String?
    let assets:[Asset]
    static let endpoint=URL(string:"https://api.github.com/repos/iMoein/whisper-local/releases/latest")!
    static let releases=URL(string:"https://github.com/iMoein/whisper-local/releases")!
    static func version(_ raw:String)->[Int]?{
        let text=raw.hasPrefix("v") ? String(raw.dropFirst()):raw
        let parts=text.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count==3 else{return nil}
        var nums:[Int]=[]
        for part in parts{
            guard !part.isEmpty,part.allSatisfy({$0.isASCII && $0.isNumber}),let n=Int(part),n>=0 else{return nil}
            nums.append(n)
        }
        return nums
    }
    var number:String{tag_name.hasPrefix("v") ? String(tag_name.dropFirst()):tag_name}
    func isNewer(than installed:String)->Bool{
        guard !draft,!prerelease,let a=Self.version(installed),let b=Self.version(tag_name) else{return false}
        return a.lexicographicallyPrecedes(b)
    }
    var page:URL{Self.releases.appendingPathComponent("tag").appendingPathComponent(tag_name)}
    func asset(_ name:String)->Asset?{
        guard Self.version(tag_name) != nil,!draft,!prerelease else{return nil}
        let expected=Self.releases.appendingPathComponent("download").appendingPathComponent(tag_name).appendingPathComponent(name)
        return assets.first{$0.name==name && $0.size>0 && $0.browser_download_url==expected.absoluteString}
    }
    var dmg:Asset?{asset("Whisper-Local-"+number+"-macOS-arm64.dmg")}
    var checksum:Asset?{asset("SHA256SUMS.txt")}
}
enum UpdateCheckState {case idle, checking, current, available, failed}
final class Studio: ObservableObject {
    static var appVersion:String{Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.6.0"}
    @Published var automaticUpdates=UserDefaults.standard.object(forKey:"automaticUpdates") as? Bool ?? true {
        didSet{if !captureMode{UserDefaults.standard.set(automaticUpdates,forKey:"automaticUpdates")}}
    }
    @Published var updateState:UpdateCheckState = .idle
    @Published var updateRelease:UpdateRelease?
    @Published var updateCheckedAt:Date?
    @Published var updateError:String=""
    private var updateLastAttempt:Date?
    private var updateTask:URLSessionDataTask?
    private lazy var updateSession:URLSession={
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=15;config.timeoutIntervalForResource=25
        config.httpShouldSetCookies=false;config.httpCookieStorage=nil;config.urlCredentialStorage=nil
        return URLSession(configuration:config)
    }()
    func checkUpdates(manual:Bool=false,installed:String?=nil,completion:(()->Void)?=nil){
        guard updateTask==nil else{return}
        if !manual{
            guard automaticUpdates,!captureMode else{return}
            if let last=updateLastAttempt,Date().timeIntervalSince(last)<6*3600{return}
        }
        updateLastAttempt=Date();updateState = .checking;updateError=""
        var request=URLRequest(url:UpdateRelease.endpoint)
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        request.setValue("WhisperLocal/"+Self.appVersion,forHTTPHeaderField:"User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let currentVersion=installed ?? Self.appVersion
        updateTask=updateSession.dataTask(with:request){[weak self] data,response,error in
            var release:UpdateRelease?
            var code=""
            if error != nil{code="network"}
            else if let response=response as? HTTPURLResponse{
                if response.statusCode==403 || response.statusCode==429{code="rate"}
                else if response.statusCode==404{code="missing"}
                else if response.statusCode != 200{code="server"}
                else if let data=data,data.count<2_000_000,let decoded=try? JSONDecoder().decode(UpdateRelease.self,from:data),
                    !decoded.draft,!decoded.prerelease,UpdateRelease.version(decoded.tag_name) != nil,UpdateRelease.version(currentVersion) != nil{release=decoded}
                else{code="invalid"}
            }else{code="network"}
            DispatchQueue.main.async{
                guard let self=self else{return}
                self.updateTask=nil
                if let release=release{
                    self.updateCheckedAt=Date()
                    self.updateRelease=release.isNewer(than:currentVersion) ? release:nil
                    self.updateState=self.updateRelease==nil ? .current:.available
                }else{self.updateError=code;self.updateState = .failed}
                completion?()
            }
        }
        updateTask?.resume()
    }
    var updateErrorMessage:String{
        switch updateError{
        case "rate":return tr("محدودیت درخواست GitHub؛ کمی بعد دوباره بررسی کنید.","GitHub rate limit; try again later.")
        case "missing":return tr("نسخه عمومی در GitHub پیدا نشد.","No public release was found on GitHub.")
        case "invalid":return tr("اطلاعات نسخه قابل اعتبارسنجی نبود.","Release information could not be validated.")
        case "server":return tr("GitHub پاسخ ناموفق داد؛ دوباره تلاش کنید.","GitHub returned an error; try again.")
        default:return tr("ارتباط با GitHub برقرار نشد. اینترنت را بررسی کنید.","Could not reach GitHub. Check your internet connection.")
        }
    }
    func openUpdateDownload(){
        guard let release=updateRelease else{return}
        if let asset=release.dmg,let url=URL(string:asset.browser_download_url){NSWorkspace.shared.open(url)}
        else{NSWorkspace.shared.open(release.page)}
    }

    static let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Whisper Local",isDirectory:true).path
    static let resources=Bundle.main.resourceURL!.path
    static let engine=resources+"/Engine/whisper-worker"
    static let website=URL(string:"https://whisper.imoein.com")!
    static let repository=URL(string:"https://github.com/iMoein/whisper-local")!
    static let runtime=resources+"/Engine/whisper-runtime"
    static var runtimeReady:Bool{
        FileManager.default.isExecutableFile(atPath:runtime) && FileManager.default.isExecutableFile(atPath:engine)
    }
    @Published var modelDirectory=URL(fileURLWithPath:UserDefaults.standard.string(forKey:"modelDirectory") ?? root+"/Models",isDirectory:true)
    @Published var dependenciesReady=false
    let ids=["small","turbo","large"]
    let files=["ggml-small-q5_1.bin","ggml-large-v3-turbo-q5_0.bin","ggml-large-v3.bin"]
    let names=["Small Q5","Large V3 Turbo Q5","Large V3 Full"]
    let sizes:[Int64]=[190085487,574041195,3095033483]
    let languageCodes=["fa","en","auto","ar","tr","de","fr","es","nl","ru","zh","ja","ko","pt","it","hi","ur","az","uk","pl","ca","sv","id","fi","vi","he","el","ms","cs","ro","da","hu","ta","no","th","hr","bg","lt","la","mi","ml","cy","sk","te","lv","bn","sr","sl","kn","et","mk","br","eu","is","hy","ne","mn","bs","kk","sq","sw","gl","mr","pa","si","km","sn","yo","so","af","oc","ka","be","tg","sd","gu","am","yi","lo","uz","fo","ht","ps","tk","nn","mt","sa","lb","my","bo","tl","mg","as","tt","haw","ln","ha","ba","jw","su","yue"]
    @Published var speechLanguage=UserDefaults.standard.string(forKey:"speechLanguage") ?? "fa" {didSet{if !captureMode{UserDefaults.standard.set(speechLanguage,forKey:"speechLanguage")}}}
    @Published var page:WorkspacePage? = .transcript
    @Published var inspectorVisible=true
    @Published var autoStarting=false
    private var autoStartSignature:[String]?
    private var resumeBase:Double=0
    private var elapsedBase:Double=0
    private var resumePrefix=""
    private var keepProject=false
    private var lastRun:URL?
    private var jobModelID:String?
    private var sourceSize:Int64?
    private var sourceModified:Double?
    @Published var dialogOpen=false
    private var jobSignature:[String]{[audio?.path ?? "",String(model),speechLanguage,start,destination.path,modelDirectory.path]}
    var startValid:Bool{guard let x=parseStart() else{return false};return duration<=0 || x<duration}
    var canRequestStart:Bool{
        audio != nil && startValid && volumeReady && dependenciesReady && !busy && !autoStarting && (selectedReady || (!downloadBusy && !externalPartial[model]))
    }
    @discardableResult func requestStart(forceNew:Bool=false)->Bool{
        if !forceNew && canResume{return resumeTranscription()}
        guard !dialogOpen,canRequestStart,confirmRestart() else{return false}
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
    @Published var completed:[LiveSegment]=[]{didSet{refreshReadingSegment()}}
    @Published var edits:[String:String]=[:]
    @Published var approvedIDs:Set<String>=[]
    @Published var excludedIDs:Set<String>=[]{didSet{refreshReadingSegment()}}
    @Published var lastEditedID:String?
    @Published var lastApprovedID:String?
    @Published var projectLocation:URL?
    @Published var manualLocationChosen=false
    @Published var editedTXT:URL?
    @Published var editedSRT:URL?
    var includedSegments:[LiveSegment]{completed.filter{!excludedIDs.contains($0.id)}}
    var lastEditTarget:String?{
        if let id=lastEditedID,edits[id] != nil,!excludedIDs.contains(id),completed.contains(where:{$0.id==id}){return id}
        return includedSegments.last(where:{edits[$0.id] != nil})?.id
    }
    var lastApprovalTarget:String?{
        if let id=lastApprovedID,approvedIDs.contains(id),!excludedIDs.contains(id){return id}
        return includedSegments.last(where:{approvedIDs.contains($0.id)})?.id
    }
    func toggleExclusion(_ seg:LiveSegment){
        guard completed.contains(where:{$0.id==seg.id}) else{return}
        if excludedIDs.contains(seg.id){excludedIDs.remove(seg.id)}
        else{
            if editingID==seg.id{editingID=nil}
            if activeSegmentID==seg.id{player.pause();playing=false;clearSegmentPlayback()}
            excludedIDs.insert(seg.id)
        }
        scheduleSave()
    }
    func finishEditing()->Bool{
        guard saveProject(manual:false) else{return false}
        editingID=nil
        return true
    }
    @Published private(set) var readingSegmentID:String?
    var readingSegment:LiveSegment?{guard let id=readingSegmentID else{return nil};return includedSegments.first{$0.id==id}}
    func refreshReadingSegment(){
        let id=TranscriptReview.at(playbackTime,includedSegments)?.id
        if readingSegmentID != id{readingSegmentID=id}
    }
    func toggleApproval(_ seg:LiveSegment){
        guard completed.contains(where:{$0.id==seg.id}),!excludedIDs.contains(seg.id) else{return}
        if approvedIDs.contains(seg.id){approvedIDs.remove(seg.id);if lastApprovedID==seg.id{lastApprovedID=nil}}
        else{approvedIDs.insert(seg.id);lastApprovedID=seg.id}
        scheduleSave()
    }
    @Published var editingID:String?{
        didSet{
            if oldValue != editingID,oldValue != nil,activeSegmentID==oldValue{
                player.pause();playing=false;clearSegmentPlayback()
            }
        }
    }
    @Published var activeSegmentID:String?
    @Published var saveStatus=""
    @Published private(set) var projectSaveState:ProjectSaveState = .none
    @Published private(set) var lastSavedAt:Date?
    @Published private(set) var projectSaveError=""
    @Published private(set) var notices:[StudioNotice]=[]
    var visibleNotice:StudioNotice?{notices.first(where:{$0.kind == .error}) ?? notices.last}
    func notify(_ kind:NoticeKind,_ source:NoticeSource,_ title:String,_ message:String=""){
        if kind == .error,notices.contains(where:{$0.source==source && $0.kind==kind && $0.title==title && $0.message==message}){return}
        notices.removeAll{$0.source==source || ($0.kind != .error && kind != .error)}
        let notice=StudioNotice(kind:kind,source:source,title:title,message:message)
        notices.append(notice)
        if kind != .error{
            DispatchQueue.main.asyncAfter(deadline:.now()+4.5){[weak self] in self?.dismissNotice(notice.id)}
        }
        NSAccessibility.post(element:NSApp.mainWindow as Any? ?? NSApplication.shared,notification:.announcementRequested,userInfo:[.announcement:title+(message.isEmpty ? "":". "+message),.priority:kind == .error ? NSAccessibilityPriorityLevel.high.rawValue:NSAccessibilityPriorityLevel.medium.rawValue])
    }
    func dismissNotice(_ id:UUID){notices.removeAll{$0.id==id}}
    func clearNotice(_ source:NoticeSource){notices.removeAll{$0.source==source}}
    func showSaveError(){
        guard !projectSaveError.isEmpty else{return}
        notify(.error,.save,tr("ذخیره پروژه ناموفق بود","Project could not be saved"),projectSaveError)
    }
    func retryProjectSave(){_ = saveProject(manual:true)}
    @Published var saveFailed=false
    private var saveWork:DispatchWorkItem?
    private var playbackLimit:Double?
    private var playbackGeneration=0
    private var boundaryObserver:Any?
    private var playbackSegment:LiveSegment?
    private var segmentSeeking=false
    var projectURL:URL?{projectLocation ?? stem.map{URL(fileURLWithPath:$0.path+".whisper.json")}}
    func sameFile(_ a:URL,_ b:URL)->Bool{
        let x=a.standardizedFileURL.resolvingSymlinksInPath(),y=b.standardizedFileURL.resolvingSymlinksInPath()
        if x==y{return true}
        if let ax=try? x.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject,
           let by=try? y.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject{return ax==by}
        return false
    }
    func protectedPaths()->[URL]{
        var urls=[audio,projectURL].compactMap{$0}
        for base in [stem,lastRun].compactMap({$0}){
            for ext in [".txt",".srt",".log",".original.txt",".original.srt",".whisper.json"]{urls.append(URL(fileURLWithPath:base.path+ext))}
        }
        return urls
    }
    var canResume:Bool{
        audio != nil && projectURL != nil && !busy && !autoStarting && state != .done && duration>0 && (processed>0 || (lastRun != nil && state == .stopped)) && processed<sourceLength-0.001
    }
    var checkpoint:Double{min(duration,jobStart+processed)}
    func mediaIdentity(_ url:URL)->(Int64?,Double?){
        let v=try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        return (v?.fileSize.map(Int64.init),v?.contentModificationDate?.timeIntervalSince1970)
    }
    func showActionError(_ message:String){
        if projectSaveState == .failed && message==saveStatus{showSaveError();return}
        notify(.error,.action,tr("انجام عملیات ممکن نشد","Could not complete the action"),message)
    }
    func choosePanel(_ panel:NSSavePanel,_ action:@escaping(URL)->Void){
        guard !dialogOpen else{return}
        dialogOpen=true;NSApp.activate(ignoringOtherApps:true)
        if let window=NSApp.keyWindow ?? NSApp.mainWindow,window.attachedSheet==nil{
            panel.beginSheetModal(for:window){[weak self] result in
                self?.dialogOpen=false
                if result == .OK,let url=panel.url{action(url)}
            }
        }else{
            panel.begin{[weak self] result in
                self?.dialogOpen=false
                if result == .OK,let url=panel.url{action(url)}
            }
        }
    }
    func saveProjectManually(saveAs:Bool=false){
        guard let audio=audio,duration>0 else{showActionError(tr("ابتدا یک فایل صوتی یا ویدیویی معتبر باز کنید.","Open a valid audio or video file first."));return}
        if manualLocationChosen && !saveAs,projectURL != nil{_ = saveProject(manual:true);return}
        guard startValid || projectURL != nil else{showActionError(tr("زمان شروع را اصلاح کنید.","Enter a valid start time."));return}
        guard !busy,!autoStarting else{if projectURL != nil && !saveAs{_ = saveProject(manual:true)}else{showActionError(tr("پس از پایان پردازش مسیر ذخیره را انتخاب کنید.","Choose a save location after processing finishes."))};return}
        let panel=NSSavePanel();panel.canCreateDirectories=true;panel.directoryURL=projectURL?.deletingLastPathComponent() ?? destination
        panel.allowedContentTypes=[.json];panel.nameFieldStringValue=projectURL?.lastPathComponent ?? (audio.deletingPathExtension().lastPathComponent+".whisper.json")
        panel.message=tr("محل ذخیره پروژه قابل ویرایش را انتخاب کنید.","Choose where to save the editable project.")
        choosePanel(panel){[weak self] url in _=self?.saveProjectAt(url)}
    }
    @discardableResult func saveProjectAt(_ url:URL)->Bool{
        guard url.lastPathComponent.hasSuffix(".whisper.json"),!busy,!autoStarting,let audio=audio,duration>0 else{showActionError(tr("نام فایل باید به whisper.json ختم شود.","Use the .whisper.json extension."));return false}
        if sameFile(url,audio) || [editedTXT,editedSRT].compactMap({$0}).contains(where:{sameFile(url,$0)}){showActionError(tr("مسیر ذخیره با فایل دیگری تداخل دارد.","Choose a different project filename."));return false}
        let previous=projectLocation,chosen=manualLocationChosen
        if projectURL==nil{jobStart=parseStart() ?? 0;jobLanguage=speechLanguage;jobModelID=ids[model]}
        projectLocation=url;manualLocationChosen=true
        if saveProject(manual:true){return true}
        projectLocation=previous;manualLocationChosen=chosen
        return false
    }
    @discardableResult func resumeTranscription()->Bool{
        guard canResume,!dialogOpen,let audio=audio else{return false}
        let identity=mediaIdentity(audio)
        if !FileManager.default.fileExists(atPath:audio.path) || (sourceSize != nil && identity.0 != sourceSize) || (sourceModified != nil && identity.1 != sourceModified){
            showActionError(tr("فایل صوتی اصلی تغییر کرده یا در دسترس نیست؛ ادامه امن نیست.","Original media changed or is unavailable; cannot safely resume."));return false
        }
        if let id=jobModelID,let i=ids.firstIndex(of:id){model=i}
        if languageCodes.contains(jobLanguage){speechLanguage=jobLanguage}
        refresh()
        guard selectedReady,dependenciesReady,volumeReady else{
            showActionError(tr("مدل اصلی یا موتور داخلی برنامه در دسترس نیست.","The original model or bundled runtime is unavailable."));return false
        }
        guard saveProject() else{showActionError(saveStatus);return false}
        run(resume:true);return busy
    }
    func segmentText(_ seg:LiveSegment)->String{TranscriptExport.text(seg,edits)}
    func edit(_ seg:LiveSegment,_ value:String){
        guard completed.contains(where:{$0.id==seg.id}) else{return}
        guard value != segmentText(seg) else{return}
        approvedIDs.remove(seg.id);if lastApprovedID==seg.id{lastApprovedID=nil};lastEditedID=seg.id
        if value==seg.text{edits.removeValue(forKey:seg.id)}else{edits[seg.id]=value}
        scheduleSave()
    }
    func scheduleSave(){
        if projectSaveState != .failed{projectSaveState = .dirty}
        saveWork?.cancel()
        let work=DispatchWorkItem{[weak self] in _=self?.saveProject()}
        saveWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)
    }
    @discardableResult func saveProject(manual:Bool=false)->Bool{
        saveWork?.cancel();saveWork=nil
        guard let url=projectURL,let audio=audio,duration>0 else{
            if edits.isEmpty && approvedIDs.isEmpty && completed.isEmpty{
                projectSaveState = .none;return true
            }
            projectSaveState = .failed;saveFailed=true
            projectSaveError=tr("مسیر ذخیره پروژه هنوز آماده نیست. پروژه را ذخیره کنید و دوباره تلاش کنید.","The project save location is unavailable. Save the project and try again.")
            saveStatus=projectSaveError;showSaveError();return false
        }
        do{
            let project=TranscriptProject(schema:1,mediaPath:audio.path,duration:duration,start:jobStart,language:jobLanguage,segments:completed,edits:edits,processed:processed,finished:state == .done,elapsed:elapsed,detectedLanguage:detectedLanguage,modelID:jobModelID,lastRunPath:lastRun?.path,sourceSize:sourceSize,sourceModified:sourceModified,approvedIDs:approvedIDs.sorted(),excludedIDs:excludedIDs.sorted(),lastEditedID:lastEditedID,lastApprovedID:lastApprovedID,manualLocationChosen:manualLocationChosen,rawStemPath:stem?.path,editedTXTPath:editedTXT?.path,editedSRTPath:editedSRT?.path)
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            try encoder.encode(project).write(to:url,options:.atomic)
            saveFailed=false;saveStatus=tr("پروژه ذخیره شد","Project saved")
            projectSaveState = .saved;lastSavedAt=Date();projectSaveError="";notices.removeAll{$0.source == .save && $0.kind == .error}
            if manual{clearNotice(.action);notify(.success,.save,tr("پروژه ذخیره شد","Project saved"),url.lastPathComponent)}
            return true
        }catch{
            saveFailed=true;projectSaveError=error.localizedDescription
            saveStatus=tr("ذخیره پروژه ناموفق: ","Project save failed: ")+projectSaveError
            projectSaveState = .failed;showSaveError();return false
        }
    }
    func exportEdited(_ timed:Bool,saveAs:Bool=false){
        guard !completed.isEmpty else{return}
        let previous=timed ? editedSRT:editedTXT
        if let previous=previous,!saveAs{writeEditedExport(timed,to:previous);return}
        let panel=NSSavePanel();panel.canCreateDirectories=true;panel.directoryURL=previous?.deletingLastPathComponent() ?? projectURL?.deletingLastPathComponent() ?? destination
        panel.allowedContentTypes=[timed ? UTType(filenameExtension:"srt") ?? .plainText:.plainText]
        panel.nameFieldStringValue=previous?.lastPathComponent ?? ((audio?.deletingPathExtension().lastPathComponent ?? "Transcript")+"-edited."+(timed ? "srt":"txt"))
        panel.message=tr("محل ذخیره متن نهایی را انتخاب کنید.","Choose where to save the edited transcript.")
        choosePanel(panel){[weak self] url in self?.writeEditedExport(timed,to:url)}
    }
    func writeEditedExport(_ timed:Bool,to url:URL){
        let other=timed ? editedTXT:editedSRT
        guard !protectedPaths().contains(where:{sameFile(url,$0)}),!(other.map{sameFile(url,$0)} ?? false),url.pathExtension.lowercased()==(timed ? "srt":"txt") else{notify(.error,.export,tr("خروجی ذخیره نشد","Export not saved"),tr("برای حفظ فایل اصلی، نام دیگری برای خروجی انتخاب کنید.","Choose a different filename to preserve the original."));return}
        do{
            let text=timed ? TranscriptExport.subtitles(includedSegments,edits):TranscriptExport.clean(includedSegments,edits)
            try text.write(to:url,atomically:true,encoding:.utf8)
            if timed{editedSRT=url}else{editedTXT=url}
            _=saveProject()
            notify(.success,.export,tr("خروجی ذخیره شد","Export saved"),url.lastPathComponent)
        }catch{notify(.error,.export,tr("خروجی ذخیره نشد","Export not saved"),error.localizedDescription)}
    }
    func openProject(){
        guard !busy,!autoStarting else{return}
        guard saveProject() else{showActionError(saveStatus);return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.json];panel.message=tr("فایل پروژه Whisper Local را انتخاب کنید","Choose a Whisper Local project")
        choosePanel(panel){[weak self] url in
            guard let self=self else{return}
            if !self.loadProject(url){self.showActionError(self.saveStatus)}
        }
    }
    @discardableResult func loadProject(_ url:URL)->Bool{
        guard !busy,!autoStarting,saveProject() else{return false}
        do{
            let project=try JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:url))
            guard url.lastPathComponent.hasSuffix(".whisper.json") else{throw ProjectValidationError.extensionMismatch}
            let recoveredDuration=try ProjectValidation.canonicalDuration(project)
            let source=URL(fileURLWithPath:project.mediaPath)
            guard FileManager.default.fileExists(atPath:source.path) else{saveFailed=true;saveStatus=tr("فایل صوتی اصلی در مسیر پروژه پیدا نشد.","Original media was not found at its saved path.");return false}
            let identity=mediaIdentity(source)
            guard (project.sourceSize == nil || project.sourceSize==identity.0),(project.sourceModified == nil || project.sourceModified==identity.1) else{
                saveFailed=true;saveStatus=tr("فایل صوتی پس از ذخیره پروژه تغییر کرده است.","The media has changed since this project was saved.");return false
            }
            setAudio(source)
            stem=project.rawStemPath.map{URL(fileURLWithPath:$0)}
            if stem==nil && project.manualLocationChosen==nil{stem=URL(fileURLWithPath:String(url.path.dropLast(".whisper.json".count)))}
            projectLocation=url;manualLocationChosen=project.manualLocationChosen ?? false
            editedTXT=project.editedTXTPath.map{URL(fileURLWithPath:$0)};editedSRT=project.editedSRTPath.map{URL(fileURLWithPath:$0)}
            mediaTask?.cancel();mediaTask=nil;authoritativeDuration=true
            duration=recoveredDuration;jobStart=project.start;start=Self.clock(project.start);jobLanguage=project.language
            completed=project.segments;edits=project.edits;approvedIDs=Set(project.approvedIDs ?? []).intersection(Set(completed.map(\.id)))
            excludedIDs=Set(project.excludedIDs ?? []).intersection(Set(completed.map(\.id)))
            lastEditedID=project.lastEditedID;lastApprovedID=project.lastApprovedID
            jobModelID=project.modelID
            if let id=project.modelID,let i=ids.firstIndex(of:id){model=i}
            if languageCodes.contains(project.language){speechLanguage=project.language}
            lastRun=project.lastRunPath.map{URL(fileURLWithPath:$0)} ?? (project.manualLocationChosen==nil ? stem:nil)
            elapsed=project.elapsed ?? 0;detectedLanguage=project.detectedLanguage ?? (completed.last?.language ?? "")
            processed=min(sourceLength,max(0,project.processed ?? ((completed.map(\.end).max() ?? jobStart)-jobStart)))
            progress=sourceLength>0 ? min(100,processed/sourceLength*100):0
            state = project.finished==true ? .done:.stopped; if state == .done{progress=100};saveFailed=false;saveStatus=tr("پروژه برای ویرایش باز شد","Project reopened for editing");projectSaveState = .saved;lastSavedAt=nil;clearNotice(.action);notify(.success,.action,tr("پروژه باز شد","Project opened"),url.lastPathComponent);return true
        }catch{
            saveFailed=true
            let detail:String
            switch error{
            case ProjectValidationError.extensionMismatch:detail=tr("پسوند فایل پروژه باید whisper.json باشد.","Expected a .whisper.json project.")
            case ProjectValidationError.unsupportedSchema:detail=tr("نسخه ساختار پروژه پشتیبانی نمی‌شود.","Unsupported project schema.")
            case ProjectValidationError.invalidTimeline:detail=tr("مدت فایل یا زمان شروع پروژه نامعتبر است.","Invalid project duration or start time.")
            case ProjectValidationError.duplicateIDs:detail=tr("شناسه تکراری در قطعات پروژه وجود دارد.","Duplicate segment identifiers.")
            case ProjectValidationError.invalidSegment(let index):detail=tr("زمان‌بندی قطعه شماره ","Invalid timing in segment ")+String(index)
            case ProjectValidationError.invalidCheckpoint:detail=tr("نقطه ادامه پردازش نامعتبر است.","Invalid transcription checkpoint.")
            case is DecodingError:detail=tr("ساختار JSON پروژه قابل خواندن نیست.","Project JSON could not be decoded.")
            default:detail=error.localizedDescription
            }
            saveStatus=tr("باز کردن پروژه ناموفق: ","Could not open project: ")+detail;return false
        }
    }
    func confirmRestart()->Bool{
        guard !completed.isEmpty || processed>0 else{return true}
        guard saveProject() else{return false}
        if captureMode && CommandLine.arguments.contains("--test-resume-integration"){return true}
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
        if !requestStart(forceNew:true){start=old}
    }
    @Published var provisional:[LiveSegment]=[]
    @Published var detectedLanguage=""
    @Published var jobLanguage=""
    @Published var processingSeconds:Double=0
    @Published var playbackTime:Double=0{didSet{refreshReadingSegment()}}
    @Published var playing=false
    let player=AVPlayer()
    @Published var playbackSpeed:Float=1
    @Published var volume:Float=1
    @Published var waveform:[Float]=[]
    @Published var waveformLoading=false
    private var waveformToken=UUID()
    private var waveformProcess:Process?
    func changeSpeed(_ rate:Float){playbackSpeed=rate;if playing{player.rate=rate}}
    func changeVolume(_ value:Float){volume=value;player.volume=value}
    func prepareWaveform(_ url:URL){
        if let old=waveformProcess,old.isRunning{old.terminate()};waveformProcess=nil
        let token=UUID();waveformToken=token;waveform=[];waveformLoading=false
        guard Self.runtimeReady else{return}
        waveformLoading=true
        let proc=Process(),pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:Self.runtime)
        proc.arguments=["waveform",url.path]
        proc.standardOutput=pipe;proc.standardError=FileHandle.nullDevice
        do{try proc.run();waveformProcess=proc}catch{waveformLoading=false;return}
        DispatchQueue.global(qos:.utility).async{[weak self] in
            var envelope:[Float]=[]
            do{
                let h=pipe.fileHandleForReading
                // Stream 20 ms peak values, then downsample to visible bins.
                var carry=Data()
                var peak:Float=0;var count=0
                while true{
                    let data=h.availableData;if data.isEmpty{break}
                    carry.append(data)
                    let even=carry.count/2*2
                    carry.withUnsafeBytes{bytes in
                        for i in stride(from:0,to:even,by:2){
                            let value=Int16(bitPattern:UInt16(bytes[i]) | UInt16(bytes[i+1])<<8)
                            peak=max(peak,abs(Float(value)/32768));count+=1
                            if count==320{envelope.append(peak);count=0;peak=0}
                        }
                    }
                    carry.removeFirst(even)
                }
                if count>0{envelope.append(peak)}
                proc.waitUntilExit()
                if proc.terminationStatus != 0{envelope=[]}
            }
            let bins=144
            let reduced:[Float]=(0..<bins).map{i in
                guard !envelope.isEmpty else{return 0}
                let a=i*envelope.count/bins,b=min(envelope.count,max(a+1,(i+1)*envelope.count/bins))
                return envelope[a..<b].max() ?? 0
            }
            let highest=max(0.01,reduced.max() ?? 0)
            let result=envelope.isEmpty ? []:reduced.map{min(1,$0/highest)}
            DispatchQueue.main.async{guard let self=self,self.waveformToken==token else{return};self.waveform=result;self.waveformLoading=false;self.waveformProcess=nil}
        }
    }
    private var playerObserver:Any?
    private var playerEndObserver:NSObjectProtocol?
    private var mediaTask:Task<Void,Never>?
    private var authoritativeDuration=false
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
        saveWork?.cancel();saveWork=nil;projectSaveState = .none;lastSavedAt=nil;projectSaveError="";clearNotice(.save);clearNotice(.action);clearNotice(.playback);clearNotice(.transcription);clearNotice(.export);edits=[:];approvedIDs=[];excludedIDs=[];lastEditedID=nil;lastApprovedID=nil;editedTXT=nil;editedSRT=nil;readingSegmentID=nil;editingID=nil;saveStatus="";saveFailed=false;completed=[];provisional=[];processed=0;processingSeconds=0;detectedLanguage="";jobLanguage="";jobStart=0
    }
    func copyTranscript(){
        guard !completed.isEmpty else{return}
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(TranscriptExport.clean(includedSegments,edits),forType:.string){notify(.success,.action,tr("متن کپی شد","Transcript copied"))}else{showActionError(tr("کپی متن انجام نشد.","Could not copy the transcript."))}
    }
    func clearSegmentPlayback(){
        playbackGeneration+=1;playbackLimit=nil;playbackSegment=nil;segmentSeeking=false;activeSegmentID=nil
        if let observer=boundaryObserver{player.removeTimeObserver(observer);boundaryObserver=nil}
    }
    func segmentBounds(_ seg:LiveSegment)->(Double,Double){
        let end=min(duration>0 ? duration:seg.end,seg.end)
        return (max(0,min(seg.start,end)),end)
    }
    func atSegmentEnd(){
        guard let seg=playbackSegment,!segmentSeeking,playing else{return}
        if editingID==seg.id{
            seekSegment(seg,to:segmentBounds(seg).0,resume:true)
        }else{player.pause();playing=false;clearSegmentPlayback()}
    }
    func seekSegment(_ seg:LiveSegment,to seconds:Double,resume:Bool){
        guard audio != nil else{return}
        let bounds=segmentBounds(seg)
        guard bounds.1>bounds.0 else{return}
        let time=max(bounds.0,min(seconds,max(bounds.0,bounds.1-0.04)))
        clearSegmentPlayback();player.pause()
        let generation=playbackGeneration
        activeSegmentID=seg.id;playbackSegment=seg;playbackLimit=bounds.1;segmentSeeking=true;playing=resume;playbackTime=time
        player.seek(to:CMTime(seconds:time,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero){[weak self] ok in
            DispatchQueue.main.async{
                guard let self=self,self.playbackGeneration==generation else{return}
                self.segmentSeeking=false
                guard ok,self.player.currentItem?.status != .failed else{
                    self.playing=false;self.clearSegmentPlayback()
                    self.notify(.error,.playback,self.tr("پخش صوت ناموفق بود","Playback failed"),self.tr("پخش این فایل در پلیر ممکن نیست.","This media cannot be played in the player."));return
                }
                self.boundaryObserver=self.player.addBoundaryTimeObserver(forTimes:[NSValue(time:CMTime(seconds:bounds.1,preferredTimescale:600))],queue:.main){[weak self] in
                    guard let self=self,self.playbackGeneration==generation else{return}
                    self.atSegmentEnd()
                }
                if self.playing{self.player.playImmediately(atRate:self.playbackSpeed)}
            }
        }
    }
    func playSegment(_ seg:LiveSegment){
        guard audio != nil else{return}
        if activeSegmentID==seg.id{
            if playing{
                player.pause();playing=false
                if !segmentSeeking{let now=player.currentTime().seconds;let bounds=segmentBounds(seg);if now.isFinite{playbackTime=max(bounds.0,min(now,bounds.1))}}
                return
            }
            seekSegment(seg,to:playbackTime,resume:true)
        }else{seekSegment(seg,to:seg.start,resume:true)}
    }
    func skipSegment(_ seg:LiveSegment,_ delta:Double){
        let pos=activeSegmentID==seg.id ? playbackTime:seg.start
        seekSegment(seg,to:pos+delta,resume:activeSegmentID==seg.id && playing)
    }
    func seek(_ seconds:Double){
        guard audio != nil else{return}
        if let seg=playbackSegment,editingID==seg.id{seekSegment(seg,to:seconds,resume:playing);return}
        clearSegmentPlayback()
        let time=max(0,min(seconds,duration>0 ? duration:seconds))
        player.seek(to:CMTime(seconds:time,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        playbackTime=time
    }
    func togglePlayback(){
        guard audio != nil else{return}
        if let seg=playbackSegment{playSegment(seg);return}
        if playing{player.pause();playing=false;clearSegmentPlayback()}
        else{clearSegmentPlayback();if playbackTime>=duration && duration>0{seek(0)};player.playImmediately(atRate:playbackSpeed);playing=true}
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
            if self.segmentSeeking{return}
            let observed=self.playbackSegment != nil && !self.playing ? self.player.currentTime().seconds:time.seconds
            if observed.isFinite && abs(self.playbackTime-observed)>0.05{self.playbackTime=observed}
            if let end=self.playbackLimit,self.playing,time.seconds>=end{
                self.atSegmentEnd();return
            }
            if self.playbackSegment != nil{return}
            let active=self.player.rate>0;if self.playing != active{self.playing=active}
        }
        playerEndObserver=NotificationCenter.default.addObserver(forName:.AVPlayerItemDidPlayToEndTime,object:nil,queue:.main){[weak self] notification in
            guard let self=self,let item=notification.object as? AVPlayerItem,item === self.player.currentItem,let end=self.playbackLimit,self.player.currentTime().seconds>=end-0.1 else{return}
            self.atSegmentEnd()
        }
        refresh()
        timer=Timer.publish(every:1.5,on:.main,in:.common).autoconnect().sink{[weak self] _ in self?.refresh()}
    }
    func tr(_ f:String,_ e:String)->String{fa ? f:e}
    func refresh(){
        volumeReady=FileManager.default.isExecutableFile(atPath:Self.engine) && FileManager.default.fileExists(atPath:modelDirectory.path)
        dependenciesReady=Self.runtimeReady
        modelReady=files.enumerated().map{i,name in
            var info=stat();guard stat(modelDirectory.path+"/"+name,&info)==0 else{return false}
            return Int64(info.st_size)==sizes[i]
        }
        externalPartial=files.map{FileManager.default.fileExists(atPath:modelDirectory.appendingPathComponent($0+".part").path)}
        partialBytes=files.enumerated().map{i,name in
            if modelReady[i]{return sizes[i]}
            let suffix=externalPartial[i] ? ".part" : ".download.part"
            var info=stat();let ok=stat(modelDirectory.appendingPathComponent(name+suffix).path,&info)==0
            return ok ? min(sizes[i],Int64(info.st_size)):0
        }
        downloadBytes=partialBytes[2]
        if busy,let date=startDate{elapsed=elapsedBase+Date().timeIntervalSince(date)}
    }
    func beginDownload(_ i:Int){
        guard !downloadBusy,!busy,modelReady.indices.contains(i),!modelReady[i],!externalPartial[i],Self.runtimeReady else{return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:Self.runtime)
        task.arguments=["download",ids[i],modelDirectory.path]
        task.standardOutput=pipe;task.standardError=pipe
        clearNotice(.download);downloadProc=task;downloading=i;downloadState="DOWNLOADING";downloadError="";pauseRequested=false;downloadBuffer=Data()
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
            if self.downloadState=="ERROR"{self.notify(.error,.download,self.tr("دریافت مدل ناموفق بود","Model download failed"),self.downloadError)}
            else if self.downloadState=="DONE"{self.notify(.success,.download,self.tr("مدل آماده استفاده است","Model ready"),self.names[i])}
            if self.autoStarting{self.finishAutoStart(task.terminationStatus==0 && self.modelReady[i] && !self.pauseRequested)}
        }}
        do{try task.run()}catch{downloadProc=nil;downloading=nil;downloadState="ERROR";downloadError=error.localizedDescription;notify(.error,.download,tr("دریافت مدل ناموفق بود","Model download failed"),downloadError);finishAutoStart(false)}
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
        choosePanel(panel){[weak self] url in self?.setAudio(url)}
    }
    func setAudio(_ url:URL){
        guard !busy,!autoStarting,url.isFileURL else{return}
        guard saveProject() else{showActionError(saveStatus);return}
        mediaTask?.cancel();authoritativeDuration=false;clearSegmentPlayback();player.pause();playing=false;playbackTime=0
        audio=url;state = .idle;error="";progress=0;stem=nil;projectLocation=nil;manualLocationChosen=false;lastRun=nil;elapsed=0;duration=0;resetTranscript();page = .transcript;start="00:00:00"
        let identity=mediaIdentity(url);sourceSize=identity.0;sourceModified=identity.1
        let asset=AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        player.replaceCurrentItem(with:AVPlayerItem(asset:asset));prepareWaveform(url)
        mediaTask=Task { @MainActor [weak self] in
            if let d=try? await asset.load(.duration),d.seconds.isFinite,d.seconds>0,!Task.isCancelled,self?.audio==url,self?.authoritativeDuration==false{self?.duration=d.seconds}
        }
    }
    func pickModels(){
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=modelDirectory
        choosePanel(panel){[weak self] url in guard let self=self else{return};self.modelDirectory=url;if !self.captureMode{UserDefaults.standard.set(url.path,forKey:"modelDirectory")};self.refresh()}
    }
    func openModels(){
        try? FileManager.default.createDirectory(at:modelDirectory,withIntermediateDirectories:true)
        NSWorkspace.shared.open(modelDirectory)
    }
    func pickDestination(){
        guard !busy,!autoStarting else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=destination
        choosePanel(panel){[weak self] url in self?.destination=url;if self?.captureMode==false{UserDefaults.standard.set(url.path,forKey:"outputDirectory")}}
    }
    func openFolder(){do{try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true);NSWorkspace.shared.open(destination)}catch{fail(error.localizedDescription)}}
    func openResult(_ ext:String){
        guard let stem=stem else{return}
        if ext=="txt" || ext=="srt"{
            let url=URL(fileURLWithPath:stem.path+".original."+ext)
            let raw=ext=="srt" ? TranscriptExport.subtitles(completed,[:]):completed.map{"["+Self.clock($0.start)+"] "+$0.text}.joined(separator:"\n")+"\n"
            do{try raw.write(to:url,atomically:true,encoding:.utf8);NSWorkspace.shared.open(url)}catch{showActionError(error.localizedDescription)}
        }else{
            let url=URL(fileURLWithPath:(lastRun ?? stem).path+"."+ext)
            if FileManager.default.fileExists(atPath:url.path){NSWorkspace.shared.open(url)}else{showActionError(tr("فایل گزارش هنوز موجود نیست.","The log is not available yet."))}
        }
    }
    func parseStart()->Double?{TimecodeMask.seconds(start)}
    func fail(_ message:String){error=message;state = .failed;notify(.error,.transcription,tr("پردازش ناموفق بود","Transcription failed"),message)}
    func run(resume:Bool=false){
        guard let audio=audio,!busy else{return}
        guard FileManager.default.fileExists(atPath:audio.path) else{fail(tr("فایل صوتی در دسترس نیست.","Media is unavailable."));return}
        refresh()
        guard dependenciesReady,volumeReady,selectedReady else{fail(tr("مدل یا حافظه اکسترنال آماده نیست.","The model or external drive is not ready."));return}
        guard let seconds=resume ? checkpoint:parseStart(),duration<=0 || seconds<duration else{fail(tr("زمان شروع معتبر نیست.","Invalid start time."));return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:Self.runtime)
        let runDestination=resume ? (lastRun?.deletingLastPathComponent() ?? stem?.deletingLastPathComponent() ?? destination):destination
        task.arguments=["transcribe",audio.path,String(seconds),runDestination.path,ids[model],modelDirectory.path,speechLanguage]
        task.standardOutput=pipe;task.standardError=pipe
        guard saveProject() else{return}
        clearSegmentPlayback();player.pause();playing=false
        keepProject=resume || (projectURL != nil && lastRun==nil && completed.isEmpty && processed==0 && state != .done)
        resumeBase=resume ? processed:0;elapsedBase=resume ? elapsed:0
        resumePrefix=resume ? UUID().uuidString+"-":""
        if !resume{
            resetTranscript();jobStart=seconds;jobLanguage=speechLanguage;jobModelID=ids[model]
            if !keepProject{stem=nil;projectLocation=nil;manualLocationChosen=false};lastRun=nil
        }
        page = .transcript
        clearNotice(.transcription);pending=Data();progress=sourceLength>0 ? 100*resumeBase/sourceLength:0;error="";lastLog="";elapsed=elapsedBase;state = .loading;stopRequested=false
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
                    if let date=self.startDate{self.elapsed=self.elapsedBase+Date().timeIntervalSince(date)}
                    if self.stopRequested || status==130{self.state = .stopped}
                    else if status==0{self.state = .done;self.progress=100}
                    else{self.fail(self.lastLog.isEmpty ? self.tr("پردازش ناموفق بود. فایل گزارش را بررسی کنید.","Transcription failed. Check the log file."):self.lastLog)}
                    let saved=self.saveProject()
                    if self.state == .done{self.notify(.success,.transcription,self.tr("رونویسی تکمیل شد","Transcription complete"),self.tr("متن آماده بازبینی و خروجی است.","The transcript is ready to review and export."))}
                    else if self.state == .stopped{self.notify(.info,.transcription,self.tr("پردازش متوقف شد","Transcription stopped"),saved ? self.tr("بخش‌های تکمیل‌شده محفوظ هستند.","Completed segments are preserved."):"")}
                }
            }
        }catch{proc=nil;fail(error.localizedDescription)}
    }
    func consume(_ data:Data){
        pending.append(data)
        while let nl=pending.firstIndex(of:10){
            let line=String(decoding:pending.prefix(upTo:nl),as:UTF8.self);pending.removeSubrange(...nl)
            if line.hasPrefix("OUTPUT "){let url=URL(fileURLWithPath:String(line.dropFirst(7)));lastRun=url;if !keepProject || stem==nil{stem=url};scheduleSave()}
            else if line.hasPrefix("MEDIA "),let event=decode(MediaEvent.self,line,6){
                mediaTask?.cancel();mediaTask=nil;authoritativeDuration=true
                duration=event.duration;if resumeBase==0{jobStart=event.start};jobLanguage=event.requested;if resumeBase==0{detectedLanguage=event.requested=="auto" ? "":event.requested}
            }
            else if line.hasPrefix("READY "){if !stopRequested{state = .running}}
            else if line.hasPrefix("CHUNK "){provisional=[]}
            else if line.hasPrefix("LIVE "),let seg=decode(LiveSegment.self,line,5){
                let seg=uniqueSegment(seg)
                if let i=provisional.firstIndex(where:{$0.id==seg.id}){provisional[i]=seg}else{provisional.append(seg)}
                if !seg.language.isEmpty{detectedLanguage=seg.language}
            }
            else if line.hasPrefix("COMMIT "),let event=decode(CommitEvent.self,line,7){
                completed.append(contentsOf:event.segments.map(uniqueSegment));provisional=[];processed=min(sourceLength,resumeBase+event.processed);processingSeconds=elapsedBase+event.seconds;scheduleSave()
                if !event.language.isEmpty{detectedLanguage=event.language}
                if captureMode && CommandLine.arguments.contains("--test-resume-integration") && resumePrefix.isEmpty && !stopRequested && jobStart>0 && processed<sourceLength{stop()}
            }
            else if line.hasPrefix("PROGRESS "),let n=Double(line.dropFirst(9)){
                progress=sourceLength>0 ? max(0,min(100,100*(resumeBase+(sourceLength-resumeBase)*n/100)/sourceLength)):max(0,min(100,n));if busy && !stopRequested{state = .running}
            }else if !line.hasPrefix("DONE "){lastLog=line}
        }
    }
    func uniqueSegment(_ seg:LiveSegment)->LiveSegment{LiveSegment(id:resumePrefix+seg.id,start:seg.start,end:seg.end,text:seg.text,language:seg.language)}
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
    @Environment(\.colorScheme) var scheme
    let content:Content
    init(@ViewBuilder content:()->Content){self.content=content()}
    var body:some View {
        content.padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(RoundedRectangle(cornerRadius:16).fill(scheme == .dark ? Color(white:0.145):Color.white))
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
        .background(scheme == .dark ? Color(white:0.19):Color(white:0.91),in:RoundedRectangle(cornerRadius:11))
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
final class CenteredTimeEditor:NSTextView{
    override func layout(){
        super.layout()
        if let font=font,let manager=layoutManager{
            let height=manager.defaultLineHeight(for:font)
            let inset=NSSize(width:0,height:max(0,(bounds.height-height)/2))
            if abs(textContainerInset.height-inset.height)>0.25{textContainerInset=inset}
        }
    }
    override func mouseDown(with event:NSEvent){
        let firstClick=window?.firstResponder !== self
        super.mouseDown(with:event)
        if firstClick && window?.firstResponder === self && event.clickCount==1 && isEditable{
            selectAll(nil)
        }
    }
    override func resignFirstResponder()->Bool{
        let accepted=super.resignFirstResponder()
        if accepted{setSelectedRange(NSRange(location:0,length:0))}
        return accepted
    }
}
struct MaskedTimeInput:NSViewRepresentable {
    @Binding var value:String
    let fa:Bool
    @Environment(\.isEnabled) var enabled
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->CenteredTimeEditor{
        let view=CenteredTimeEditor(frame:NSRect(x:0,y:0,width:180,height:38))
        view.isRichText=false;view.importsGraphics=false;view.drawsBackground=false
        view.isVerticallyResizable=false;view.isHorizontallyResizable=false
        view.isAutomaticQuoteSubstitutionEnabled=false;view.isAutomaticDashSubstitutionEnabled=false
        view.isAutomaticTextReplacementEnabled=false;view.isAutomaticSpellingCorrectionEnabled=false
        view.textContainer?.widthTracksTextView=true
        view.textContainer?.heightTracksTextView=false
        view.textContainer?.containerSize=NSSize(width:180,height:10000)
        view.textContainer?.maximumNumberOfLines=1
        view.textContainer?.lineFragmentPadding=0
        view.alignment = .center;view.baseWritingDirection = .leftToRight
        view.delegate=context.coordinator
        view.setAccessibilityLabel(fa ? "زمان شروع؛ ساعت، دقیقه و ثانیه":"Start time; hours, minutes, seconds")
        return view
    }
    func updateNSView(_ view:CenteredTimeEditor,context:Context){
        context.coordinator.parent=self
        view.isEditable=enabled;view.isSelectable=enabled
        let f=(fa ? NSFont(name:"Vazirmatn-Medium",size:19):nil) ?? NSFont.monospacedDigitSystemFont(ofSize:19,weight:.medium)
        if view.font != f{view.font=f}
        view.textColor=enabled ? .labelColor:.secondaryLabelColor
        let display=TimecodeMask.local(TimecodeMask.canonical(value),fa)
        if view.window?.firstResponder !== view || TimecodeMask.canonical(view.string) != TimecodeMask.canonical(value){
            if view.string != display{view.string=display;view.alignment = .center;view.baseWritingDirection = .leftToRight}
        }
        if view.window?.firstResponder !== view && view.selectedRange().length>0{
            view.setSelectedRange(NSRange(location:0,length:0))
        }
        view.needsLayout=true
    }
    final class Coordinator:NSObject,NSTextViewDelegate{
        var parent:MaskedTimeInput
        init(_ parent:MaskedTimeInput){self.parent=parent}
        func textDidChange(_ notification:Notification){
            guard let editor=notification.object as? NSTextView else{return}
            let raw=editor.string
            let pos=min(editor.selectedRange().location,(raw as NSString).length)
            let before=TimecodeMask.digits((raw as NSString).substring(to:pos)).count
            let formatted=TimecodeMask.local(TimecodeMask.grouped(raw),parent.fa)
            if formatted != raw{
                editor.string=formatted
                editor.alignment = .center;editor.baseWritingDirection = .leftToRight
                var offset=0;var seen=0
                for c in formatted{if seen>=before{break};offset+=1;if c.wholeNumberValue != nil{seen+=1}}
                editor.setSelectedRange(NSRange(location:min(offset,(formatted as NSString).length),length:0))
            }
            parent.value=TimecodeMask.canonical(raw)
        }
        func textDidEndEditing(_ notification:Notification){
            guard let view=notification.object as? NSTextView else{return}
            let canonical=TimecodeMask.canonical(view.string)
            parent.value=canonical;view.string=TimecodeMask.local(canonical,parent.fa);view.alignment = .center
        }
        func textView(_ textView:NSTextView,doCommandBy commandSelector:Selector)->Bool{
            switch commandSelector{
            case #selector(NSResponder.insertNewline(_:)):textView.window?.makeFirstResponder(nil);return true
            case #selector(NSResponder.insertTab(_:)):textView.window?.selectNextKeyView(textView);return true
            case #selector(NSResponder.insertBacktab(_:)):textView.window?.selectPreviousKeyView(textView);return true
            default:return false
            }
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
            MaskedTimeInput(value:$value,fa:fa).frame(maxWidth:.infinity).frame(height:38).padding(.horizontal,8)
                .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(Color.primary.opacity(0.12)))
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
struct ResourceProcess:Identifiable {
    let id:Int32
    let parent:Int32
    let name:String
    let cpu:Double
    let rss:Double
}
struct ResourceSnapshot {
    var systemCPU:Double?
    var processes:[ResourceProcess]=[]
    var processSampleOK=false
    var memoryUsed:Double?
    var memoryTotal=Double(ProcessInfo.processInfo.physicalMemory)
    var swapUsed:Double?
    var diskFree:Double?
    var thermal=ProcessInfo.ThermalState.nominal
    var lowPower=false
    var time=Date()
    var appCPU:Double?{processSampleOK ? processes.reduce(0){$0+$1.cpu}:nil}
    var appRAM:Double?{processSampleOK ? processes.reduce(0){$0+$1.rss}:nil}
}
final class ResourceMonitor:ObservableObject {
    @Published private(set) var current=ResourceSnapshot()
    @Published private(set) var history:[ResourceSnapshot]=[]
    private let queue=DispatchQueue(label:"local.whisper.resource-monitor",qos:.utility)
    private var timer:DispatchSourceTimer?
    private var previousCPU:[UInt32]?
    private var previousTime:Date?
    let cores=max(1,ProcessInfo.processInfo.activeProcessorCount)
    init(){
        let t=DispatchSource.makeTimerSource(queue:queue)
        t.schedule(deadline:.now(),repeating:.seconds(3),leeway:.milliseconds(500))
        t.setEventHandler{[weak self] in self?.sample()}
        timer=t;t.resume()
    }
    deinit{timer?.cancel()}
    static func command(_ executable:String,_ args:[String])->String?{
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:executable);p.arguments=args
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        p.standardOutput=pipe;p.standardError=FileHandle.nullDevice
        do{try p.run();let data=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
            return p.terminationStatus==0 ? String(data:data,encoding:.utf8):nil
        }catch{return nil}
    }
    static func parseProcesses(_ output:String,root:Int32)->[ResourceProcess]{
        let all:[ResourceProcess]=output.split(separator:"\n").compactMap{line in
            let a=line.split(maxSplits:4,whereSeparator:{$0.isWhitespace})
            guard a.count==5,let id=Int32(a[0]),let parent=Int32(a[1]),let cpu=Double(a[2]),let rss=Double(a[3]),cpu.isFinite,rss.isFinite,cpu>=0,rss>=0 else{return nil}
            let name=URL(fileURLWithPath:String(a[4])).lastPathComponent
            return ResourceProcess(id:id,parent:parent,name:name,cpu:cpu,rss:rss*1024)
        }
        var ids:Set<Int32>=[root]
        var changed=true
        while changed{
            changed=false
            for row in all where ids.contains(row.parent) && !ids.contains(row.id){
                ids.insert(row.id);changed=true
            }
        }
        return all.filter{ids.contains($0.id) && $0.name != "ps"}.sorted{$0.cpu>$1.cpu}
    }
    static func memory(_ text:String)->Double?{
        guard let first=text.split(separator:"\n").first,
            let page=first.split(whereSeparator:{!$0.isNumber}).compactMap({Double($0)}).first,page>0 else{return nil}
        var values:[String:Double]=[:]
        for line in text.split(separator:"\n").dropFirst(){
            let pair=line.split(separator:":",maxSplits:1)
            if pair.count==2,let n=Double(pair[1].trimmingCharacters(in:CharacterSet.whitespaces.union(CharacterSet(charactersIn:".")))){values[String(pair[0])]=n}
        }
        guard let wired=values["Pages wired down"],let anonymous=values["Anonymous pages"],let compressor=values["Pages occupied by compressor"] else{return nil}
        return max(0,(wired+anonymous+compressor-(values["Pages purgeable"] ?? 0))*page)
    }
    static func swap(_ raw:String)->Double?{
        guard let used=raw.range(of:"used =") else{return nil}
        let value=raw[used.upperBound...].trimmingCharacters(in:.whitespaces).split(separator:" ").first ?? ""
        guard let unit=value.last,let n=Double(value.dropLast()) else{return nil}
        switch unit{case "K":return n*1024;case "M":return n*1048576;case "G":return n*1073741824;default:return nil}
    }
    static func ticks()->[UInt32]?{
        var load=host_cpu_load_info()
        var count=mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size/MemoryLayout<integer_t>.size)
        let host=mach_host_self();defer{mach_port_deallocate(mach_task_self_,host)}
        let result=withUnsafeMutablePointer(to:&load){p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(count)){host_statistics(host,HOST_CPU_LOAD_INFO,$0,&count)}
        }
        guard result==KERN_SUCCESS else{return nil}
        return [load.cpu_ticks.0,load.cpu_ticks.1,load.cpu_ticks.2,load.cpu_ticks.3]
    }
    static func cpuPercent(_ old:[UInt32],_ new:[UInt32])->Double?{
        guard old.count==4,new.count==4 else{return nil}
        let deltas=zip(old,new).map{Double($1 &- $0)}
        let total=deltas.reduce(0,+)
        guard total>0 else{return nil}
        // Darwin CPU_STATE_IDLE is index 2.
        return 100*(1-deltas[2]/total)
    }
    private func sample(){
        var v=ResourceSnapshot()
        if let ticks=Self.ticks(){
            if let old=previousCPU{v.systemCPU=Self.cpuPercent(old,ticks)}
            previousCPU=ticks
        }
        if let list=Self.command("/bin/ps",["-axo","pid=,ppid=,%cpu=,rss=,comm="]){
            v.processes=Self.parseProcesses(list,root:ProcessInfo.processInfo.processIdentifier)
            v.processSampleOK=v.processes.contains{$0.id==ProcessInfo.processInfo.processIdentifier}
        }
        if let vm=Self.command("/usr/bin/vm_stat",[]){v.memoryUsed=Self.memory(vm).map{min(v.memoryTotal,$0)}}
        if let swap=Self.command("/usr/sbin/sysctl",["-n","vm.swapusage"]){v.swapUsed=Self.swap(swap)}
        v.diskFree=(try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Double.init)
        v.thermal=ProcessInfo.processInfo.thermalState
        v.lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled
        v.time=Date()
        DispatchQueue.main.async{[weak self] in
            guard let self=self else{return}
            self.current=v;self.history.append(v)
            if self.history.count>40{self.history.removeFirst(self.history.count-40)}
        }
    }
}

enum SegmentWritingDirection {
    static func isRTL(_ language:String,_ text:String)->Bool{
        let code=language.lowercased().split(separator:"-").first.map(String.init) ?? language
        if ["fa","ar","he","ur","ps","sd","yi","ug","dv","ku"].contains(code){return true}
        // Unknown/auto-detected or mixed transcripts: use the first strong letter.
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar){
            switch scalar.value{
            case 0x0590...0x08FF,0xFB1D...0xFDFF,0xFE70...0xFEFF:return true
            default:return false
            }
        }
        return false
    }
}
final class SegmentNativeTextView:NSTextView{
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        guard window != nil,!didRequestFocus else{return}
        didRequestFocus=true
        DispatchQueue.main.async{[weak self] in
            guard let self=self,let window=self.window,self.isEditable else{return}
            window.makeFirstResponder(self)
            self.setSelectedRange(NSRange(location:(self.string as NSString).length,length:0))
        }
    }
    private var didRequestFocus=false
}
struct SegmentNativeEditor:NSViewRepresentable{
    @Binding var value:String
    let rtl:Bool
    let title:String
    let onDeselect:()->Void
    var nativeFont:NSFont{rtl ? (NSFont(name:"Vazirmatn-Regular",size:15) ?? .systemFont(ofSize:15)):.systemFont(ofSize:15)}
    var paragraph:NSParagraphStyle{
        let p=NSMutableParagraphStyle()
        p.alignment=rtl ? .right:.left
        p.baseWritingDirection=rtl ? .rightToLeft:.leftToRight
        p.lineBreakMode = .byWordWrapping
        return p
    }
    var attributes:[NSAttributedString.Key:Any]{[.font:nativeFont,.foregroundColor:NSColor.labelColor,.paragraphStyle:paragraph]}
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->NSScrollView{
        let scroll=NSScrollView()
        scroll.drawsBackground=false;scroll.borderType = .noBorder
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.hasHorizontalScroller=false
        let text=SegmentNativeTextView(frame:NSRect(x:0,y:0,width:300,height:52))
        text.isRichText=false;text.importsGraphics=false;text.allowsUndo=true
        text.isEditable=true;text.isSelectable=true;text.drawsBackground=false
        text.isAutomaticQuoteSubstitutionEnabled=false;text.isAutomaticDashSubstitutionEnabled=false
        text.isAutomaticTextReplacementEnabled=false
        text.isVerticallyResizable=true;text.isHorizontallyResizable=false
        text.autoresizingMask=[.width]
        text.minSize=NSSize(width:0,height:52);text.maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        text.textContainerInset=NSSize(width:6,height:6)
        text.textContainer?.lineFragmentPadding=2
        text.textContainer?.widthTracksTextView=true
        text.textContainer?.heightTracksTextView=false
        text.textContainer?.containerSize=NSSize(width:300,height:CGFloat.greatestFiniteMagnitude)
        text.defaultParagraphStyle=paragraph
        text.textStorage?.setAttributedString(NSAttributedString(string:value,attributes:attributes))
        text.typingAttributes=attributes
        text.setAccessibilityLabel(title)
        text.delegate=context.coordinator
        scroll.documentView=text
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context){
        context.coordinator.parent=self
        guard let text=scroll.documentView as? SegmentNativeTextView else{return}
        // Do not reset the caret, selection, undo stack or marked IME text on
        // periodic playback redraws. Apply external edits only when necessary.
        if text.string != value && !text.hasMarkedText(){
            let selection=text.selectedRange()
            text.textStorage?.setAttributedString(NSAttributedString(string:value,attributes:attributes))
            let length=(value as NSString).length
            let location=min(selection.location,length)
            text.setSelectedRange(NSRange(location:location,length:min(selection.length,length-location)))
        }
        if text.defaultParagraphStyle?.baseWritingDirection != paragraph.baseWritingDirection || text.defaultParagraphStyle?.alignment != paragraph.alignment{
            text.defaultParagraphStyle=paragraph
            if !text.hasMarkedText(){
                text.textStorage?.addAttributes(attributes,range:NSRange(location:0,length:(text.string as NSString).length))
            }
        }
        text.typingAttributes=attributes
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:NSScrollView,context:Context)->CGSize?{
        guard let width=proposal.width,width.isFinite,width>0 else{return nil}
        let bounds=(value as NSString).boundingRect(with:NSSize(width:max(1,width-28),height:CGFloat.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attributes)
        return CGSize(width:width,height:max(54,min(210,ceil(bounds.height)+18)))
    }
    final class Coordinator:NSObject,NSTextViewDelegate{
        var parent:SegmentNativeEditor
        init(_ parent:SegmentNativeEditor){self.parent=parent}
        func textDidChange(_ notification:Notification){
            guard let text=notification.object as? NSTextView else{return}
            if parent.value != text.string{parent.value=text.string}
        }
        func textView(_ textView:NSTextView,doCommandBy commandSelector:Selector)->Bool{
            if commandSelector == #selector(NSResponder.cancelOperation(_:)){
                parent.onDeselect();return true
            }
            return false
        }
    }
}
struct StudioView:View {
    @StateObject private var monitor=ResourceMonitor()
    @ObservedObject var s:Studio
    @State private var hovering=false
    @Environment(\.colorScheme) var scheme
    var accent:Color{scheme == .dark ? Color(red:0.32,green:0.66,blue:0.95):Color(red:0.09,green:0.42,blue:0.75)}
    var base:Color{scheme == .dark ? Color(white:0.095):Color(white:0.95)}
    var surface:Color{scheme == .dark ? Color(white:0.145):Color.white}
    var raised:Color{scheme == .dark ? Color(white:0.19):Color(white:0.91)}
    var outline:Color{Color.primary.opacity(scheme == .dark ? 0.075:0.10)}
    var actionColor:Color{Color(red:0.16,green:0.45,blue:0.75)}
    @State private var continuous=false
    @State private var reviewFilter:ReviewFilter = .all
    @State private var jumpID:String?
    @State private var jumpToken=UUID()
    func jumpTo(_ id:String?){
        guard let id=id else{return}
        if s.editingID != nil && !s.finishEditing(){return}
        followLive=false;followPlayback=false;reviewFilter = .all;search="";continuous=false
        jumpID=id;jumpToken=UUID()
    }
    @State private var followPlayback=true
    @State private var hoveredSegment:String?
    @State private var outputExpanded=false
    @State private var advancedExpanded=false
    @State private var volumeOpen=false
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
    func deselectEditor(){
        guard s.editingID != nil else{return}
        if s.finishEditing(){NSApp.keyWindow?.makeFirstResponder(nil)}
    }
    @State private var followLive=true
    @State private var search=""
    private let pageContentWidth:CGFloat=1120
    private let pageInset:CGFloat=26
    @State private var sidebarWanted:CGFloat=188
    @State private var inspectorWanted:CGFloat=330
    @State private var sidebarDrag:CGFloat?
    @State private var inspectorDrag:CGFloat?

    var body:some View {
        GeometryReader{geo in
            let showInspector=s.inspectorVisible && (s.page ?? .transcript) == .transcript
            let w=WorkspaceWidths(total:geo.size.width,showSidebar:true,showInspector:showInspector,sidebarWanted:sidebarWanted,inspectorWanted:inspectorWanted)
            HStack(spacing:0){
                Group{
                    VStack(alignment:.leading,spacing:10){
                        sidebarRow(.transcript,t("استودیوی رونویسی","Studio"),"waveform")
                        sidebarRow(.models,t("مدل‌ها","Models"),"square.3.layers.3d")
                        sidebarRow(.settings,t("تنظیمات","Settings"),"gearshape")
                        sidebarRow(.about,t("درباره","About"),"info.circle")
                        Spacer()
                        if let release=s.updateRelease{
                            Button{s.page = .settings}label:{
                                HStack(spacing:7){
                                    Image(systemName:"arrow.down.circle.fill").foregroundStyle(accent)
                                    VStack(alignment:.leading,spacing:4){
                                        Text(t("نسخه جدید","Update available")).font(uiFont(11,.semibold))
                                        Text(localizedDigits(release.number)).font(uiFont(12)).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:0)
                                }.padding(10).frame(maxWidth:.infinity,alignment:.leading).background(raised,in:RoundedRectangle(cornerRadius:10)).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        monitorWidget
                    }.padding(12).frame(width:w.sidebar,height:geo.size.height)
                        .background(surface).clipped()
                    resizeDivider(isSidebar:true,actual:w.sidebar)
                }
                VStack(spacing:0){
                    Group{
                    switch s.page ?? .transcript{
                    case .transcript: workspace(w)
                    case .models: management
                    case .settings: preferences
                    case .about: aboutPage
                    case .monitor: monitoring
                    }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                .frame(width:w.detail,height:geo.size.height)
                .overlay(alignment:.top){
                    if let notice=s.visibleNotice{
                        noticeCard(notice)
                            .frame(maxWidth:min(420,max(240,w.detail-32)))
                            .padding(.top,58).padding(.horizontal,16)
                            .id(notice.id)
                    }
                }
                .clipped()
            }.frame(width:geo.size.width,height:geo.size.height,alignment:.leading)
                .clipped()
        }
        .background(base)
        .tint(accent)
        .font(uiFont(14))
        .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .environment(\.locale,Locale(identifier:s.fa ? "fa_IR":"en_US"))
        .frame(minWidth:780,minHeight:580)
    }

    func noticeCard(_ notice:StudioNotice)->some View{
        let color:Color=notice.kind == .error ? (scheme == .dark ? Color(red:1,green:0.46,blue:0.45):Color(red:0.73,green:0.15,blue:0.18)):notice.kind == .success ? (scheme == .dark ? Color(red:0.42,green:0.83,blue:0.53):Color(red:0.10,green:0.49,blue:0.24)):accent
        let symbol=notice.kind == .error ? "exclamationmark.triangle.fill":notice.kind == .success ? "checkmark.circle.fill":"info.circle.fill"
        return HStack(alignment:.top,spacing:12){
            Image(systemName:symbol).font(.system(size:20,weight:.medium)).foregroundStyle(color)
                .frame(width:38,height:38).background(color.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:6){
                Text(notice.title).font(uiFont(14,.semibold)).foregroundStyle(.primary)
                if !notice.message.isEmpty{
                    if notice.message.count<=160{
                        Text(notice.message).font(uiFont(12)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                    }else{
                        ScrollView{Text(notice.message).font(uiFont(12)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
                            .frame(height:100)
                    }
                }
                if notice.source == .save && notice.kind == .error{
                    Button(t("تلاش مجدد برای ذخیره","Retry saving")){s.retryProjectSave()}.buttonStyle(.bordered).controlSize(.small).font(uiFont(12,.medium))
                }else if notice.source == .transcription && notice.kind == .error && s.stem != nil{
                    Button(t("مشاهده گزارش","View log")){s.openResult("log")}.buttonStyle(.bordered).controlSize(.small).font(uiFont(12,.medium))
                }
                if s.notices.count>1{Text(localizedDigits(String(s.notices.count-1))+t(" پیام دیگر"," more messages")).font(uiFont(10)).foregroundStyle(.secondary)}
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button{s.dismissNotice(notice.id)}label:{Image(systemName:"xmark").font(.system(size:11,weight:.semibold)).frame(width:26,height:26).background(raised,in:RoundedRectangle(cornerRadius:7))}
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(t("بستن پیام","Dismiss notification"))
        }.padding(14).background(surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(color.opacity(0.30),lineWidth:1))
            .shadow(color:.black.opacity(scheme == .dark ? 0.35:0.12),radius:14,x:0,y:6)
    }
    var saveIndicator:some View{
        let status=s.projectSaveState
        let title=status == .failed ? t("ذخیره ناموفق","Save failed"):status == .dirty ? t("در انتظار ذخیره","Saving changes"):t("ذخیره شده","Saved")
        let symbol=status == .failed ? "exclamationmark.circle.fill":status == .dirty ? "clock":"checkmark.icloud"
        return Button{
            if status == .failed{s.showSaveError()}
            else if status == .dirty{s.retryProjectSave()}
            else{s.notify(.info,.save,title,s.lastSavedAt.map{$0.formatted(date:.omitted,time:.shortened)} ?? "")}
        }label:{Label(title,systemImage:symbol).font(uiFont(11,.medium)).lineLimit(1).foregroundStyle(status == .failed ? Color.red:Color.secondary)}
        .buttonStyle(.plain).help(title)
    }
    func resizeDivider(isSidebar:Bool,actual:CGFloat)->some View{
        Rectangle().fill(Color.clear)
            .overlay(Rectangle().fill(outline).frame(width:1))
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
        Button{s.page=page}label:{
            HStack(spacing:10){
                Image(systemName:icon).font(.system(size:16,weight:.medium)).frame(width:20)
                Text(title).font(uiFont(13,.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:0)
            }.foregroundStyle(s.page==page ? Color.white:Color.primary)
                .padding(.horizontal,11).padding(.vertical,12).contentShape(Rectangle())
                .background{if s.page==page{RoundedRectangle(cornerRadius:10).fill(actionColor)}}
        }.buttonStyle(.plain).accessibilityAddTraits(s.page==page ? .isSelected:[])
    }
    var primaryAction:some View{
        Group{
            if s.busy {
                Button(role:.destructive){s.stop()}label:{Label(t("توقف تبدیل","Stop transcription"),systemImage:"stop.fill").font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48).foregroundStyle(.white).background(Color(red:0.72,green:0.23,blue:0.25),in:RoundedRectangle(cornerRadius:11))}
                    .buttonStyle(.plain).disabled(s.state == .stopping).opacity(s.state == .stopping ? 0.5:1)
            }else if s.autoStarting{
                Button{s.pauseDownload()}label:{Label(t("توقف دانلود","Pause download"),systemImage:"pause.fill").font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48).foregroundStyle(.white).background(actionColor,in:RoundedRectangle(cornerRadius:11))}.buttonStyle(.plain)
            }else{
                Button{_=s.requestStart()}label:{
                    Label(s.canResume ? t("ادامه استخراج متن","Resume transcription"):s.selectedReady ? t("شروع تبدیل","Transcribe"):t("دانلود و تبدیل","Download & transcribe"),systemImage:s.canResume || s.selectedReady ? "play.fill":"arrow.down.circle")
                        .font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48)
                        .foregroundStyle(.white).background(actionColor,in:RoundedRectangle(cornerRadius:11))
                }.buttonStyle(.plain).disabled((!s.canResume && !s.canRequestStart) || s.dialogOpen).opacity(s.canResume || s.canRequestStart ? 1:0.45)
                .keyboardShortcut(.return,modifiers:[.command])
            }
        }
    }
    func workspace(_ w:WorkspaceWidths)->some View{
        HStack(spacing:0){
            VStack(spacing:14){
                HStack(alignment:.center,spacing:10){
                    VStack(alignment:.leading,spacing:4){
                        Text(s.audio?.deletingPathExtension().lastPathComponent ?? t("استودیوی رونویسی","Transcription studio")).font(uiFont(23,.semibold)).lineLimit(1)
                        HStack(spacing:8){
                            Text(t("رونویسی، ویرایش و خروجی","Transcribe, edit and export")).font(uiFont(12)).foregroundStyle(.secondary).lineLimit(1)
                            if s.projectSaveState != .none{Circle().fill(Color.secondary.opacity(0.5)).frame(width:3,height:3);saveIndicator}
                        }
                    }
                    Spacer(minLength:0)
                    Button{s.openProject()}label:{Image(systemName:"folder")}.buttonStyle(.bordered).help(t("باز کردن پروژه","Open project")).disabled(s.busy || s.autoStarting || s.dialogOpen)
                    Button{s.saveProjectManually()}label:{Image(systemName:"square.and.arrow.down")}.buttonStyle(.bordered).help(t("ذخیره پروژه","Save project")).disabled(s.audio==nil || s.dialogOpen)
                    Button{s.inspectorVisible.toggle()}label:{Image(systemName:s.fa ? "sidebar.left":"sidebar.right")}.buttonStyle(.bordered)
                        .help(t("نمایش تنظیمات پردازش","Toggle inspector"))
                }
                if !s.inspectorVisible{primaryAction}
                timeline(w.transcript)
                transcriptArea(w.transcript)
                playerBar
            }.padding(w.transcript<460 ? 10:18).frame(width:w.transcript).frame(maxHeight:.infinity).clipped()
            if s.inspectorVisible{
                resizeDivider(isSidebar:false,actual:w.inspector)
                inspector.frame(width:w.inspector).frame(maxHeight:.infinity).clipped()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(base).clipped()
    }

    var importSection:some View{
        VStack(alignment:.leading,spacing:12){
            Button{s.pickAudio()}label:{
                HStack(spacing:10){
                    Image(systemName:s.audio==nil ? "plus.circle.fill":"waveform").font(.system(size:24,weight:.medium)).foregroundStyle(.white).frame(width:46,height:46).background(actionColor,in:RoundedRectangle(cornerRadius:11))
                    VStack(alignment:.leading,spacing:4){
                        Text(s.audio?.lastPathComponent ?? t("انتخاب فایل صوتی","Choose media")).font(uiFont(13,.semibold)).lineLimit(2)
                        let bytes=s.audio.flatMap{try? $0.resourceValues(forKeys:[.fileSizeKey]).fileSize}.map{prettyBytes(Int64($0))}
                        Text(s.audio==nil ? "MP3 · M4A · WAV · MP4": [s.duration>0 ? localizedDigits(Studio.clock(s.duration)):"",bytes ?? ""].filter{!$0.isEmpty}.joined(separator:" · ")).font(uiFont(11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength:0)
                    if s.audio != nil{Image(systemName:"arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary)}
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(raised,in:RoundedRectangle(cornerRadius:12)).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(s.busy || s.autoStarting)
            .onDrop(of:[UTType.fileURL.identifier],isTargeted:$hovering){providers in
                guard !s.busy,!s.autoStarting,let provider=providers.first else{return false}
                _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}};return true
            }
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(hovering ? accent:outline,lineWidth:1))
            VStack(alignment:.leading,spacing:8){
                groupTitle(t("شروع از","Start at"),"clock")
                TimecodeField(value:$s.start,fa:s.fa,maximum:s.duration)
                    .disabled(s.busy || s.autoStarting || s.canResume)
                    .contextMenu{
                        Button(t("صفر کردن زمان شروع","Reset start time")){s.start="00:00:00"}
                            .disabled(s.busy || s.autoStarting || s.canResume || s.start=="00:00:00")
                    }
            }.padding(12).background(raised.opacity(0.5),in:RoundedRectangle(cornerRadius:11))
        }
    }
    func timeline(_ width:CGFloat)->some View{
        let fraction=max(0,min(1,s.autoStarting ? Double(s.partialBytes[s.model])/Double(s.sizes[s.model]):s.progress/100))
        let wide=width>=760
        return VStack(alignment:.leading,spacing:12){
            if wide{
                HStack(spacing:16){
                    VStack(alignment:.leading,spacing:8){
                        Label(s.names[s.model],systemImage:"square.3.layers.3d").font(uiFont(12,.medium)).lineLimit(1)
                        Label(s.effectiveLanguage,systemImage:"globe").font(uiFont(11)).foregroundStyle(.secondary).lineLimit(1)
                    }.padding(12).background(raised.opacity(0.65),in:RoundedRectangle(cornerRadius:11)).frame(minWidth:140)
                    Rectangle().fill(outline).frame(width:1,height:58)
                    timeMetrics(2).frame(maxWidth:.infinity)
                    Rectangle().fill(outline).frame(width:1,height:58)
                    progressBlock(fraction).frame(maxWidth:260)
                }
            }else{
                progressBlock(fraction)
                Label(s.effectiveLanguage+" · "+s.names[s.model],systemImage:"cpu").font(uiFont(11)).foregroundStyle(.secondary).lineLimit(1)
                timeMetrics(width<580 ? 2:4)
            }
            if s.state == .failed{Button{s.notify(.error,.transcription,t("پردازش ناموفق بود","Transcription failed"),s.error)}label:{Label(t("مشاهده جزئیات خطا","View error details"),systemImage:"exclamationmark.circle")}.buttonStyle(.borderless).font(uiFont(12,.medium)).foregroundStyle(.red)}
        }.padding(15).background(surface,in:RoundedRectangle(cornerRadius:15)).overlay(RoundedRectangle(cornerRadius:15).strokeBorder(outline))
    }
    func progressBlock(_ fraction:Double)->some View{
        HStack(spacing:12){
            VStack(alignment:.leading,spacing:8){
                Text(s.autoStarting ? t("در حال دریافت مدل","Downloading model"):s.stateTitle).font(uiFont(14,.semibold)).lineLimit(2)
                ProgressView(value:fraction).tint(accent)
            }.frame(maxWidth:.infinity,alignment:.leading)
            ZStack{
                Circle().stroke(raised,lineWidth:7)
                Circle().trim(from:0,to:fraction).stroke(accent,style:StrokeStyle(lineWidth:7,lineCap:.round)).rotationEffect(.degrees(-90))
                Text(localizedDigits(String(Int(fraction*100)))+"%").font(uiFont(15,.semibold)).monospacedDigit()
            }.frame(width:60,height:60).accessibilityLabel(t("پیشرفت پردازش","Transcription progress"))
        }
    }
    func timeMetrics(_ columns:Int)->some View{
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:10,alignment:.leading),count:columns),spacing:9){
            metric(t("پردازش‌شده","Processed"),Studio.clock(s.coveredAudio))
            metric(t("باقی‌مانده صوت","Remaining audio"),s.duration>0 ? Studio.clock(s.remainingAudio):"—")
            metric(t("زمان پردازش","Elapsed"),Studio.clock(s.elapsed))
            metric(t("برآورد پایان","ETA"),s.eta.map(Studio.clock) ?? "—")
        }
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
        return all.filter{seg in
            let excluded=s.excludedIDs.contains(seg.id)
            guard reviewFilter == .excluded ? excluded:!excluded else{return false}
            return (reviewFilter == .excluded || TranscriptReview.matches(reviewFilter,id:seg.id,edits:s.edits,approved:s.approvedIDs) || s.editingID==seg.id) && (search.isEmpty || s.segmentText(seg).localizedCaseInsensitiveContains(search) || s.editingID==seg.id)
        }
    }
    func transcriptArea(_ width:CGFloat)->some View{
        VStack(spacing:0){
            HStack(spacing:8){
                HStack(spacing:3){
                    modeButton(t("بخش‌بندی‌شده","Segments"),false,"list.bullet")
                    modeButton(t("متن یکپارچه","Continuous"),true,"doc.text")
                }.padding(3).background(surface,in:RoundedRectangle(cornerRadius:10))
                Spacer(minLength:2)
                Menu{
                    Picker(t("وضعیت بازبینی","Review status"),selection:$reviewFilter){
                        Text(t("همه قطعات","All segments")).tag(ReviewFilter.all)
                        Text(t("نیازمند بازبینی","Needs review")).tag(ReviewFilter.unreviewed)
                        Text(t("ویرایش‌شده","Edited")).tag(ReviewFilter.edited)
                        Text(t("تاییدشده","Approved")).tag(ReviewFilter.approved)
                        Text(t("حذف‌شده","Excluded")).tag(ReviewFilter.excluded)
                    }
                    Divider()
                    Toggle(t("دنبال کردن استخراج زنده","Follow transcription"),isOn:$followLive)
                    Toggle(t("دنبال کردن پخش صوت","Follow audio playback"),isOn:$followPlayback)
                }label:{Image(systemName:"line.3.horizontal.decrease")}.menuStyle(.borderlessButton).fixedSize()
                if !s.completed.isEmpty{
                    Menu{
                        Button(t("اولین رکورد","First segment")){jumpTo(s.includedSegments.first?.id)}.disabled(s.includedSegments.isEmpty)
                        Button(t("آخرین ویرایش","Last edited")){jumpTo(s.lastEditTarget)}.disabled(s.lastEditTarget==nil)
                        Button(t("آخرین تایید","Last approved")){jumpTo(s.lastApprovalTarget)}.disabled(s.lastApprovalTarget==nil)
                        Button(t("اولین بازبینی‌نشده","First unreviewed")){jumpTo(s.includedSegments.first(where:{!s.approvedIDs.contains($0.id)})?.id)}.disabled(!s.includedSegments.contains(where:{!s.approvedIDs.contains($0.id)}))
                        Button(t("آخرین رکورد","Last segment")){jumpTo(s.includedSegments.last?.id)}.disabled(s.includedSegments.isEmpty)
                    }label:{if width>=680{Label(t("پیمایش","Jump"),systemImage:"arrow.up.arrow.down")}else{Image(systemName:"arrow.up.arrow.down")}}.menuStyle(.borderlessButton).fixedSize().help(t("رفتن به رکورد","Jump to segment"))
                    Button{s.exportEdited(false)}label:{Image(systemName:"square.and.arrow.down")}.buttonStyle(.bordered)
                        .help(t("ذخیره متن یکپارچه","Save clean text"))
                }
                Menu{
                    Button(t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)")){s.exportEdited(false)}.disabled(s.completed.isEmpty)
                    Button(t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)")){s.exportEdited(true)}.disabled(s.completed.isEmpty)
                    Button(t("ذخیره متن با نام دیگر…","Save text as…")){s.exportEdited(false,saveAs:true)}.disabled(s.completed.isEmpty)
                    Button(t("ذخیره زیرنویس با نام دیگر…","Save subtitles as…")){s.exportEdited(true,saveAs:true)}.disabled(s.completed.isEmpty)
                    Divider()
                    Button(t("ذخیره پروژه","Save project")){s.saveProjectManually()}.disabled(s.audio==nil)
                    Button(t("ذخیره پروژه با نام دیگر…","Save project as…")){s.saveProjectManually(saveAs:true)}.disabled(s.audio==nil || s.busy)
                    Divider()
                    Button(t("کپی متن ویرایش‌شده","Copy edited text")){s.copyTranscript()}.disabled(s.completed.isEmpty)
                    Button(t("متن خام (TXT)","Raw transcript (TXT)")){s.openResult("txt")}.disabled(s.stem==nil)
                    Button(t("زیرنویس خام (SRT)","Raw subtitles (SRT)")){s.openResult("srt")}.disabled(s.stem==nil)
                    Button(t("باز کردن گزارش","Open log")){s.openResult("log")}.disabled(s.stem==nil)
                }label:{Label(t("خروجی","Export"),systemImage:"square.and.arrow.up")}
                .menuStyle(.borderlessButton).fixedSize()
            }.padding(.horizontal,18).padding(.top,13).padding(.bottom,9)
            if !continuous && (!s.completed.isEmpty || !s.provisional.isEmpty){
                HStack{
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("جستجو در متن","Search transcript"),text:$search).textFieldStyle(.plain)
                    if !search.isEmpty{Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.borderless)}
                }.padding(8).background(.quaternary,in:RoundedRectangle(cornerRadius:8)).padding(.horizontal,18).padding(.bottom,10)
            }
            if !s.completed.isEmpty{
                HStack(spacing:10){
                    Label(localizedDigits(String(s.approvedIDs.subtracting(s.excludedIDs).count))+" / "+localizedDigits(String(s.includedSegments.count))+" "+t("تاییدشده","approved"),systemImage:"checkmark.circle")
                        .foregroundStyle(s.approvedIDs.isEmpty ? Color.secondary:Color.green)
                    Label(localizedDigits(String(s.edits.keys.filter{!s.excludedIDs.contains($0)}.count))+" "+t("ویرایش‌شده","edited"),systemImage:"pencil").foregroundStyle(.secondary)
                    if !s.excludedIDs.isEmpty{
                        Button{reviewFilter = reviewFilter == .excluded ? .all:.excluded;continuous=false;search="";followLive=false;followPlayback=false}label:{
                            Label(localizedDigits(String(s.excludedIDs.count))+" "+t("حذف‌شده","excluded"),systemImage:"trash")
                        }.buttonStyle(.plain).foregroundStyle(reviewFilter == .excluded ? accent:Color.secondary).help(t("نمایش و بازگردانی قطعات حذف‌شده","Show and restore excluded segments"))
                    }
                    Spacer(minLength:0)
                    Button{followPlayback.toggle()}label:{Label(t("همگام با صوت","Sync audio"),systemImage:followPlayback ? "link.circle.fill":"link.circle")}
                        .buttonStyle(.plain).foregroundStyle(followPlayback ? accent:Color.secondary)
                        .help(t("پیمایش خودکار هنگام پخش","Auto-scroll during playback"))
                }.font(uiFont(11,.medium)).padding(.horizontal,18).padding(.bottom,9)
                if followPlayback && (s.playing || s.readingSegmentID != nil){ playbackCaption }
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
            }else if continuous{
                ScrollView{
                    Text(TranscriptExport.clean(s.includedSegments,s.edits))
                        .font(["fa","ar","he","ur","ps","sd","yi"].contains(s.detectedLanguage.isEmpty ? s.jobLanguage:s.detectedLanguage) ? .custom("Vazirmatn-Regular",size:16):.system(size:16)).lineSpacing(9).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(20)
                        .environment(\.layoutDirection,["fa","ar","he","ur","ps","sd","yi"].contains(s.detectedLanguage.isEmpty ? s.jobLanguage:s.detectedLanguage) ? .rightToLeft:.leftToRight)
                }.background(surface,in:RoundedRectangle(cornerRadius:13))
            }else{
                ScrollViewReader{proxy in
                    ScrollView{
                        LazyVStack(alignment:.leading,spacing:6){
                            if matchingSegments.isEmpty{
                                Text(t("رکوردی در این فیلتر نیست.","No segments match this filter.")).font(uiFont(13)).foregroundStyle(.secondary).padding(20)
                            }
                            ForEach(matchingSegments){seg in
                                segmentRow(seg,width:width-36)
                            }
                            Color.clear.frame(height:1).id("end")
                        }.padding(.vertical,6)
                    }.onAppear{if let id=jumpID{DispatchQueue.main.async{proxy.scrollTo(id,anchor:.center)}}}
                    .onChange(of:jumpToken){_,_ in if let id=jumpID{DispatchQueue.main.async{withAnimation(.easeInOut(duration:0.22)){proxy.scrollTo(id,anchor:.center)}}}}
                    .onChange(of:s.audio){_,_ in jumpID=nil}
                    .onChange(of:s.segmentCount){_,_ in if followLive && s.busy && !s.playing && reviewFilter == .all && search.isEmpty && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
                    .onChange(of:s.processed){_,_ in if followLive && s.busy && !s.playing && reviewFilter == .all && search.isEmpty && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
                    .onChange(of:s.readingSegmentID){_,id in
                        if followPlayback && search.isEmpty && reviewFilter == .all && s.editingID==nil,let id=id{proxy.scrollTo(id,anchor:.center)}
                    }
                    .onChange(of:s.playing){_,playing in
                        if playing && followPlayback && search.isEmpty && reviewFilter == .all && s.editingID==nil,let id=s.readingSegmentID{proxy.scrollTo(id,anchor:.center)}
                    }
                    .onChange(of:followPlayback){_,enabled in
                        if enabled && search.isEmpty && reviewFilter == .all && s.editingID==nil,let id=s.readingSegmentID{proxy.scrollTo(id,anchor:.center)}
                    }
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .onExitCommand{deselectEditor()}
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:nil){providers in
            guard !s.busy,!s.autoStarting,let provider=providers.first else{return false}
            _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}};return true
        }
    }
    var playbackCaption:some View{
        VStack(alignment:.leading,spacing:7){
            HStack{
                Label(t("متن همگام با پخش","Playback transcript"),systemImage:"waveform").font(uiFont(11,.medium)).foregroundStyle(accent)
                Spacer()
                Text(localizedDigits(Studio.clock(s.playbackTime))).font(uiFont(11).monospacedDigit()).foregroundStyle(.secondary)
            }
            if let seg=s.readingSegment{
                Text(s.segmentText(seg)).font(["fa","ar","he","ur","ps","sd","yi"].contains(seg.language) ? .custom("Vazirmatn-Regular",size:16):.system(size:16))
                    .lineSpacing(5).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    .environment(\.layoutDirection,["fa","ar","he","ur","ps","sd","yi"].contains(seg.language) ? .rightToLeft:.leftToRight)
            }else{
                Text(t("در این بازه متن ثبت‌شده‌ای وجود ندارد.","No committed transcript at this position.")).font(uiFont(12)).foregroundStyle(.secondary)
            }
        }.padding(12).background(accent.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(accent.opacity(0.25)))
            .padding(.horizontal,8).padding(.bottom,8)
    }
    func modeButton(_ title:String,_ value:Bool,_ symbol:String)->some View{
        Button{if value && s.editingID != nil && !s.finishEditing(){return};continuous=value}label:{
            Label(title,systemImage:symbol).font(uiFont(12,.medium)).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,9).padding(.vertical,7)
                .foregroundStyle(continuous==value ? Color.white:Color.secondary)
                .background{if continuous==value{RoundedRectangle(cornerRadius:8).fill(actionColor)}}
        }.buttonStyle(.plain).accessibilityAddTraits(continuous==value ? .isSelected:[])
    }
    func segmentRow(_ seg:LiveSegment,width:CGFloat)->some View{
        let pending=s.provisional.contains(where:{$0.id==seg.id})
        let active=s.activeSegmentID==seg.id && s.playing
        let current=s.readingSegmentID==seg.id && s.playing
        let approved=s.approvedIDs.contains(seg.id)
        let editing=s.editingID==seg.id && !pending
        let excluded=s.excludedIDs.contains(seg.id)
        return Group{
            if width>=680{
                HStack(alignment:.center,spacing:12){
                    segmentActions(seg,pending:pending,editing:editing)
                    segmentTextView(seg,pending:pending,editing:editing).frame(maxWidth:.infinity,alignment:.leading)
                    segmentTime(seg).frame(width:126)
                    segmentPlay(seg,active:active)
                }
            }else{
                VStack(alignment:.leading,spacing:9){
                    HStack(spacing:8){
                        segmentPlay(seg,active:active)
                        segmentTime(seg)
                        Spacer(minLength:2)
                        segmentActions(seg,pending:pending,editing:editing)
                    }
                    segmentTextView(seg,pending:pending,editing:editing)
                }
            }
        }.padding(12).opacity(excluded ? 0.72:1)
            .background(active || current || editing ? accent.opacity(0.15):approved ? Color.green.opacity(0.045):hoveredSegment==seg.id ? raised:surface,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(active || current || editing ? accent.opacity(0.9):approved ? Color.green.opacity(0.45):s.edits[seg.id] != nil ? Color.orange.opacity(0.40):outline,lineWidth:1))
            .onHover{hoveredSegment=$0 ? seg.id:nil}
            .id(seg.id)
    }
    func segmentPlay(_ seg:LiveSegment,active:Bool)->some View{
        Button{s.playSegment(seg)}label:{
            Image(systemName:active ? "pause.fill":"play.fill").font(.system(size:13,weight:.semibold)).frame(width:34,height:34).foregroundStyle(.white).background(active ? accent:raised,in:Circle())
        }.buttonStyle(.plain).help(t("پخش همین بخش","Play this segment"))
    }
    func segmentTime(_ seg:LiveSegment)->some View{
        VStack(alignment:.leading,spacing:3){
            Text(localizedDigits(TranscriptExport.stamp(seg.start).replacingOccurrences(of:",",with:".")))
            Text(localizedDigits(TranscriptExport.stamp(seg.end).replacingOccurrences(of:",",with:".")))
        }.font(uiFont(11,.medium).monospacedDigit()).foregroundStyle(.secondary)
        .environment(\.layoutDirection,.leftToRight).lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityLabel(t("شروع و پایان قطعه","Segment start and end"))
    }
    func segmentActions(_ seg:LiveSegment,pending:Bool,editing:Bool)->some View{
        HStack(spacing:6){
            if pending{Text(t("موقت","Live draft")).font(uiFont(10)).foregroundStyle(.secondary)}
            else if s.excludedIDs.contains(seg.id){
                Button{s.toggleExclusion(seg)}label:{Image(systemName:"arrow.uturn.backward").frame(width:27,height:27).background(raised,in:RoundedRectangle(cornerRadius:7))}.buttonStyle(.plain).help(t("بازگرداندن قطعه","Restore excluded segment"))
            }else{
                Button{s.toggleApproval(seg)}label:{
                    Image(systemName:s.approvedIDs.contains(seg.id) ? "checkmark.seal.fill":"checkmark.seal").frame(width:27,height:27)
                        .foregroundStyle(s.approvedIDs.contains(seg.id) ? Color.green:Color.secondary).background(raised,in:RoundedRectangle(cornerRadius:7))
                }.buttonStyle(.plain).disabled(editing).help(s.approvedIDs.contains(seg.id) ? t("لغو تایید","Undo approval"):t("تایید متن","Approve text"))
                Button{
                    if editing{deselectEditor()}
                    else{
                        if s.editingID != nil && !s.finishEditing(){return}
                        s.editingID=seg.id;followLive=false
                        if s.activeSegmentID != seg.id || !s.playing{s.playSegment(seg)}
                    }
                }label:{Image(systemName:editing ? "checkmark":"pencil").frame(width:27,height:27).background(editing ? accent.opacity(0.6):raised,in:RoundedRectangle(cornerRadius:7))}
                .buttonStyle(.plain).help(editing ? t("پایان ویرایش","Finish editing"):t("ویرایش متن","Edit text"))
                if editing{
                    Button{deselectEditor()}label:{Image(systemName:"xmark").frame(width:27,height:27).foregroundStyle(Color.secondary).background(raised,in:RoundedRectangle(cornerRadius:7))}
                        .buttonStyle(.plain).help(t("خروج از انتخاب و حفظ تغییرات (Esc)","Deselect and keep changes (Esc)"))
                        .accessibilityLabel(t("خروج از انتخاب","Deselect segment"))
                }
                Button{s.toggleExclusion(seg)}label:{Image(systemName:"trash").frame(width:27,height:27).foregroundStyle(Color.red.opacity(0.85)).background(raised,in:RoundedRectangle(cornerRadius:7))}
                    .buttonStyle(.plain).help(t("حذف از متن نهایی (قابل بازگردانی)","Exclude from transcript (reversible)"))
                if s.edits[seg.id] != nil{
                    Button{s.edit(seg,seg.text)}label:{Image(systemName:"arrow.uturn.backward").frame(width:27,height:27).background(raised,in:RoundedRectangle(cornerRadius:7))}
                        .buttonStyle(.plain).help(t("بازگرداندن متن خام","Restore original text"))
                }
            }
        }
    }
    func segmentTextView(_ seg:LiveSegment,pending:Bool,editing:Bool)->some View{
        let rtl=SegmentWritingDirection.isRTL(seg.language,s.segmentText(seg))
        let font:Font=rtl ? .custom("Vazirmatn-Regular",size:15):.system(size:15)
        return VStack(alignment:.leading,spacing:6){
            if !pending{
                HStack(spacing:8){
                    if s.excludedIDs.contains(seg.id){Label(t("حذف‌شده از خروجی","Excluded from export"),systemImage:"trash").foregroundStyle(Color.red)}
                    else if s.approvedIDs.contains(seg.id){Label(t("تاییدشده","Approved"),systemImage:"checkmark.seal.fill").foregroundStyle(Color.green)}
                    if s.edits[seg.id] != nil{Label(t("ویرایش‌شده","Edited"),systemImage:"pencil").foregroundStyle(Color.orange)}
                    if !s.approvedIDs.contains(seg.id) && s.edits[seg.id]==nil{Text(t("بازبینی نشده","Unreviewed")).foregroundStyle(.secondary)}
                }.font(uiFont(10)).lineLimit(1)
            }
            if editing{
                SegmentNativeEditor(value:Binding(get:{s.segmentText(seg)},set:{s.edit(seg,$0)}),rtl:rtl,title:t("متن بخش","Segment text"),onDeselect:deselectEditor)
                    .frame(maxWidth:.infinity)
                    .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(accent.opacity(0.65),lineWidth:1))
                    .environment(\.layoutDirection,.leftToRight)
                HStack(spacing:8){
                    Button{s.skipSegment(seg,-3)}label:{Label(localizedDigits("3"),systemImage:"arrow.counterclockwise")}.help(t("۳ ثانیه عقب در همین قطعه","Back 3 seconds within segment"))
                    Button{s.playSegment(seg)}label:{Image(systemName:s.activeSegmentID==seg.id && s.playing ? "pause.fill":"play.fill")}.help(t("پخش / مکث قطعه","Play / pause segment"))
                    Button{s.skipSegment(seg,3)}label:{Label(localizedDigits("3"),systemImage:"arrow.clockwise")}.help(t("۳ ثانیه جلو در همین قطعه","Forward 3 seconds within segment"))
                    Image(systemName:"repeat").foregroundStyle(accent)
                    Text(t("تکرار تا پایان ویرایش","Loop while editing")).font(uiFont(10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
                    Spacer(minLength:0)
                }.buttonStyle(.bordered).controlSize(.small)
            }else{
                Button{s.playSegment(seg)}label:{
                    Text(s.segmentText(seg).isEmpty ? t("متن حذف شده","Text removed"):s.segmentText(seg))
                        .font(font).lineSpacing(6)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(pending ? 0.75:1)
                    .help(t("برای شنیدن این قسمت روی متن کلیک کنید","Click text to listen to this segment"))
            }
        }
    }

    var playerBar:some View{
        VStack(spacing:7){
            HStack(spacing:12){
                Menu{
                    ForEach([Float(0.5),0.75,1,1.25,1.5,2],id:\.self){rate in
                        Button{ s.changeSpeed(rate) }label:{if s.playbackSpeed==rate{Label(String(format:"%.2g×",rate),systemImage:"checkmark")}else{Text(String(format:"%.2g×",rate))}}
                    }
                }label:{Text(String(format:"%.2g×",s.playbackSpeed)).font(.system(size:12,weight:.medium))}.fixedSize()
                Button{s.seek(max(0,s.playbackTime-10))}label:{Image(systemName:"gobackward.10").font(.system(size:17))}.buttonStyle(.plain)
                Button{s.togglePlayback()}label:{
                    Image(systemName:s.playing ? "pause.fill":"play.fill").font(.system(size:18,weight:.semibold)).foregroundStyle(.white).frame(width:44,height:44).background(actionColor,in:Circle())
                }.buttonStyle(.plain).accessibilityLabel(s.playing ? t("توقف پخش","Pause playback"):t("پخش","Play"))
                Button{s.seek(s.playbackTime+10)}label:{Image(systemName:"goforward.10").font(.system(size:17))}.buttonStyle(.plain)
                if !s.waveform.isEmpty{
                    GeometryReader{geo in
                        let progress=s.duration>0 ? max(0,min(1,s.playbackTime/s.duration)):0
                        Canvas{ctx,size in
                            let step=size.width/CGFloat(max(1,s.waveform.count))
                            for (i,v) in s.waveform.enumerated(){
                                let h=max(2,CGFloat(v)*size.height*0.88)
                                let rect=CGRect(x:CGFloat(i)*step,y:(size.height-h)/2,width:max(1,step*0.55),height:h)
                                ctx.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(Double(i)/Double(s.waveform.count)<=progress ? accent:Color.secondary.opacity(0.55)))
                            }
                            let x=size.width*progress
                            ctx.fill(Path(ellipseIn:CGRect(x:x-4,y:size.height/2-4,width:8,height:8)),with:.color(.white))
                        }
                        .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{value in
                            s.seek(max(0,min(1,value.location.x/max(1,geo.size.width)))*s.duration)
                        })
                        .accessibilityLabel(t("موج صوت و موقعیت پخش","Audio waveform and playback position"))
                    }.frame(height:38)
                }else{
                    Slider(value:Binding(get:{min(s.playbackTime,max(1,s.duration))},set:{s.seek($0)}),in:0...max(1,s.duration)).accessibilityLabel(t("موقعیت پخش","Playback position"))
                }
                Button{volumeOpen.toggle()}label:{Image(systemName:s.volume==0 ? "speaker.slash":"speaker.wave.2").font(.system(size:15))}
                    .buttonStyle(.bordered).help(t("بلندی صدا","Volume"))
                    .popover(isPresented:$volumeOpen){
                        HStack{
                            Button{s.changeVolume(0)}label:{Image(systemName:"speaker.slash")}.buttonStyle(.plain)
                            Slider(value:Binding(get:{Double(s.volume)},set:{s.changeVolume(Float($0))}),in:0...1)
                            Button{s.changeVolume(1)}label:{Image(systemName:"speaker.wave.3")}.buttonStyle(.plain)
                        }.padding(16).frame(width:215)
                    }
            }
            HStack{
                Text(localizedDigits(Studio.clock(s.playbackTime)))
                Spacer()
                if s.waveformLoading{Text(t("در حال ساخت موج صوت","Preparing waveform")).foregroundStyle(.secondary)}
                Spacer()
                Text(localizedDigits(Studio.clock(s.duration))).foregroundStyle(.secondary)
            }.font(uiFont(11).monospacedDigit())
        }.padding(13).background(surface,in:RoundedRectangle(cornerRadius:15)).overlay(RoundedRectangle(cornerRadius:15).strokeBorder(outline))
        .disabled(s.audio==nil || s.duration<=0).environment(\.layoutDirection,.leftToRight)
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
    func inspectorAction(_ title:String,_ symbol:String,enabled:Bool=true,action:@escaping()->Void)->some View{
        Button(action:action){
            HStack(spacing:9){
                Image(systemName:symbol).frame(width:20).foregroundStyle(.secondary)
                Text(title).font(uiFont(12,.medium))
                Spacer()
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                .background(surface,in:RoundedRectangle(cornerRadius:8))
        }.buttonStyle(.plain).disabled(!enabled || s.dialogOpen)
    }
    func expandableCard<Content:View>(_ title:String,_ symbol:String,_ subtitle:String,expanded:Binding<Bool>,@ViewBuilder content:()->Content)->some View{
        VStack(alignment:.leading,spacing:0){
            Button{withAnimation(.easeInOut(duration:0.16)){expanded.wrappedValue.toggle()}}label:{
                HStack(spacing:10){
                    Image(systemName:symbol).font(.system(size:15)).foregroundStyle(.secondary).frame(width:22)
                    VStack(alignment:.leading,spacing:4){
                        Text(title).font(uiFont(13,.medium))
                        Text(subtitle).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded.wrappedValue ? t("باز","Expanded"):t("بسته","Collapsed"))
            if expanded.wrappedValue{
                VStack(alignment:.leading,spacing:8){content()}.padding(.horizontal,10).padding(.bottom,10)
            }
        }.background(raised,in:RoundedRectangle(cornerRadius:11))
    }
    var inspector:some View{
        VStack(spacing:14){
            HStack{
                Text(t("تنظیمات پردازش","Transcription settings")).font(uiFont(16,.semibold))
                Spacer()
                Image(systemName:"slider.horizontal.3").foregroundStyle(.secondary)
            }
            ScrollView{
                VStack(alignment:.leading,spacing:12){
                    importSection
                    speechChoice()
                    modelChoice()
                    Label(s.selectedReady ? t("مدل آماده پردازش است","Model ready"):t("مدل نیاز به دانلود دارد","Model download required"),systemImage:s.selectedReady ? "checkmark.circle.fill":"arrow.down.circle")
                        .font(uiFont(11)).foregroundStyle(s.selectedReady ? Color.green:Color.orange)
                    Button{s.page = .models}label:{Label(t("مدیریت مدل‌ها","Manage models"),systemImage:"arrow.up.right")}.buttonStyle(.plain).foregroundStyle(accent).font(uiFont(12))
                    expandableCard(t("خروجی","Output"),"doc.text","TXT · SRT · LOG",expanded:$outputExpanded){
                        Text(s.displayOutputPath).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).environment(\.layoutDirection,.leftToRight)
                        inspectorAction(t("تغییر پوشه خروجی","Change output folder"),"folder",enabled:!s.busy && !s.autoStarting){s.pickDestination()}
                        inspectorAction(t("نمایش در Finder","Show in Finder"),"arrow.up.right.square"){s.openFolder()}
                    }
                    expandableCard(t("تنظیمات پیشرفته","Advanced settings"),"gearshape",t("فایل‌ها و پروژه‌ها","Files and projects"),expanded:$advancedExpanded){
                        inspectorAction(t("باز کردن فایل صوتی","Open media"),"waveform",enabled:!s.busy && !s.autoStarting){s.pickAudio()}
                        inspectorAction(t("باز کردن پروژه","Open project"),"folder",enabled:!s.busy && !s.autoStarting){s.openProject()}
                        inspectorAction(t("ذخیره پروژه","Save project"),"square.and.arrow.down",enabled:s.audio != nil){s.saveProjectManually()}
                    }
                    if s.canResume{
                        VStack(alignment:.leading,spacing:6){
                            Label(t("ادامه پروژه","Resume project"),systemImage:"clock.arrow.circlepath").font(uiFont(12,.medium))
                            Text(t("آخرین نقطه ذخیره‌شده: ","Saved checkpoint: ")+localizedDigits(Studio.clock(s.checkpoint))).font(uiFont(12)).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(raised,in:RoundedRectangle(cornerRadius:10))
                    }
                    if !s.dependenciesReady || !s.volumeReady{
                        Label(t("موتور داخلی برنامه یا پوشه مدل در دسترس نیست.","Bundled runtime or model folder unavailable."),systemImage:"exclamationmark.triangle").font(uiFont(11)).foregroundStyle(.orange)
                        Link(t("راهنمای نصب","Installation guide"),destination:Studio.repository)
                    }
                    if s.autoStarting{Button(t("نمایش دانلود","Show download")){s.page = .models}}
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            primaryAction
            Button{s.restartFromBeginning()}label:{
                Label(t("شروع از ابتدا","Start from beginning"),systemImage:"arrow.counterclockwise").font(uiFont(13,.medium))
                    .frame(maxWidth:.infinity).padding(.vertical,11).background(raised,in:RoundedRectangle(cornerRadius:10))
            }.buttonStyle(.plain).disabled(s.busy || s.autoStarting || s.audio==nil)
        }.padding(16).background(surface,in:RoundedRectangle(cornerRadius:17)).overlay(RoundedRectangle(cornerRadius:17).strokeBorder(outline))
        .padding(.vertical,18).padding(.trailing,10)
    }

    func percent(_ value:Double?)->String{
        guard let value=value,value.isFinite else{return "—"}
        return localizedDigits(String(format:"%.1f",value))+"%"
    }
    func memoryLabel(_ value:Double?)->String{
        guard let value=value,value.isFinite,value>=0 else{return "—"}
        return prettyBytes(Int64(value))
    }
    func thermalLabel(_ state:ProcessInfo.ThermalState)->String{
        switch state{
        case .nominal:return t("عادی","Normal")
        case .fair:return t("گرم","Fair")
        case .serious:return t("فشار حرارتی بالا","Serious")
        case .critical:return t("بحرانی","Critical")
        @unknown default:return t("نامشخص","Unknown")
        }
    }
    var thermalColor:Color{
        switch monitor.current.thermal{
        case .nominal:return .secondary
        case .fair:return .orange
        case .serious,.critical:return .red
        @unknown default:return .secondary
        }
    }
    var monitorWidget:some View{
        Button{s.page = .monitor}label:{
            VStack(alignment:.leading,spacing:9){
                HStack(spacing:5){
                    Image(systemName:"chart.line.uptrend.xyaxis").font(.system(size:12))
                    Text(t("مانیتورینگ","Monitoring")).font(uiFont(11,.semibold)).lineLimit(1)
                    Spacer(minLength:0)
                    Image(systemName:"chevron.forward").font(.system(size:9,weight:.semibold))
                }.foregroundStyle(s.page == .monitor ? accent:Color.primary)
                HStack{
                    Text("CPU").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
                    Spacer(minLength:3)
                    Text(percent(monitor.current.appCPU.map{$0/Double(monitor.cores)})).font(uiFont(12,.medium)).monospacedDigit()
                }
                monitorSparkline(monitor.history.map{$0.appCPU.map{$0/Double(monitor.cores)}},height:25,color:accent)
                HStack{
                    Text("RAM").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
                    Spacer(minLength:3)
                    Text(memoryLabel(monitor.current.appRAM)).font(uiFont(11,.medium)).lineLimit(1).minimumScaleFactor(0.75)
                }
                HStack(spacing:4){
                    Image(systemName:"thermometer.medium").foregroundStyle(thermalColor)
                    Text(thermalLabel(monitor.current.thermal)).font(uiFont(10)).foregroundStyle(thermalColor).lineLimit(1)
                }
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                .background(raised,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(s.page == .monitor ? accent.opacity(0.6):outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(t("مشاهده مصرف سخت‌افزاری برنامه","Open hardware monitoring"))
        .accessibilityLabel(t("مانیتورینگ سخت‌افزاری برنامه","App hardware monitoring"))
    }
    func monitorSparkline(_ values:[Double?],height:CGFloat,color:Color)->some View{
        Canvas{ctx,size in
            var grid=Path()
            for fraction in [0.0,0.5,1.0]{
                let y=CGFloat(fraction)*size.height
                grid.move(to:CGPoint(x:0,y:y));grid.addLine(to:CGPoint(x:size.width,y:y))
            }
            ctx.stroke(grid,with:.color(Color.secondary.opacity(0.14)),lineWidth:1)
            var path=Path(),started=false
            for (i,item) in values.enumerated(){
                guard let v=item,v.isFinite else{started=false;continue}
                let x=size.width*CGFloat(i)/CGFloat(max(1,values.count-1))
                let y=size.height*(1-CGFloat(max(0,min(100,v)))/100)
                if started{path.addLine(to:CGPoint(x:x,y:y))}else{path.move(to:CGPoint(x:x,y:y));started=true}
            }
            ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
        }.frame(height:height).environment(\.layoutDirection,.leftToRight)
        .accessibilityHidden(true)
    }
    func monitorCard(_ title:String,_ value:String,_ note:String,_ symbol:String,series:[Double?]=[])->some View{
        VStack(alignment:.leading,spacing:12){
            Label(title,systemImage:symbol).font(uiFont(13,.medium)).foregroundStyle(.secondary)
            Text(value).font(uiFont(28,.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !series.isEmpty{monitorSparkline(series,height:40,color:accent)}
        }.padding(17).frame(maxWidth:.infinity,minHeight:190,maxHeight:190,alignment:.topLeading)
            .background(surface,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(outline))
    }
    var monitoring:some View{
        let v=monitor.current
        let appSeries=monitor.history.map{$0.appCPU.map{$0/Double(monitor.cores)}}
        let sysSeries=monitor.history.map{$0.systemCPU}
        let ramSeries=monitor.history.map{snapshot in snapshot.memoryUsed.map{100*$0/max(1,snapshot.memoryTotal)}}
        return ScrollView{
            VStack(alignment:.leading,spacing:22){
                pageHeader(t("مانیتورینگ سیستم","System monitoring"),t("نمای زنده مصرف منابع مک و Whisper Local","Live resource usage of your Mac and Whisper Local"),"chart.line.uptrend.xyaxis")
                HStack{
                    Label(s.busy ? t("در حال رونویسی","Transcribing"):s.downloadBusy ? t("در حال دانلود مدل","Downloading model"):t("آماده‌به‌کار","Idle"),systemImage:"waveform").font(uiFont(13,.medium))
                    Spacer()
                    Text(t("به‌روزرسانی هر ۳ ثانیه","Updates every 3 seconds")).font(uiFont(11)).foregroundStyle(.secondary)
                    if !monitor.history.isEmpty{Circle().fill(accent).frame(width:7,height:7)}
                }.padding(13).background(surface,in:RoundedRectangle(cornerRadius:10))
                groupTitle(t("مصرف Whisper Local","Whisper Local usage"),"waveform")
                LazyVGrid(columns:[GridItem(.adaptive(minimum:220),spacing:12)],spacing:12){
                    monitorCard(t("CPU برنامه","App CPU"),percent(v.appCPU.map{$0/Double(monitor.cores)}),t("از ظرفیت کل پردازنده؛ مجموع هسته‌ها: ","Total CPU capacity; per-core sum: ")+percent(v.appCPU),"cpu",series:appSeries)
                    monitorCard(t("حافظه برنامه","App memory"),memoryLabel(v.appRAM),t("مجموع RSS برنامه و پردازش‌های فرزند؛ ممکن است حافظه مشترک دوباره شمرده شود.","Sum of app and child RSS; shared memory may be counted more than once."),"memorychip")
                    monitorCard(t("پردازش‌های فعال","Active processes"),v.processSampleOK ? localizedDigits(String(v.processes.count)):"—",t("رابط برنامه، موتور Whisper و ابزارهای وابسته","Interface, Whisper engine and helper processes"),"square.stack.3d.up")
                }
                groupTitle(t("مصرف کل سیستم","Mac system usage"),"desktopcomputer")
                LazyVGrid(columns:[GridItem(.adaptive(minimum:220),spacing:12)],spacing:12){
                    monitorCard(t("CPU سیستم","System CPU"),percent(v.systemCPU),localizedDigits(String(monitor.cores))+t(" هسته منطقی فعال"," active logical cores"),"cpu",series:sysSeries)
                    monitorCard(t("حافظه سیستم","System memory"),memoryLabel(v.memoryUsed),t("برآورد حافظه مصرفی از ","Estimated used out of ")+memoryLabel(v.memoryTotal),"memorychip",series:ramSeries)
                    monitorCard("Swap",memoryLabel(v.swapUsed),t("حافظه مجازی استفاده‌شده در کل سیستم","System-wide virtual memory in use"),"arrow.left.arrow.right")
                    monitorCard(t("فضای آزاد دیسک","Disk free"),memoryLabel(v.diskFree),t("فضای قابل دسترس در دیسک خانگی مک","Available capacity on Mac home volume"),"internaldrive")
                    monitorCard(t("وضعیت حرارتی","Thermal state"),monitor.history.isEmpty ? "—":thermalLabel(v.thermal),t("وضعیت فشار حرارتی گزارش‌شده توسط macOS؛ نه دمای سنسور","macOS thermal pressure, not a sensor temperature"),"thermometer.medium")
                    monitorCard(t("حالت کم‌مصرف","Low Power Mode"),monitor.history.isEmpty ? "—":v.lowPower ? t("فعال","On"):t("غیرفعال","Off"),t("تنظیم انرژی سیستم","System energy setting"),"battery.75")
                }
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("جزئیات پردازش‌های برنامه","App process details"),"list.bullet.rectangle")
                        HStack{
                            Text(t("پردازش","Process")).frame(maxWidth:.infinity,alignment:.leading)
                            Text("PID").frame(width:65,alignment:.trailing)
                            Text("CPU").frame(width:75,alignment:.trailing)
                            Text("RSS").frame(width:95,alignment:.trailing)
                        }.font(uiFont(11,.medium)).foregroundStyle(.secondary)
                        Divider()
                        if v.processes.isEmpty{Text(t("در انتظار نمونه معتبر","Waiting for a valid sample")).font(uiFont(12)).foregroundStyle(.secondary)}
                        ForEach(v.processes){row in
                            HStack{
                                Text(row.name).font(.system(size:12,weight:.medium)).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                                Text(localizedDigits(String(row.id))).frame(width:65,alignment:.trailing)
                                Text(percent(row.cpu)).frame(width:75,alignment:.trailing)
                                Text(memoryLabel(row.rss)).frame(width:95,alignment:.trailing)
                            }.font(uiFont(12)).monospacedDigit()
                            Divider()
                        }
                        Text(t("در این جدول ۱۰۰٪ CPU معادل یک هسته است و مجموع می‌تواند بیشتر از ۱۰۰٪ باشد. درصد کارت برنامه نسبت به ظرفیت همه هسته‌ها محاسبه می‌شود.","In this table 100% CPU equals one core. The app card normalizes the total to all active cores.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:9){
                        groupTitle(t("شتاب‌دهی و انرژی","Acceleration & energy"),"bolt")
                        Label("Apple Silicon · Metal",systemImage:"cpu").font(uiFont(13,.medium))
                        Text(t("موتور برای Metal پیکربندی شده است؛ این نشان‌دهنده اندازه‌گیری درصد GPU نیست. توان مصرفی بر حسب وات، درصد GPU و دمای دقیق تراشه در این نسخه اندازه‌گیری نمی‌شوند.","The engine is configured for Metal; this is not a GPU utilization measurement. Power in watts, GPU utilization and exact chip temperature are not measured in this version.")).font(uiFont(12)).foregroundStyle(.secondary)
                        Text(t("نمودارها ۴۰ نمونه اخیر را نشان می‌دهند. پایش روی مک و بدون ارسال اطلاعات به سرور انجام می‌شود.","Charts show the latest 40 samples. Monitoring stays on this Mac; no telemetry is sent.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                }
            }.padding(pageInset).frame(maxWidth:pageContentWidth,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(base)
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
                if s.downloadState=="ERROR"{Button{s.notify(.error,.download,t("دریافت مدل ناموفق بود","Model download failed"),s.downloadError)}label:{Label(t("مشاهده جزئیات خطا","View error details"),systemImage:"exclamationmark.circle")}.buttonStyle(.borderless).font(uiFont(12,.medium)).foregroundStyle(.red)}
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
            }.padding(pageInset).frame(maxWidth:pageContentWidth,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(base)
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
                            .buttonStyle(.borderedProminent).disabled(s.busy || s.downloadBusy || !Studio.runtimeReady || !s.volumeReady)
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
                updatePanel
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
                        LabeledContent(t("نسخه برنامه","Version")){Text(localizedDigits(Studio.appVersion)+" · Apple Silicon").font(uiFont(13))}
                        Divider()
                        LabeledContent(t("توسعه‌دهنده","Developer")){Link("imoein.com",destination:URL(string:"https://imoein.com")!)}
                        LabeledContent(t("وب‌سایت محصول","Product website")){Link("whisper.imoein.com",destination:Studio.website)}
                        Divider()
                        Label(t("پردازش روی دستگاه؛ بدون ارسال صوت به سرویس ابری","On-device processing; no audio sent to a cloud service"),systemImage:"lock.shield").font(uiFont(12)).foregroundStyle(.secondary)
                        Button{ s.page = .about }label:{Label(t("درباره محصول","About the product"),systemImage:"arrow.up.right")}.buttonStyle(.bordered)
                    }
                }
            }.padding(pageInset).frame(maxWidth:pageContentWidth,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(base)
    }
    var updatePanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:13){
                groupTitle(t("به‌روزرسانی نرم‌افزار","Software update"),"arrow.triangle.2.circlepath")
                LabeledContent(t("نسخه نصب‌شده","Installed version")){Text(localizedDigits(Studio.appVersion)).font(uiFont(13,.medium))}
                Toggle(t("بررسی خودکار نسخه جدید","Automatically check for updates"),isOn:$s.automaticUpdates)
                    .toggleStyle(.switch).font(uiFont(13))
                    .onChange(of:s.automaticUpdates){_,enabled in if enabled{s.checkUpdates(manual:true)}}
                Text(t("هنگام اجرای برنامه و هر شش ساعت، نسخه عمومی GitHub بررسی می‌شود. هیچ فایل صوتی یا متنی ارسال نمی‌شود.","Checks GitHub on launch and every six hours while running. No audio or transcript is sent.")).font(uiFont(11)).foregroundStyle(.secondary)
                Divider()
                HStack(spacing:10){
                    if s.updateState == .checking{ProgressView().controlSize(.small);Text(t("در حال بررسی نسخه‌ها…","Checking for updates…"))}
                    else if s.updateState == .failed{Label(s.updateErrorMessage,systemImage:"exclamationmark.circle").foregroundStyle(.orange)}
                    else if let release=s.updateRelease{Label(t("نسخه جدید آماده دریافت است: ","New version available: ")+localizedDigits(release.number),systemImage:"arrow.down.circle.fill").foregroundStyle(accent)}
                    else if s.updateState == .current{Label(t("برنامه به‌روز است","You're up to date"),systemImage:"checkmark.circle.fill").foregroundStyle(.green)}
                    else{Text(t("هنوز بررسی نشده است","Not checked yet")).foregroundStyle(.secondary)}
                    Spacer(minLength:4)
                    Button(t("بررسی به‌روزرسانی","Check for updates")){s.checkUpdates(manual:true)}.buttonStyle(.bordered).disabled(s.updateState == .checking)
                }.font(uiFont(13))
                if let date=s.updateCheckedAt{Text(t("آخرین بررسی موفق: ","Last successful check: ")+date.formatted(Date.FormatStyle(date:.abbreviated,time:.shortened,locale:Locale(identifier:s.fa ? "fa_IR":"en_US")))).font(uiFont(11)).foregroundStyle(.secondary)}
                if let release=s.updateRelease{
                    VStack(alignment:.leading,spacing:12){
                        Text(t("تغییرات نسخه ","What's new in ")+localizedDigits(release.number)).font(uiFont(14,.semibold))
                        if let body=release.body,!body.isEmpty{
                            ScrollView{Text(body).font(uiFont(12)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:150)
                        }
                        HStack{
                            Button{s.openUpdateDownload()}label:{
                                Label(release.dmg != nil ? t("دریافت فایل نصب","Download installer"):t("مشاهده نسخه","View release"),systemImage:"arrow.down.circle")
                            }.buttonStyle(.borderedProminent)
                            Link(t("جزئیات انتشار","Release details"),destination:release.page)
                            if let checksum=release.checksum,let url=URL(string:checksum.browser_download_url){Link("SHA-256",destination:url)}
                        }
                        Text(t("فایل نصب در مرورگر دریافت می‌شود. ابتدا پروژه را ذخیره کنید و پردازش را متوقف کنید؛ پس از بستن برنامه، نسخه جدید را در همان محل جایگزین کنید. فایل نصب هنوز Notarization اپل ندارد.","The installer downloads in your browser. Save your project, stop processing and quit the app before replacing it in the same location. The installer is not yet notarized by Apple.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(raised,in:RoundedRectangle(cornerRadius:10))
                }
            }
        }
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
                        Text(t("نسخه ","Version ")+localizedDigits(Studio.appVersion)+" · Apple Silicon").font(uiFont(12)).foregroundStyle(.secondary)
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
                        Link(t("سورس عمومی پروژه","Public source code"),destination:Studio.repository)
                        Link(t("دانلود نسخه‌ها","Download releases"),destination:Studio.repository.appendingPathComponent("releases"))
                        Link(t("ارسال بازخورد و گزارش مشکل","Send feedback or report an issue"),destination:Studio.repository.appendingPathComponent("issues"))
                    }
                }
                Panel{
                    VStack(alignment:.leading,spacing:10){
                        groupTitle(t("مجوز و وضعیت انتشار","License & release status"),"doc.text")
                        Text("Apache License 2.0").font(.system(size:15,weight:.semibold))
                        Text(t("موتور Whisper.cpp با مجوز MIT و فونت وزیرمتن با مجوز OFL منتشر شده‌اند. برنامه از طریق GitHub به صورت عمومی در دسترس است. فایل نصب هنوز تایید Notarization اپل ندارد.","Whisper.cpp is MIT-licensed and Vazirmatn is OFL-licensed. The app is publicly available on GitHub. The installer is not yet notarized by Apple.")).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                }
            }.padding(pageInset).frame(maxWidth:pageContentWidth,alignment:.leading).frame(maxWidth:.infinity,alignment:.top)
        }.background(base)
    }

}
final class StudioHostingView:NSHostingView<StudioView>{
    override var acceptsFirstResponder:Bool{true}
}
final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate{
    let studio=Studio()
    var window:NSWindow!
    var toolbarObserver:AnyCancellable?
    var updateTimer:Timer?
    @objc func checkForUpdates(){studio.page = .settings;studio.checkUpdates(manual:true)}
    var brandAccessory:NSTitlebarAccessoryViewController?
    @objc func toggleInspector(){studio.inspectorVisible.toggle()}
    @objc func showMonitoring(){studio.page = .monitor}
    @objc func openMedia(){studio.pickAudio()}
    @objc func openProject(){studio.openProject()}
    @objc func saveProject(){studio.saveProjectManually()}
    @objc func saveProjectAs(){studio.saveProjectManually(saveAs:true)}
    @objc func restartTranscript(){studio.restartFromBeginning()}
    @objc func copyText(){studio.copyTranscript()}
    @objc func manageModels(){studio.page = .models}
    @objc func showInfo(){studio.page = .about}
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
    func installMenu(){
        let main=NSMenu()
        let appItem=NSMenuItem(title:"Whisper Local",action:nil,keyEquivalent:"");main.addItem(appItem);let appMenu=NSMenu(title:"Whisper Local")
        appMenu.addItem(withTitle:studio.tr("درباره Whisper Local","About Whisper Local"),action:#selector(showInfo),keyEquivalent:"").target=self
        appMenu.addItem(withTitle:studio.tr("بررسی به‌روزرسانی","Check for Updates…"),action:#selector(checkForUpdates),keyEquivalent:"").target=self
        appMenu.addItem(.separator());appMenu.addItem(withTitle:studio.tr("خروج از Whisper Local","Quit Whisper Local"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");appItem.submenu=appMenu
        let fileItem=NSMenuItem(title:studio.tr("فایل","File"),action:nil,keyEquivalent:"");main.addItem(fileItem);let fileMenu=NSMenu(title:studio.tr("فایل","File"))
        fileMenu.addItem(withTitle:studio.tr("باز کردن فایل","Open media"),action:#selector(openMedia),keyEquivalent:"o").target=self
        fileMenu.addItem(withTitle:studio.tr("باز کردن پروژه","Open project"),action:#selector(openProject),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("ذخیره پروژه","Save project"),action:#selector(saveProject),keyEquivalent:"s").target=self
        let saveAsItem=fileMenu.addItem(withTitle:studio.tr("ذخیره پروژه با نام دیگر…","Save project as…"),action:#selector(saveProjectAs),keyEquivalent:"S");saveAsItem.target=self;saveAsItem.keyEquivalentModifierMask=[.command,.shift]
        fileMenu.addItem(withTitle:studio.tr("شروع تبدیل از ابتدا","Transcribe from beginning"),action:#selector(restartTranscript),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("بستن پنجره","Close Window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w");fileItem.submenu=fileMenu
        let editItem=NSMenuItem(title:studio.tr("ویرایش","Edit"),action:nil,keyEquivalent:"");main.addItem(editItem);let editMenu=NSMenu(title:studio.tr("ویرایش","Edit"))
        for (title,action,key) in [(studio.tr("برش","Cut"),#selector(NSText.cut(_:)),"x"),(studio.tr("کپی","Copy"),#selector(NSText.copy(_:)),"c"),(studio.tr("چسباندن","Paste"),#selector(NSText.paste(_:)),"v"),(studio.tr("انتخاب همه","Select All"),#selector(NSText.selectAll(_:)),"a")]{editMenu.addItem(withTitle:title,action:action,keyEquivalent:key)}
        editItem.submenu=editMenu
        let viewItem=NSMenuItem(title:studio.tr("نمایش","View"),action:nil,keyEquivalent:"");main.addItem(viewItem);let viewMenu=NSMenu(title:studio.tr("نمایش","View"))
        let inspectorItem=viewMenu.addItem(withTitle:studio.tr("نمایش یا پنهان کردن تنظیمات","Toggle Inspector"),action:#selector(toggleInspector),keyEquivalent:"i")
        inspectorItem.target=self;inspectorItem.keyEquivalentModifierMask=[.command,.option]
        viewMenu.addItem(.separator());viewMenu.addItem(withTitle:studio.tr("مانیتورینگ سیستم","System Monitoring"),action:#selector(showMonitoring),keyEquivalent:"").target=self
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
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:1380,height:860),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="Whisper Local";window.minSize=NSSize(width:800,height:620)
        window.isReleasedWhenClosed=false;window.delegate=self
        let host=StudioHostingView(rootView:StudioView(s:studio))
        window.contentView=host
        window.initialFirstResponder=host
        window.makeFirstResponder(host)
        window.toolbar=nil;installMenu();installBrand()
        toolbarObserver=studio.$fa.dropFirst().sink{[weak self] _ in DispatchQueue.main.async{self?.installMenu();self?.installBrand()}}
        window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true);window.makeFirstResponder(host)
        if !studio.captureMode{
            DispatchQueue.main.asyncAfter(deadline:.now()+2){[weak self] in self?.studio.checkUpdates()}
            updateTimer=Timer.scheduledTimer(withTimeInterval:3600,repeats:true){[weak self] _ in self?.studio.checkUpdates()}
        }
        if studio.captureMode,let i=CommandLine.arguments.firstIndex(of:"--capture-ui"),CommandLine.arguments.count>i+1{
            let folder=URL(fileURLWithPath:CommandLine.arguments[i+1],isDirectory:true)
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            window.setContentSize(NSSize(width:1380,height:860))
            window.appearance=NSAppearance(named:CommandLine.arguments.contains("--capture-dark") ? .darkAqua:.aqua)
            studio.fa=true;studio.speechLanguage="fa";studio.model=1
            if CommandLine.arguments.contains("--test-update-live"){
                studio.page = .settings
                studio.checkUpdates(manual:true,installed:"2.2.0"){[weak self] in
                    guard let self=self else{return}
                    let found=self.studio.updateRelease
                    let result=(self.studio.updateState == .available && found?.dmg != nil && found?.checksum != nil) ? "PASS: real GitHub release detected from older installed version; DMG and checksum validated":"FAIL: "+self.studio.updateErrorMessage
                    try? result.write(to:folder.appendingPathComponent("update-live.txt"),atomically:true,encoding:.utf8)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.7){[self] in
                        self.capture(folder.appendingPathComponent("update-available-test.png"))
                        self.studio.checkUpdates(manual:true){[weak self] in
                        guard let self=self else{return}
                        let status=self.studio.updateState == .current ? "PASS: current version does not show a false update":"FAIL: "+self.studio.updateErrorMessage
                        try? status.write(to:folder.appendingPathComponent("update-current.txt"),atomically:true,encoding:.utf8)
                        self.studio.fa=true
                        DispatchQueue.main.asyncAfter(deadline:.now()+1){
                            self.capture(folder.appendingPathComponent("whisper-settings-fa.png"))
                            self.studio.fa=false
                            DispatchQueue.main.asyncAfter(deadline:.now()+1){
                                self.capture(folder.appendingPathComponent("whisper-settings-en.png"))
                                NSApp.terminate(nil)
                            }
                        }
                        }
                    }
                }
                return
            }
            if CommandLine.arguments.contains("--test-start-focus"){
                testStartupFocus(folder);return
            }
            if CommandLine.arguments.contains("--test-notices-integration"){
                testNotices(folder);return
            }
            if CommandLine.arguments.contains("--test-rtl-editor"){
                testRTLEditor(folder);return
            }
            if CommandLine.arguments.contains("--test-project-load"){
                testProjectLoad(folder);return
            }
            if CommandLine.arguments.contains("--test-workflow-integration"){
                testWorkflow(folder);return
            }
            if CommandLine.arguments.contains("--test-review-integration"){
                testReview(folder);return
            }
            if CommandLine.arguments.contains("--test-dialogs"){
                testDialogs(folder,phase:0,remaining:30);return
            }
            if CommandLine.arguments.contains("--capture-layout"){
                let cases=[(true,true),(true,false),(true,true)]
                let sequence=[true,false].flatMap{fa in [1180.0,800.0].flatMap{width in cases.map{(fa,width,$0.0,$0.1)}}}
                captureLayouts(folder,sequence,0)
                return
            }
            if let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1{
                studio.model=0;studio.speechLanguage="auto"
                studio.destination=folder.appendingPathComponent("test-output")
                studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[m+1]))
                if CommandLine.arguments.contains("--test-resume-integration"){
                    studio.start="00:00:02";studio.speechLanguage="en"
                    studio.run();testResume(folder,phase:0,remaining:180,old:nil,first:[],editedID:nil)
                }else{studio.run();waitToCapture(folder,remaining:90)}
            }else{
                waitToCapture(folder,remaining:0)
            }
        }
    }
    func testStartupFocus(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("focus-test.txt"),atomically:true,encoding:.utf8)
            NSApp.terminate(nil)
        }
        func find(_ v:NSView)->CenteredTimeEditor?{
            if let t=v as? CenteredTimeEditor{return t}
            for child in v.subviews{if let t=find(child){return t}}
            return nil
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
            guard let content=self.window.contentView,let field=find(content) else{report("FAIL missing editor");return}
            guard self.window.firstResponder !== field,field.selectedRange().length==0 else{report("FAIL initial focus: "+String(describing:self.window.firstResponder));return}
            self.capture(folder.appendingPathComponent("startup-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                guard let content=self.window.contentView,let field=find(content),self.window.firstResponder !== field,field.selectedRange().length==0 else{report("FAIL English focus");return}
                self.capture(folder.appendingPathComponent("startup-en.png"))
                guard self.window.makeFirstResponder(field) else{report("FAIL intentional focus");return}
                field.selectAll(nil);field.insertText("001930",replacementRange:field.selectedRange())
                guard self.studio.start=="00:19:30" else{report("FAIL masked typing "+self.studio.start);return}
                self.window.makeFirstResponder(content)
                guard field.selectedRange().length==0 else{report("FAIL deselection");return}
                self.studio.page = .models
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    self.studio.page = .transcript
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                        guard let content=self.window.contentView,let editor=find(content),self.window.firstResponder !== editor,editor.selectedRange().length==0 else{report("FAIL focus after navigation");return}
                        report("PASS: Persian and English launch unfocused, intentional focus and masked entry work, selection clears on blur, navigation does not steal focus")
                    }
                }
            }
        }
    }
    func testNotices(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("notices-test.txt"),atomically:true,encoding:.utf8)
        }
        studio.saveProjectManually()
        guard studio.visibleNotice?.kind == .error,studio.projectSaveState == .none else{report("FAIL validation notification");NSApp.terminate(nil);return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
            self.capture(folder.appendingPathComponent("notice-error-fa.png"))
            if let notice=self.studio.visibleNotice{self.studio.dismissNotice(notice.id)}
            guard self.studio.visibleNotice==nil,let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1 else{report("FAIL dismissal or media");NSApp.terminate(nil);return}
            self.studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[m+1]))
            self.testNoticesReady(folder,remaining:40,report:report)
        }
    }
    func testNoticesReady(_ folder:URL,remaining:Int,report:@escaping(String)->Void){
        if studio.duration<2{
            guard remaining>0 else{report("FAIL media duration");NSApp.terminate(nil);return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){self.testNoticesReady(folder,remaining:remaining-1,report:report)};return
        }
        let seg=LiveSegment(id:"notice-test",start:0,end:1,text:"Sample transcript",language:"en")
        let good=folder.appendingPathComponent("notice-project")
        studio.stem=good;studio.completed=[seg];studio.processed=1;studio.jobLanguage="en"
        guard studio.saveProject(),studio.projectSaveState == .saved,studio.visibleNotice==nil else{report("FAIL quiet autosave");NSApp.terminate(nil);return}
        studio.edit(seg,"Edited sample")
        guard studio.projectSaveState == .dirty else{report("FAIL dirty indicator");NSApp.terminate(nil);return}
        studio.stem=folder.appendingPathComponent("missing-parent/project")
        guard !studio.saveProject(),studio.projectSaveState == .failed,studio.visibleNotice?.source == .save else{report("FAIL real write error");NSApp.terminate(nil);return}
        let first=studio.visibleNotice?.id
        _=studio.saveProject()
        guard first==studio.visibleNotice?.id else{report("FAIL deduplication");NSApp.terminate(nil);return}
        studio.notify(.success,.action,"Unrelated action")
        guard studio.visibleNotice?.source == .save else{report("FAIL priority");NSApp.terminate(nil);return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
            self.capture(folder.appendingPathComponent("notice-save-failure-fa.png"))
            if let n=self.studio.visibleNotice{self.studio.dismissNotice(n.id)}
            guard self.studio.projectSaveState == .failed else{report("FAIL error indicator lost");NSApp.terminate(nil);return}
            self.studio.showSaveError()
            guard self.studio.visibleNotice?.source == .save else{report("FAIL reopen error");NSApp.terminate(nil);return}
            self.studio.stem=good
            self.studio.retryProjectSave()
            guard self.studio.projectSaveState == .saved,self.studio.visibleNotice?.kind == .success,self.studio.visibleNotice?.source == .save else{report("FAIL retry");NSApp.terminate(nil);return}
            let saved=self.studio.visibleNotice?.id
            _=self.studio.saveProject()
            guard self.studio.visibleNotice?.id==saved else{report("FAIL autosave hides manual success");NSApp.terminate(nil);return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                self.capture(folder.appendingPathComponent("notice-success-fa.png"))
                self.studio.fa=false
                self.studio.showActionError("Open a valid audio or video file first.")
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                    self.capture(folder.appendingPathComponent("notice-error-en.png"))
                    DispatchQueue.main.asyncAfter(deadline:.now()+4.7){
                        guard self.studio.visibleNotice?.kind == .error,self.studio.projectSaveState == .saved else{report("FAIL persistent error or save state");NSApp.terminate(nil);return}
                        if let n=self.studio.visibleNotice{self.studio.dismissNotice(n.id)}
                        guard self.studio.visibleNotice==nil else{report("FAIL timed success dismissal");NSApp.terminate(nil);return}
                        self.capture(folder.appendingPathComponent("notice-cleared-en.png"))
                        report("PASS: validation, quiet autosave, dirty status, real write failure, deduplication, priority, persistent failure after dismissal, retry, manual success, timeout and independent save state")
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }
    func testRTLEditor(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("rtl-editor-test.txt"),atomically:true,encoding:.utf8)
            NSApp.terminate(nil)
        }
        guard let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1 else{report("FAIL no media");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[m+1]))
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let text=v as? SegmentNativeTextView{return text}
            for child in v.subviews{if let t=find(child){return t}}
            return nil
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.0){
            guard self.studio.duration>3 else{report("FAIL media duration");return}
            let a=LiveSegment(id:"rtl",start:0.2,end:2,text:"فصل یک درباره مبناهای عددی و سیستم دودویی است.",language:"fa")
            let b=LiveSegment(id:"ltr",start:2,end:3,text:"This is a test of English editing.",language:"en")
            self.studio.stem=folder.appendingPathComponent("rtl-test")
            self.studio.completed=[a,b];self.studio.jobLanguage="fa"
            self.studio.editingID=a.id;self.studio.playSegment(a)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                guard let root=self.window.contentView,let editor=find(root),
                      editor.defaultParagraphStyle?.alignment == .right,editor.defaultParagraphStyle?.baseWritingDirection == .rightToLeft,
                      let style=editor.textStorage?.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                      style.alignment == .right,style.baseWritingDirection == .rightToLeft,
                      self.window.firstResponder === editor else{report("FAIL Persian direction/focus");return}
                self.capture(folder.appendingPathComponent("editor-rtl-fa.png"))
                editor.insertText(" آزمون",replacementRange:NSRange(location:(editor.string as NSString).length,length:0))
                let edited=editor.string
                guard self.studio.edits[a.id]==edited else{report("FAIL binding");return}
                guard let delegate=editor.delegate,delegate.textView?(editor,doCommandBy:#selector(NSResponder.cancelOperation(_:))) == true,
                      self.studio.editingID==nil,!self.studio.playing,self.studio.activeSegmentID==nil,
                      let project=self.studio.projectURL,
                      let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:project)),
                      saved.edits[a.id]==edited else{report("FAIL Escape/deselect/save");return}
                self.studio.fa=false;self.studio.editingID=b.id;self.studio.playSegment(b)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                    guard let root=self.window.contentView,let english=find(root),
                          english.defaultParagraphStyle?.alignment == .left,english.defaultParagraphStyle?.baseWritingDirection == .leftToRight,
                          let style=english.textStorage?.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                          style.alignment == .left,style.baseWritingDirection == .leftToRight else{report("FAIL English direction");return}
                    self.capture(folder.appendingPathComponent("editor-ltr-en.png"))
                    guard self.studio.finishEditing(),!self.studio.playing else{report("FAIL finish");return}
                    report("PASS: native RTL/LTR paragraph alignment and direction, focus, typed edit binding, Escape deselect, saved edit, loop stop")
                }
            }
        }
    }
    func testProjectLoad(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("project-load-test.txt"),atomically:true,encoding:.utf8)
            NSApp.terminate(nil)
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--test-project-load"),CommandLine.arguments.count>i+1 else{report("FAIL no project");return}
        let url=URL(fileURLWithPath:CommandLine.arguments[i+1])
        guard let data=try? Data(contentsOf:url),let original=try? JSONDecoder().decode(TranscriptProject.self,from:data),
              let expected=try? ProjectValidation.canonicalDuration(original) else{report("FAIL fixture");return}
        guard studio.loadProject(url) else{report("FAIL load: "+studio.saveStatus);return}
        guard studio.completed==original.segments,studio.edits==original.edits,studio.approvedIDs==Set(original.approvedIDs ?? []),
              abs(studio.duration-expected)<0.000001 else{report("FAIL load data");return}
        DispatchQueue.main.asyncAfter(deadline:.now()+2){
            guard abs(self.studio.duration-expected)<0.000001,self.studio.completed==original.segments,self.studio.edits==original.edits else{report("FAIL duration overwritten");return}
            guard self.studio.saveProject(),let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:url)),
                  saved.segments==original.segments,saved.edits==original.edits,
                  abs(saved.duration-expected)<0.000001,self.studio.loadProject(url) else{report("FAIL round trip");return}
            report("PASS: "+String(original.segments.count)+" segments, "+String(original.edits.count)+" edits; original timestamps intact; canonical duration "+String(expected)+"; load/save/reopen verified")
        }
    }
    func testWorkflow(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("workflow-test.txt"),atomically:true,encoding:.utf8)
            NSApp.terminate(nil)
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL no media");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        testWorkflowReady(folder,remaining:40,report:report)
    }
    func testWorkflowReady(_ folder:URL,remaining:Int,report:@escaping(String)->Void){
        guard studio.duration>5.5 else{
            if remaining<=0{report("FAIL media duration");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3){self.testWorkflowReady(folder,remaining:remaining-1,report:report)};return
        }
        let a=LiveSegment(id:"workflow-a",start:0.2,end:1.5,text:"Keep first",language:"en")
        let b=LiveSegment(id:"workflow-b",start:1.5,end:5.0,text:"Exclude second",language:"en")
        let c=LiveSegment(id:"workflow-c",start:5.0,end:5.5,text:"Keep third",language:"en")
        studio.stem=folder.appendingPathComponent("raw")
        studio.completed=[a,b,c];studio.jobLanguage="en";studio.processed=5.5
        studio.edit(a,"Edited first");studio.toggleApproval(a)
        studio.edit(c,"Edited third");studio.toggleApproval(c)
        studio.edit(a,"Latest first");studio.toggleApproval(a)
        guard studio.lastEditTarget==a.id,studio.lastApprovalTarget==a.id else{report("FAIL last action order");return}
        studio.toggleExclusion(b)
        let rawURL=folder.appendingPathComponent("raw.txt")
        try? "RAW ORIGINAL".write(to:rawURL,atomically:true,encoding:.utf8)
        let selected=folder.appendingPathComponent("chosen.whisper.json")
        guard studio.saveProjectAt(selected),studio.projectURL==selected,studio.manualLocationChosen else{report("FAIL Save As");return}
        let txt=folder.appendingPathComponent("chosen.txt"),srt=folder.appendingPathComponent("chosen.srt")
        studio.writeEditedExport(false,to:txt);studio.writeEditedExport(true,to:srt)
        studio.writeEditedExport(false,to:rawURL)
        guard (try? String(contentsOf:rawURL))=="RAW ORIGINAL",
              (try? String(contentsOf:txt))?.contains("Exclude second")==false,
              (try? String(contentsOf:srt))?.contains("Exclude second")==false,
              studio.editedTXT==txt,studio.editedSRT==srt else{report("FAIL filtered exports/raw guard");return}
        studio.edit(a,"Updated first");studio.exportEdited(false);studio.exportEdited(true);studio.saveProjectManually()
        guard studio.projectURL==selected,(try? String(contentsOf:txt))?.contains("Updated first")==true,
              (try? String(contentsOf:srt))?.contains("Updated first")==true,
              studio.loadProject(selected),studio.excludedIDs==[b.id],studio.editedTXT==txt,studio.editedSRT==srt,
              studio.lastEditTarget==a.id,studio.manualLocationChosen else{report("FAIL repeated save/reopen");return}
        studio.toggleExclusion(b)
        guard studio.includedSegments.count==3,studio.saveProject(),studio.loadProject(selected),studio.excludedIDs.isEmpty else{report("FAIL restore persistence");return}
        studio.editingID=a.id;studio.playSegment(a)
        DispatchQueue.main.asyncAfter(deadline:.now()+3.4){
            guard self.studio.playing,self.studio.activeSegmentID==a.id,self.studio.playbackTime>=a.start-0.1,self.studio.playbackTime<=a.end+0.15 else{report("FAIL repeated loop "+String(self.studio.playbackTime));return}
            self.capture(folder.appendingPathComponent("workflow-loop-fa.png"))
            self.studio.playSegment(a)
            let paused=self.studio.playbackTime
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                guard !self.studio.playing,self.studio.activeSegmentID==a.id,abs(self.studio.playbackTime-paused)<0.35 else{report("FAIL pause playing=\(self.studio.playing) id=\(self.studio.activeSegmentID ?? "nil") before=\(paused) after=\(self.studio.playbackTime)");return}
                self.studio.skipSegment(a,-3)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
                    guard !self.studio.playing,abs(self.studio.playbackTime-a.start)<0.2 else{report("FAIL backward clamp");return}
                    self.studio.skipSegment(a,3)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
                        guard !self.studio.playing,self.studio.playbackTime<=a.end,self.studio.playbackTime>a.start else{report("FAIL forward clamp");return}
                        self.studio.skipSegment(a,-3);self.studio.playSegment(a)
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                            guard self.studio.playing,self.studio.activeSegmentID==a.id,self.studio.finishEditing(),!self.studio.playing,self.studio.activeSegmentID==nil else{report("FAIL resume/finish");return}
                            self.studio.fa=false;self.studio.editingID=b.id;self.studio.playSegment(b)
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                                self.capture(folder.appendingPathComponent("workflow-loop-en.png"))
                                _=self.studio.finishEditing()
                                self.studio.toggleExclusion(b)
                                report("PASS: loop across multiple boundaries; pause/resume; bounded seeks; finish stops; exclusion/restore persists; filtered TXT/SRT; raw protection; chosen save path; repeated overwrite; reopen; last-action anchors")
                            }
                        }
                    }
                }
            }
        }
    }
    func testReview(_ folder:URL){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("review-test.txt"),atomically:true,encoding:.utf8)
        }
        guard let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1 else{report("FAIL no media");NSApp.terminate(nil);return}
        let media=URL(fileURLWithPath:CommandLine.arguments[m+1])
        studio.setAudio(media)
        testReviewReady(folder,remaining:40,report:report)
    }
    func testReviewReady(_ folder:URL,remaining:Int,report:@escaping(String)->Void){
        if studio.duration<=5.5{
            guard remaining>0 else{report("FAIL media duration: \(studio.duration)");NSApp.terminate(nil);return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){self.testReviewReady(folder,remaining:remaining-1,report:report)};return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
            let a=LiveSegment(id:"review-a",start:0,end:1.5,text:"Sample first segment",language:"en")
            let b=LiveSegment(id:"review-b",start:1.5,end:3.5,text:"Sample second segment",language:"en")
            let c=LiveSegment(id:"review-c",start:4.5,end:5.5,text:"Sample third segment",language:"en")
            guard self.studio.duration>5.5 else{report("FAIL media duration");NSApp.terminate(nil);return}
            self.studio.stem=folder.appendingPathComponent("review")
            self.studio.completed=[a,b,c];self.studio.processed=5.5;self.studio.jobLanguage="en"
            self.studio.toggleApproval(a)
            self.studio.edit(b,"Second revised")
            self.studio.toggleApproval(b)
            guard self.studio.approvedIDs==Set([a.id,b.id]),let project=self.studio.projectURL,self.studio.saveProject(),self.studio.loadProject(project),
                self.studio.approvedIDs==Set([a.id,b.id]),self.studio.edits[b.id]=="Second revised" else{report("FAIL review persistence");NSApp.terminate(nil);return}
            self.studio.edit(b,"Second revised again")
            guard self.studio.approvedIDs==Set([a.id]),self.studio.edits[b.id]=="Second revised again" else{report("FAIL invalidate approval");NSApp.terminate(nil);return}
            self.studio.seek(0)
            self.studio.togglePlayback()
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                guard self.studio.playing,self.studio.readingSegmentID==a.id else{report("FAIL first playback segment");NSApp.terminate(nil);return}
                self.capture(folder.appendingPathComponent("review-playing-first.png"))
                DispatchQueue.main.asyncAfter(deadline:.now()+1.3){
                    guard self.studio.playing,self.studio.readingSegmentID==b.id else{report("FAIL next playback segment: "+String(self.studio.playbackTime));NSApp.terminate(nil);return}
                    self.capture(folder.appendingPathComponent("review-playing-second.png"))
                    self.studio.togglePlayback()
                    self.studio.seek(4)
                    guard self.studio.readingSegmentID==nil else{report("FAIL silence gap");NSApp.terminate(nil);return}
                    self.studio.seek(4.6)
                    guard self.studio.readingSegmentID==c.id else{report("FAIL seek");NSApp.terminate(nil);return}
                    self.studio.seek(0)
                    self.testTimeFocus(folder,report:report)
                }
            }
        }
    }
    func testTimeFocus(_ folder:URL,report:@escaping(String)->Void){
        func find(_ v:NSView)->CenteredTimeEditor?{
            if let t=v as? CenteredTimeEditor{return t}
            for child in v.subviews{if let t=find(child){return t}}
            return nil
        }
        guard let content=window.contentView,let field=find(content) else{report("FAIL no time field");NSApp.terminate(nil);return}
        // The reopened unfinished project disables start time. Use a completed test project.
        studio.state = .done
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
            self.window.makeFirstResponder(nil)
            field.layoutSubtreeIfNeeded()
            guard let lm=field.layoutManager,let tc=field.textContainer else{report("FAIL text layout");NSApp.terminate(nil);return}
            lm.ensureLayout(for:tc)
            let before=lm.usedRect(for:tc).offsetBy(dx:field.textContainerOrigin.x,dy:field.textContainerOrigin.y)
            self.capture(folder.appendingPathComponent("time-unfocused.png"))
            guard self.window.makeFirstResponder(field) else{report("FAIL focus");NSApp.terminate(nil);return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                field.layoutSubtreeIfNeeded();lm.ensureLayout(for:tc)
                let after=lm.usedRect(for:tc).offsetBy(dx:field.textContainerOrigin.x,dy:field.textContainerOrigin.y)
                self.capture(folder.appendingPathComponent("time-focused.png"))
                guard abs(before.midY-after.midY)<0.5,abs(before.midX-after.midX)<0.5,abs(after.midY-field.bounds.midY)<2 else{report("FAIL center: "+String(describing:before)+" / "+String(describing:after)+" bounds "+String(describing:field.bounds));NSApp.terminate(nil);return}
                field.selectAll(nil);field.insertText("۰۰۰۰۰۳",replacementRange:field.selectedRange())
                self.window.makeFirstResponder(nil)
                guard self.studio.start=="00:00:03" else{report("FAIL time entry: "+self.studio.start);NSApp.terminate(nil);return}
                report("PASS: review persistence, independent approval, edits invalidate approval, global playback follows next segment, silence and seek, focus alignment, masked Persian input")
                NSApp.terminate(nil)
            }
        }
    }
    func captureLayouts(_ folder:URL,_ sequence:[(Bool,Double,Bool,Bool)],_ index:Int){
        guard index<sequence.count else{NSApp.terminate(nil);return}
        let (fa,width,side,inspector)=sequence[index]
        studio.fa=fa;studio.inspectorVisible=inspector
        window.setContentSize(NSSize(width:width,height:720))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65){
            let name="layout-\(fa ? "fa":"en")-\(Int(width))-\(index)-\(side ? "side":"no-side")-\(inspector ? "inspector":"no-inspector").png"
            self.capture(folder.appendingPathComponent(name))
            self.captureLayouts(folder,sequence,index+1)
        }
    }
    func testDialogs(_ folder:URL,phase:Int,remaining:Int){
        func report(_ result:String){try? result.write(to:folder.appendingPathComponent("dialogs-test.txt"),atomically:true,encoding:.utf8)}
        if phase==0{
            studio.pickAudio()
        }else if phase==1{
            studio.openProject()
        }else if phase==2{
            guard studio.duration>0 else{
                guard remaining>0 else{report("FAIL media duration");NSApp.terminate(nil);return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.3){self.testDialogs(folder,phase:phase,remaining:remaining-1)};return
            }
            studio.saveProjectManually()
        }else{
            report("PASS: native open media, open project and Save As sheets appeared and cancelled correctly")
            capture(folder.appendingPathComponent("dialogs-workspace.png"));NSApp.terminate(nil);return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
            guard self.studio.dialogOpen,let sheet=self.window.attachedSheet as? NSSavePanel else{report("FAIL sheet phase \(phase)");NSApp.terminate(nil);return}
            self.capture(folder.appendingPathComponent("sheet-\(phase).png"))
            sheet.cancel(nil)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                guard !self.studio.dialogOpen else{report("FAIL sheet cancellation");NSApp.terminate(nil);return}
                if phase==1{
                    if let m=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>m+1{self.studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[m+1]))}
                }
                self.testDialogs(folder,phase:phase+1,remaining:30)
            }
        }
    }
    func testResume(_ folder:URL,phase:Int,remaining:Int,old:URL?,first:[LiveSegment],editedID:String?){
        func report(_ message:String){
            try? message.write(to:folder.appendingPathComponent("resume-test.txt"),atomically:true,encoding:.utf8)
        }
        if studio.busy{
            guard remaining>0 else{studio.stop();report("FAIL timeout");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){self.testResume(folder,phase:phase,remaining:remaining-1,old:old,first:first,editedID:editedID)}
            return
        }
        if phase==0{
            guard studio.state == .stopped,abs(studio.checkpoint-62)<0.01,let url=studio.projectURL,let seg=studio.completed.first else{report("FAIL initial checkpoint: "+String(studio.checkpoint));NSApp.terminate(nil);return}
            studio.edit(seg,"[edited] "+seg.text)
            let segments=studio.completed
            guard studio.saveProject(),studio.loadProject(url),studio.canResume,studio.edits[seg.id]=="[edited] "+seg.text else{report("FAIL save/reopen");NSApp.terminate(nil);return}
            report("PASS stopped at 62 seconds, saved and reopened with edits; resuming")
            capture(folder.appendingPathComponent("resume-checkpoint.png"))
            guard studio.resumeTranscription() else{report("FAIL resume start");return}
            testResume(folder,phase:1,remaining:180,old:url,first:segments,editedID:seg.id)
        }else if phase==1{
            guard studio.state == .done,studio.projectURL==old,abs(studio.processed-studio.sourceLength)<0.02,
                Array(studio.completed.prefix(first.count))==first,studio.completed.count>first.count,
                Set(studio.completed.map(\.id)).count==studio.completed.count,
                studio.completed.dropFirst(first.count).allSatisfy({$0.start>=62-0.01}),
                editedID.flatMap({studio.edits[$0]}) != nil else{report("FAIL resumed output: "+String(studio.processed));NSApp.terminate(nil);return}
            report("PASS resume: old segments and edits retained, unique IDs, full duration; testing restart")
            capture(folder.appendingPathComponent("resume-complete.png"))
            studio.restartFromBeginning()
            guard studio.busy,studio.jobStart==0 else{report("FAIL restart start");return}
            testResume(folder,phase:2,remaining:180,old:old,first:first,editedID:editedID)
        }else{
            guard studio.state == .done,studio.jobStart==0,studio.projectURL != old,let old=old,
                let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:old)),
                saved.finished==true,editedID.flatMap({saved.edits[$0]}) != nil,studio.edits.isEmpty else{report("FAIL restart preservation");NSApp.terminate(nil);return}
            report("PASS: actual stop at 62s; project saved and reopened; resumed at exact checkpoint; prior text and edits preserved; unique segment IDs; restart at zero created separate project and preserved old project")
            capture(folder.appendingPathComponent("restart-complete.png"))
            NSApp.terminate(nil)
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
                    let looped = self.studio.playing && self.studio.activeSegmentID==seg.id
                    let status="project roundtrip: PASS; edited export: PASS; playback started: \(didPlay); segment looped: \(looped); waveform bins: \(self.studio.waveform.count)"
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
                            self.studio.page = .monitor
                            DispatchQueue.main.asyncAfter(deadline:.now()+3.5){
                                self.capture(folder.appendingPathComponent("whisper-monitor-fa.png"))
                                self.studio.fa=false
                                self.capturePagesEN(folder,index:0)
                            }
                        }
                    }
                }
            }
        }
    }
    func capturePagesEN(_ folder:URL,index:Int){
        let pages:[(WorkspacePage,String)]=[(.models,"models"),(.settings,"settings"),(.about,"about"),(.monitor,"monitor")]
        guard index<pages.count else{NSApp.terminate(nil);return}
        studio.page=pages[index].0
        DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
            self.capture(folder.appendingPathComponent("whisper-"+pages[index].1+"-en.png"))
            self.capturePagesEN(folder,index:index+1)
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
if CommandLine.arguments.contains("--test-update"){
    let a=UpdateRelease.Asset(name:"Whisper-Local-2.10.0-macOS-arm64.dmg",browser_download_url:"https://github.com/iMoein/whisper-local/releases/download/v2.10.0/Whisper-Local-2.10.0-macOS-arm64.dmg",size:123)
    let good=UpdateRelease(tag_name:"v2.10.0",draft:false,prerelease:false,body:nil,assets:[a])
    precondition(good.isNewer(than:"2.9.9"))
    precondition(!good.isNewer(than:"2.10.0"))
    precondition(!good.isNewer(than:"3.0.0"))
    precondition(UpdateRelease.version("v2.4.0")==[2,4,0])
    precondition(UpdateRelease.version("v2.4.0-beta.1")==nil)
    precondition(UpdateRelease.version("2..4")==nil)
    precondition(good.dmg?.size==123)
    precondition(good.checksum==nil)
    let bad=UpdateRelease.Asset(name:a.name,browser_download_url:"https://example.com/file.dmg",size:123)
    precondition(UpdateRelease(tag_name:good.tag_name,draft:false,prerelease:false,body:nil,assets:[bad]).dmg==nil)
    precondition(!UpdateRelease(tag_name:good.tag_name,draft:true,prerelease:false,body:nil,assets:[]).isNewer(than:"2.0.0"))
    precondition(!UpdateRelease(tag_name:good.tag_name,draft:false,prerelease:true,body:nil,assets:[]).isNewer(than:"2.0.0"))
    print("11 update tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-monitor"){
    let rows=ResourceMonitor.parseProcesses("1 0 0.1 100 /sbin/launchd\n10 1 4.0 1024 /App\n11 10 60.0 2048 /whisper-worker\n12 11 2.0 512 /ffmpeg\n13 1 80.0 9999 /Other\n14 10 0.1 100 /bin/ps",root:10)
    precondition(Set(rows.map(\.id))==Set([10,11,12]))
    precondition(rows.reduce(0){$0+$1.rss}==3670016)
    precondition(ResourceMonitor.cpuPercent([0,0,0,0],[20,10,60,10])==40)
    precondition(ResourceMonitor.swap("total = 5120.00M  used = 3819.62M  free = 1300.38M") != nil)
    precondition(ResourceMonitor.memory("Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages wired down: 100.\nAnonymous pages: 200.\nPages occupied by compressor: 50.\nPages purgeable: 10.")==5570560)
    if let ps=ResourceMonitor.command("/bin/ps",["-axo","pid=,ppid=,%cpu=,rss=,comm="]){precondition(ResourceMonitor.parseProcesses(ps,root:ProcessInfo.processInfo.processIdentifier).contains{$0.id==ProcessInfo.processInfo.processIdentifier})}else{fatalError("ps unavailable")}
    precondition(ResourceMonitor.ticks() != nil)
    print("7 resource monitoring tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-editor-direction"){
    precondition(SegmentWritingDirection.isRTL("fa",""))
    precondition(SegmentWritingDirection.isRTL("auto","۱۲۳ متن فارسی"))
    precondition(!SegmentWritingDirection.isRTL("en","123 English"))
    precondition(SegmentWritingDirection.isRTL("en","فارسی English"))
    precondition(SegmentWritingDirection.isRTL("fa-IR","ABC"))
    print("5 writing direction tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-project-validation"){
    func project(_ end:Double, _ processed:Double?=nil, _ schema:Int=1, _ repeated:Bool=false, _ start:Double=0)->TranscriptProject{
        let seg=LiveSegment(id:"x",start:0,end:end,text:"test",language:"fa")
        return TranscriptProject(schema:schema,mediaPath:"/example.m4a",duration:4412.145333333333,start:start,language:"fa",segments:repeated ? [seg,seg]:[seg],edits:["x":"edited"],processed:processed)
    }
    precondition(abs((try! ProjectValidation.canonicalDuration(project(4412.16,3242.168,1,false,1170)))-4412.168)<0.000001)
    precondition((try! ProjectValidation.canonicalDuration(project(4412.14)))==4412.145333333333)
    precondition((try? ProjectValidation.canonicalDuration(project(4412.25)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(-1)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,nil,2)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,nil,1,true)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,5000)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,-1)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,nil,1,false,4413)))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(.infinity)))==nil)
    print("10 project compatibility and invalid-data tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-review"){
    let a=LiveSegment(id:"a",start:1,end:2,text:"A",language:"en")
    let b=LiveSegment(id:"b",start:2,end:3,text:"B",language:"en")
    precondition(TranscriptReview.at(0,[a,b])==nil)
    precondition(TranscriptReview.at(1,[a,b])==a)
    precondition(TranscriptReview.at(2,[a,b])==b)
    precondition(TranscriptReview.at(3,[a,b])==nil)
    precondition(TranscriptReview.at(.nan,[a,b])==nil)
    precondition(TranscriptReview.matches(.edited,id:"a",edits:["a":"X"],approved:[]))
    precondition(!TranscriptReview.matches(.approved,id:"a",edits:["a":"X"],approved:[]))
    precondition(TranscriptReview.matches(.approved,id:"a",edits:[:],approved:["a"]))
    precondition(!TranscriptReview.matches(.unreviewed,id:"a",edits:[:],approved:["a"]))
    let old=TranscriptProject(schema:1,mediaPath:"/example.wav",duration:4,start:0,language:"en",segments:[a,b],edits:[:])
    let decoded=try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(old))
    precondition(decoded.approvedIDs==nil)
    var revised=old;revised.approvedIDs=["a"]
    precondition((try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(revised))).approvedIDs==["a"])
    print("11 review and timeline tests passed");exit(0)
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
