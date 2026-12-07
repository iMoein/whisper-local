import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine
import CoreText
import AVFoundation
import Darwin
import CryptoKit
import SQLite3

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

enum ModelPaths {
    static func canonical(_ path:String)->String{URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL.resolvingSymlinksInPath().path}
    static func unique(_ paths:[String])->[String]{var seen=Set<String>();return paths.map(canonical).filter{seen.insert($0).inserted}}
    static func added(_ path:String,to paths:[String])->[String]{unique(paths+[path])}
    static func exists(_ path:String)->Bool{var isDir:ObjCBool=false;return FileManager.default.fileExists(atPath:path,isDirectory:&isDir) && isDir.boolValue}
    static func candidates(_ roots:[String])->[URL]{
        var paths:[String]=[]
        for root in unique(roots) where exists(root){
            paths.append(root)
            let entries=(try? FileManager.default.contentsOfDirectory(at:URL(fileURLWithPath:root,isDirectory:true),includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? []
            for entry in entries.sorted(by:{$0.path<$1.path}).prefix(256){
                if let v=try? entry.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),v.isDirectory==true,v.isSymbolicLink != true{paths.append(entry.path)}
            }
        }
        return unique(paths).map{URL(fileURLWithPath:$0,isDirectory:true)}
    }
    static func fileSize(_ url:URL)->Int64?{
        guard let attrs=try? FileManager.default.attributesOfItem(atPath:url.path),attrs[.type] as? FileAttributeType == .typeRegular,let n=attrs[.size] as? NSNumber else{return nil}
        return n.int64Value
    }
    static func resolve(_ entry:CatalogEntry,in folders:[URL])->URL?{folders.first{fileSize($0.appendingPathComponent(entry.name))==entry.size}}
    static func partial(_ entry:CatalogEntry,in folders:[URL],suffix:String)->(URL,Int64)?{
        folders.compactMap{f in fileSize(f.appendingPathComponent(entry.name+suffix)).map{(f,min(entry.size,$0))}}.max(by:{$0.1<$1.1})
    }
}
enum WorkspacePage: String, CaseIterable, Identifiable {
    case transcript, models, dictionary, settings, about, monitor
    var id:String{rawValue}
}
struct TimedWord:Codable,Equatable{
    let text:String
    let start:Double
    let end:Double
}
// Conservative token alignment. Only select a uniquely aligned range;
 // never select another occurrence just because its spelling matches.
struct WordSelectionRequest:Equatable{
    let id=UUID()
    let segmentID:String
    let text:String
    let range:NSRange
}
enum TimedTextAlignment{
    struct Token{
        let key:String
        let range:NSRange
    }
    static func tokens(_ text:String)->[Token]{
        guard let regex=try? NSRegularExpression(pattern:#"\S+"#) else{return []}
        return regex.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap{match in
            guard let span=Range(match.range,in:text) else{return nil}
            var lo=span.lowerBound,hi=span.upperBound
            func punctuation(_ c:Character)->Bool{c.unicodeScalars.allSatisfy{CharacterSet.punctuationCharacters.contains($0)}}
            while lo<hi && punctuation(text[lo]){lo=text.index(after:lo)}
            while lo<hi && punctuation(text[text.index(before:hi)]){hi=text.index(before:hi)}
            if lo==hi{lo=span.lowerBound;hi=span.upperBound}
            let range=lo..<hi
            return Token(key:CorrectionMemory.matchKey(String(text[range])),range:NSRange(range,in:text))
        }
    }
    // Forward/backward edit-distance tables identify every optimal mapping
    // of a token. Reject deletion and multiple possible target positions.
    static func mapping(_ a:[String],_ b:[String],index:Int,allowReplacement:Bool)->Int?{
        let n=a.count,m=b.count
        guard index>=0,index<n,n<=512,m<=512,m>0 else{return nil}
        if a==b{return index}
        let width=m+1
        var f=Array(repeating:0,count:(n+1)*width),r=f
        for i in 0...n{f[i*width]=i;r[i*width+m]=n-i}
        for j in 0...m{f[j]=j;r[n*width+j]=m-j}
        for i in 1...n{
            for j in 1...m{
                let cost=a[i-1]==b[j-1] ? 0:(allowReplacement ? 1:3)
                f[i*width+j]=min(f[(i-1)*width+j]+1,f[i*width+j-1]+1,f[(i-1)*width+j-1]+cost)
            }
        }
        for i in stride(from:n-1,through:0,by:-1){
            for j in stride(from:m-1,through:0,by:-1){
                let cost=a[i]==b[j] ? 0:(allowReplacement ? 1:3)
                r[i*width+j]=min(r[(i+1)*width+j]+1,r[i*width+j+1]+1,r[(i+1)*width+j+1]+cost)
            }
        }
        let best=f[n*width+m]
        var candidates:[Int]=[]
        for j in 0...m{
            if f[index*width+j]+1+r[(index+1)*width+j]==best{return nil}
            if j<m{
                let cost=a[index]==b[j] ? 0:(allowReplacement ? 1:3)
                if f[index*width+j]+cost+r[(index+1)*width+j+1]==best{candidates.append(j)}
            }
        }
        guard candidates.count==1,let target=candidates.first else{return nil}
        if a[index] != b[target]{
            // A replacement is only trustworthy when adjacent context is
            // unchanged on at least one side; never infer a full rewrite.
            let left=index>0 && target>0 && a[index-1]==b[target-1]
            let right=index+1<n && target+1<m && a[index+1]==b[target+1]
            guard allowReplacement,left || right else{return nil}
        }
        return target
    }
    static func selection(words:[TimedWord],index:Int,original:String,edited:String)->NSRange?{
        guard words.indices.contains(index) else{return nil}
        let raw=tokens(original),current=tokens(edited)
        let groups=words.map{tokens($0.text).map{$0.key}}
        let timed=groups.flatMap{$0}
        let first=groups.prefix(index).reduce(0){$0+$1.count}
        let count=groups[index].count
        guard count>0 else{return nil}
        let rawKeys=raw.map{$0.key},currentKeys=current.map{$0.key}
        var targets:[Int]=[]
        for i in first..<(first+count){
            guard let rawIndex=mapping(timed,rawKeys,index:i,allowReplacement:false),
                  let target=mapping(rawKeys,currentKeys,index:rawIndex,allowReplacement:true) else{return nil}
            if let previous=targets.last,target != previous+1{return nil}
            targets.append(target)
        }
        guard let lo=targets.first,let hi=targets.last else{return nil}
        let start=current[lo].range.location,end=NSMaxRange(current[hi].range)
        return NSRange(location:start,length:end-start)
    }
}
enum WordTimingNavigation{
    static func activeIndex(_ words:[TimedWord],at time:Double)->Int?{
        guard time.isFinite else{return nil}
        return words.firstIndex{time >= $0.start && time < $0.end}
    }
}
struct LiveSegment: Codable, Identifiable, Equatable {
    let id:String
    let start:Double
    let end:Double
    let text:String
    let language:String
    var words:[TimedWord]?=nil
    var validWords:[TimedWord]{
        (words ?? []).filter{!$0.text.isEmpty && $0.start.isFinite && $0.end.isFinite && $0.start>=start-0.001 && $0.end<=end+0.001 && $0.end>$0.start}
    }
}
// Effective listening range only. Never rewrite recognition timestamps or
// count estimated audio as recognized speech/review progress.
struct SegmentListeningRange:Equatable{
    let start:Double
    let end:Double
    let estimated:Bool
    var duration:Double{max(0,end-start)}
    func contains(_ time:Double)->Bool{time>=start && time<end}
    static func resolve(_ seg:LiveSegment,neighbors:[LiveSegment],mediaDuration:Double)->Self{
        guard seg.start.isFinite,seg.end.isFinite,seg.start>=0,seg.end>=seg.start else{return Self(start:0,end:0,estimated:false)}
        let knownDuration=mediaDuration.isFinite && mediaDuration>0
        let start=knownDuration ? min(seg.start,mediaDuration):seg.start
        let end=knownDuration ? min(seg.end,mediaDuration):seg.end
        if end>start{return Self(start:start,end:end,estimated:false)}
        // A zero-length ASR record can precede a valid record at the same
        // timestamp, or share a timestamp with other empty records. Use the
        // nearest later boundary; do not extend through the next distinct start.
        // Limit inference to 30s and use a 5s preview if no neighbor is known.
        if knownDuration && start>=mediaDuration{
            return Self(start:max(0,mediaDuration-5),end:mediaDuration,estimated:true)
        }
        let next=neighbors.lazy.filter{$0.id != seg.id}.compactMap{other -> Double? in
            guard other.start.isFinite,other.end.isFinite else{return nil}
            if other.start>start{return other.start}
            if other.start==start && other.end>start{return other.end}
            return nil
        }.min()
        let proposed=min(start+30,next ?? start+5)
        return Self(start:start,end:knownDuration ? min(mediaDuration,proposed):proposed,estimated:true)
    }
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
    var engineDisplayName:String{engine=="deepfilter-v3-v1" ? "DeepFilterNet 3":engine=="hybrid-df3-v1" ? "Hybrid":"Native DSP"}
    var usesDeepFilter:Bool{engine != "native-dsp-v1" && denoise}
    var valid:Bool{["native-dsp-v1","deepfilter-v3-v1","hybrid-df3-v1"].contains(engine) && (!enabled || denoise || clarity || normalize || declick)}
    var signature:String{[engine,enabled ? "1":"0",profile.rawValue,denoise ? "1":"0",clarity ? "1":"0",normalize ? "1":"0",declick ? "1":"0"].joined(separator:":")}
    func encoded()->String{(try? JSONEncoder().encode(self)).map{String(decoding:$0,as:UTF8.self)} ?? ""}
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
    var enhancement:AudioEnhancement?=nil
    var enhancementSeconds:Double?=nil
    var correctionDomain:String?=nil
}
// A small local index of project paths, never a copy of the transcript.
struct RecentProject:Codable,Identifiable,Equatable{
    let path:String
    var date:Date
    var finished:Bool?
    var duration:Double?
    var id:String{path}
    var title:String{String(URL(fileURLWithPath:path).lastPathComponent.dropLast(".whisper.json".count))}
    static let limit=100
    static func canonical(_ url:URL)->String{url.standardizedFileURL.resolvingSymlinksInPath().path}
    static func merged(_ items:[RecentProject])->[RecentProject]{
        var unique:[String:RecentProject]=[:]
        for item in items where item.path.hasSuffix(".whisper.json"){
            if let old=unique[item.path]{
                var next=item.date>=old.date ? item:old
                let other=item.date>=old.date ? old:item
                if next.finished==nil{next.finished=other.finished}
                if next.duration==nil{next.duration=other.duration}
                unique[item.path]=next
            }else{unique[item.path]=item}
        }
        return Array(unique.values.sorted{$0.date==$1.date ? $0.path<$1.path:$0.date>$1.date}.prefix(limit))
    }
    static func discover(_ roots:[URL])->[RecentProject]{
        let fm=FileManager.default
        let keys:[URLResourceKey]=[.isRegularFileKey,.isDirectoryKey,.contentModificationDateKey,.isSymbolicLinkKey]
        var result:[RecentProject]=[],visited=Set<String>()
        var budget=5000
        for root in roots{
            let path=canonical(root)
            guard visited.insert(path).inserted,path != "/",path != NSHomeDirectory(),
                  let it=fm.enumerator(at:URL(fileURLWithPath:path,isDirectory:true),includingPropertiesForKeys:keys,options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{continue}
            while budget>0,let url=it.nextObject() as? URL{
                budget-=1
                guard let info=try? url.resourceValues(forKeys:Set(keys)) else{continue}
                if info.isSymbolicLink==true{it.skipDescendants();continue}
                if info.isDirectory==true{if it.level>=3{it.skipDescendants()};continue}
                guard info.isRegularFile==true,url.lastPathComponent.hasSuffix(".whisper.json") else{continue}
                result.append(RecentProject(path:canonical(url),date:info.contentModificationDate ?? .distantPast))
            }
        }
        return merged(result)
    }
}
enum CorrectionPage{
    static let size=24
    static func count(_ total:Int)->Int{max(1,(max(0,total)+size-1)/size)}
    static func slice<T>(_ rows:[T],_ index:Int)->[T]{
        let page=max(0,min(index,count(rows.count)-1))
        return Array(rows.dropFirst(page*size).prefix(size))
    }
}
enum PlaybackShortcut{
    enum Action{case toggle,back,forward}
    static func action(key:UInt16,flags:NSEvent.ModifierFlags,textEditing:Bool)->Action?{
        let mods=flags.intersection([.command,.control,.option,.shift])
        // Option+Space / Option+arrows are explicit transport shortcuts in
        // text editors. Preserve normal typing and cursor navigation.
        guard mods == .option || (mods.isEmpty && !textEditing) else{return nil}
        switch key{case 49:return .toggle;case 123:return .back;case 124:return .forward;default:return nil}
    }
}
enum NextEditSegment{
    static func find(after id:String,in segments:[LiveSegment],excluded:Set<String>)->LiveSegment?{
        let ordered=segments.sorted{a,b in
            if a.start != b.start{return a.start<b.start}
            if a.end != b.end{return a.end<b.end}
            return a.id<b.id
        }
        guard let i=ordered.firstIndex(where:{$0.id==id}) else{return nil}
        return ordered.dropFirst(i+1).first{!excluded.contains($0.id)}
    }
}
enum ProjectValidationError:Error {
    case extensionMismatch,unsupportedSchema,invalidTimeline,duplicateIDs,invalidSegment(Int),invalidCheckpoint,invalidEnhancement
}
enum ProjectValidation {
    // AVFoundation and ffprobe can differ by a few codec frames. Accept only
    // a bounded end-of-media discrepancy, retaining every original timestamp.
    static let endTolerance:Double=0.1
    static func canonicalDuration(_ project:TranscriptProject)throws->Double{
        guard project.schema==1 || project.schema==2 else{throw ProjectValidationError.unsupportedSchema}
        if project.schema==2 && project.enhancement?.enabled != true{throw ProjectValidationError.invalidEnhancement}
        guard project.enhancement?.valid != false,project.enhancementSeconds.map({$0.isFinite && $0>=0}) != false else{throw ProjectValidationError.invalidEnhancement}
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
// Review time is the union of committed speech intervals, never the number of
// records or the whole file duration. Pending overlap takes precedence.
enum ReviewTimeState:Int,CaseIterable{
    case excluded,approved,edited,pending
    var reviewed:Bool{self == .excluded || self == .approved}
}
struct ReviewTimeSpan:Equatable{
    let start:Double
    var end:Double
    let state:ReviewTimeState
}
struct ReviewTimeline{
    let segments:[LiveSegment]
    let spans:[ReviewTimeSpan]
    let editedSeconds:Double
    let reviewedSeconds:Double
    let readySeconds:Double
    let end:Double
    let start:Double
    var remainingSeconds:Double{max(0,readySeconds-reviewedSeconds)}
    var fraction:Double{readySeconds>0 ? min(1,reviewedSeconds/readySeconds):0}
    var firstPending:LiveSegment?{segments.first{!resolved.contains($0.id)}}
    private let resolved:Set<String>
    let editedIDs:Set<String>
    let excludedIDs:Set<String>
    let approvedIDs:Set<String>
    init(_ input:[LiveSegment],edited:Set<String>,approved:Set<String>,excluded:Set<String>,duration:Double,start:Double){
        let valid=input.filter{$0.start.isFinite && $0.end.isFinite && $0.end>$0.start && $0.end>0}.sorted{
            $0.start==$1.start ? $0.end<$1.end:$0.start<$1.start
        }
        let last=valid.map(\.end).max() ?? 0
        self.end=max(last,duration.isFinite ? duration:0,0)
        self.start=max(0,min(self.end,start.isFinite ? start:0))
        self.segments=valid
        self.editedIDs=edited;self.excludedIDs=excluded;self.approvedIDs=approved
        self.resolved=approved.union(excluded)
        struct Event{let time:Double;let state:ReviewTimeState;let delta:Int;let edited:Bool}
        var events:[Event]=[]
        for seg in valid{
            let state:ReviewTimeState=excluded.contains(seg.id) ? .excluded:approved.contains(seg.id) ? .approved:edited.contains(seg.id) ? .edited:.pending
            let changed=edited.contains(seg.id) && !excluded.contains(seg.id)
            let a=max(0,seg.start),b=seg.end
            events.append(Event(time:a,state:state,delta:1,edited:changed))
            events.append(Event(time:b,state:state,delta:-1,edited:changed))
        }
        events.sort{$0.time<$1.time}
        var counts=Array(repeating:0,count:4),editCount=0,previous=events.first?.time ?? 0
        var spans:[ReviewTimeSpan]=[],ready=0.0,reviewed=0.0,changed=0.0
        for event in events{
            let elapsed=event.time-previous
            if elapsed>0,let state=ReviewTimeState.allCases.reversed().first(where:{counts[$0.rawValue]>0}){
                ready+=elapsed;if state.reviewed{reviewed+=elapsed};if editCount>0{changed+=elapsed}
                if let tail=spans.last,tail.state==state,tail.end==previous{spans[spans.count-1].end=event.time}
                else{spans.append(ReviewTimeSpan(start:previous,end:event.time,state:state))}
            }
            counts[event.state.rawValue]+=event.delta
            if event.edited{editCount+=event.delta}
            previous=event.time
        }
        self.spans=spans;self.readySeconds=ready;self.reviewedSeconds=reviewed;self.editedSeconds=changed
    }
    func state(_ seg:LiveSegment)->ReviewTimeState{
        excludedIDs.contains(seg.id) ? .excluded:approvedIDs.contains(seg.id) ? .approved:editedIDs.contains(seg.id) ? .edited:.pending
    }
    func nextPending(after time:Double)->LiveSegment?{
        segments.first{$0.start>time+0.001 && !resolved.contains($0.id)} ?? firstPending
    }
    func target(at time:Double)->LiveSegment?{
        guard time.isFinite else{return nil}
        if let hit=segments.last(where:{$0.start<=time && time<$0.end}){return hit}
        // Silence or yet-unprocessed area: reveal the nearest committed record.
        return segments.min{a,b in
            max(a.start-time,time-a.end,0)<max(b.start-time,time-b.end,0)
        }
    }
    func time(at fraction:Double)->Double{max(0,min(1,fraction.isFinite ? fraction:0))*end}
}
// A small, local incremental phrase learner. Only saved replacements
// are retained; no full transcripts, media or paths are stored in the dictionary.
struct CorrectionRule:Codable,Identifiable,Equatable{
    var id=UUID()
    var source:String
    var replacement:String
    var evidence:[String]=[]
    var manual=false
    var enabled=true
}
struct AdaptiveCorrectionExample:Codable,Equatable{
    let ruleID:UUID
    let features:[String]
}
enum AdaptiveCorrectionModel{
    static func features(_ phrase:String,in text:String)->[String]{
        let matches=CorrectionMemory.ranges(phrase,in:text)
        guard matches.count==1,let span=matches.first else{return []}
        func tokens(_ value:Substring)->[String]{
            CorrectionMemory.tokens(CorrectionMemory.matchKey(String(value))).map{
                $0.trimmingCharacters(in:.punctuationCharacters)
            }.filter{!$0.isEmpty}
        }
        let before=tokens(text[..<span.lowerBound]),after=tokens(text[span.upperBound...])
        var features:[String]=[]
        for (i,word) in before.suffix(3).reversed().enumerated(){features.append("L"+String(i)+":"+word)}
        for (i,word) in after.prefix(3).enumerated(){features.append("R"+String(i)+":"+word)}
        return features.map{CorrectionMemory.digest($0)}
    }
    static func examples(original:String,rules:[CorrectionRule],key:String)->[AdaptiveCorrectionExample]{
        rules.filter{$0.evidence.contains(key)}.compactMap{rule in
            let f=features(rule.source,in:original)
            return f.isEmpty ? nil:AdaptiveCorrectionExample(ruleID:rule.id,features:f)
        }
    }
    // A nearest-neighbour model trained incrementally from saved observations.
    // Count independent examples sharing at least two position-aware features.
    static func support(_ query:[String],examples:[AdaptiveCorrectionExample])->Int{
        let q=Set(query)
        guard q.count>=2 else{return 0}
        return examples.filter{q.intersection($0.features).count>=2}.count
    }
}
struct CorrectionMemory:Codable{
    var rules:[CorrectionRule]=[]
    // Optional for v1 dictionary compatibility. Keys and values are hashes,
    // not transcripts. Remember imported revisions even if a rule is deleted.
    var observations:[String:String]?=nil
    var adaptiveExamples:[String:[AdaptiveCorrectionExample]]?=nil
    var trainingMetadata:[String:AdaptiveTrainingMetadata]?=nil
    var decisions:[String:AdaptiveDecision]?=nil
    var manualDomains:[String:String]?=nil
    var adaptiveObservationCount:Int{adaptiveExamples?.values.filter{!$0.isEmpty}.count ?? 0}
    mutating func trainAdaptive(key:String,original:String){
        if adaptiveExamples==nil{adaptiveExamples=[:]}
        let examples=AdaptiveCorrectionModel.examples(original:original,rules:rules,key:key)
        if examples.isEmpty{adaptiveExamples?.removeValue(forKey:key)}
        else{adaptiveExamples?[key]=examples}
    }
    static func digest(_ text:String)->String{
        SHA256.hash(data:Data(text.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    static func changes(_ original:String,_ edited:String)->[(String,String)]{
        let a=tokens(original),b=tokens(edited)
        guard a != b,a.count<=512,b.count<=512 else{return []}
        // LCS separates independent substitutions instead of treating an
        // entire paragraph as one correction. Ignore pure insert/delete.
        let n=a.count,m=b.count
        var dp=Array(repeating:0,count:(n+1)*(m+1))
        if n>0 && m>0{
            for i in stride(from:n-1,through:0,by:-1){
                for j in stride(from:m-1,through:0,by:-1){
                    dp[i*(m+1)+j]=a[i]==b[j] ? 1+dp[(i+1)*(m+1)+j+1]:max(dp[(i+1)*(m+1)+j],dp[i*(m+1)+j+1])
                }
            }
        }
        var i=0,j=0,x:[String]=[],y:[String]=[],result:[(String,String)]=[]
        func flush(){
            let from=x.joined(separator:" "),to=y.joined(separator:" ")
            if valid(from,to),!result.contains(where:{$0.0==from && $0.1==to}){result.append((from,to))}
            x=[];y=[]
        }
        while i<n || j<m{
            if i<n && j<m && a[i]==b[j]{flush();i+=1;j+=1}
            else if i<n && (j==m || dp[(i+1)*(m+1)+j]>=dp[i*(m+1)+j+1]){x.append(a[i]);i+=1}
            else{y.append(b[j]);j+=1}
        }
        flush();return result
    }
    mutating func observe(identity:String,original:String,edited:String,legacyPrefix:String){
        let key="v2:"+Self.digest(identity),revision=Self.digest(edited)
        if observations?[key]==revision{
            // Recover contextual examples for previously learned edits
            // without re-creating deleted rules or duplicating evidence.
            if adaptiveExamples?[key]==nil{trainAdaptive(key:key,original:original)}
            return
        }
        let migrateLegacy=observations?[key]==nil
        if observations==nil{observations=[:]}
        let changes=Self.changes(original,edited)
        // Replace rather than accumulate earlier drafts from this same segment.
        for i in rules.indices{
            let legacy=migrateLegacy ? Self.digest(legacyPrefix+"\u{001f}"+rules[i].source+"\u{001f}"+rules[i].replacement):""
            rules[i].evidence.removeAll{$0==key || (migrateLegacy && $0==legacy)}
        }
        for (a,b) in changes{learn(a,b,evidence:key)}
        rules.removeAll{!$0.manual && $0.evidence.isEmpty}
        observations?[key]=revision
        trainAdaptive(key:key,original:original)
    }
    static func tokens(_ text:String)->[String]{text.split(whereSeparator:{$0.isWhitespace}).map(String.init)}
    static func change(_ original:String,_ edited:String)->(String,String)?{
        var a=tokens(original),b=tokens(edited)
        while !a.isEmpty && !b.isEmpty && a.first==b.first{a.removeFirst();b.removeFirst()}
        while !a.isEmpty && !b.isEmpty && a.last==b.last{a.removeLast();b.removeLast()}
        let x=a.joined(separator:" "),y=b.joined(separator:" ")
        guard !a.isEmpty,!b.isEmpty,a.count<=4,b.count<=4,x != y,x.count<=100,y.count<=100 else{return nil}
        return (x,y)
    }
    static func valid(_ a:String,_ b:String)->Bool{
        !a.isEmpty && !b.isEmpty && a != b && a.count<=100 && b.count<=100 && tokens(a).count<=4 && tokens(b).count<=4
    }
    mutating func learn(_ a:String,_ b:String,evidence:String,manual:Bool=false){
        guard Self.valid(a,b) else{return}
        if let i=rules.firstIndex(where:{$0.source==a && $0.replacement==b}){
            if manual{rules[i].manual=true;rules[i].enabled=true}
            if !evidence.isEmpty && !rules[i].evidence.contains(evidence){rules[i].evidence.append(evidence)}
        }else{
            rules.append(CorrectionRule(source:a,replacement:b,evidence:evidence.isEmpty ? []:[evidence],manual:manual))
        }
    }
    static func matchKey(_ text:String)->String{
        text.replacingOccurrences(of:"ي",with:"ی").replacingOccurrences(of:"ك",with:"ک")
            .split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").lowercased()
    }
    static func ranges(_ phrase:String,in text:String)->[Range<String.Index>]{
        let key=matchKey(phrase)
        guard !key.isEmpty else{return []}
        let pattern=key.map{c -> String in
            switch c{
            case "ی":return "[یي]"
            case "ک":return "[کك]"
            case " ":return #"\s+"#
            default:return NSRegularExpression.escapedPattern(for:String(c))
            }
        }.joined()
        let boundary=#"[\p{L}\p{M}\p{N}\u200C]"#
        guard let regex=try? NSRegularExpression(pattern:"(?<!"+boundary+")"+pattern+"(?!"+boundary+")",options:.caseInsensitive) else{return []}
        return regex.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap{Range($0.range,in:text)}
    }
    static func range(_ phrase:String,in text:String)->Range<String.Index>?{
        ranges(phrase,in:text).first
    }
    func suggestions(_ text:String,adaptive:Bool=false)->[CorrectionRule]{
        let normalized=Self.matchKey(text)
        let enabled=rules.filter{$0.enabled && ($0.manual || !$0.evidence.isEmpty)}
        let groups=Dictionary(grouping:enabled,by:{Self.matchKey($0.source)})
        var result:[CorrectionRule]=[]
        var scores:[UUID:Int]=[:],byRule:[UUID:[AdaptiveCorrectionExample]]=[:]
        if adaptive,let stored=adaptiveExamples{
            let valid=Dictionary(enabled.map{($0.id,Set($0.evidence))},uniquingKeysWith:{a,b in a.union(b)})
            for (key,examples) in stored{
                for example in examples where valid[example.ruleID]?.contains(key)==true{
                    byRule[example.ruleID,default:[]].append(example)
                }
            }
        }
        for (key,group) in groups{
            guard !key.isEmpty,normalized.contains(key) else{continue}
            let matches=group.filter{!Self.applicableRanges($0,in:text).isEmpty}
            guard !matches.isEmpty else{continue}
            if adaptive{
                for rule in group{
                    scores[rule.id]=AdaptiveCorrectionModel.support(AdaptiveCorrectionModel.features(rule.source,in:text),examples:byRule[rule.id] ?? [])
                }
            }
            if Set(group.map{$0.replacement}).count==1{
                if let rule=matches.sorted(by:Self.preferred).first{result.append(rule)}
            }else if adaptive,!group.contains(where:{$0.manual}){
                let ranked=group.sorted{(scores[$0.id] ?? 0)>(scores[$1.id] ?? 0)}
                if let winner=ranked.first,(scores[winner.id] ?? 0)>=2,
                   ranked.dropFirst().allSatisfy({(scores[$0.id] ?? 0)==0}),
                   matches.contains(where:{$0.id==winner.id}){result.append(winner)}
            }
        }
        return result.sorted{a,b in
            let x=scores[a.id] ?? 0,y=scores[b.id] ?? 0
            return x==y ? Self.preferred(a,b):x>y
        }
    }
    private static func preferred(_ a:CorrectionRule,_ b:CorrectionRule)->Bool{
        if a.manual != b.manual{return a.manual}
        if a.evidence.count != b.evidence.count{return a.evidence.count>b.evidence.count}
        if a.source.count != b.source.count{return a.source.count>b.source.count}
        return a.id.uuidString<b.id.uuidString
    }
    static func applicableRanges(_ rule:CorrectionRule,in text:String)->[Range<String.Index>]{
        ranges(rule.source,in:text).filter{String(text[$0]) != rule.replacement}
    }
}
// V2 metadata stays separate from original transcripts. Domain labels are
// explicit user choices, never guessed from confidential file names.
struct AdaptiveTrainingMetadata:Codable,Equatable{
    let domain:String
    let reviewed:Bool
    let rawDigest:String
}
struct AdaptiveDecision:Codable,Equatable{
    let segment:String
    let ruleID:UUID
    let source:String
    let replacement:String
    let domain:String
    let outcome:String // accepted, rejected, reversed
}
enum AdaptiveDomain{
    static let general="general"
    static func normalize(_ value:String)->String{
        let v=CorrectionMemory.matchKey(value)
        return v.isEmpty || v=="عمومی" ? general:String(v.prefix(80))
    }
}
enum AdaptiveV2{
    static func identity(media:String,seg:LiveSegment)->String{
        [media,String(seg.start),String(seg.end),seg.text].joined(separator:"\u{001f}")
    }
    static func key(media:String,seg:LiveSegment)->String{"v2:"+CorrectionMemory.digest(identity(media:media,seg:seg))}
    static func decisionKey(_ segment:String,_ rule:CorrectionRule)->String{
        CorrectionMemory.digest(segment+"|"+rule.id.uuidString+"|"+CorrectionMemory.matchKey(rule.source))
    }
    static func soundKey(_ value:String)->String{
        let groups=["سصث","زذضظ","تط","ح ه".replacingOccurrences(of:" ",with:""),"قغ","ا آ أ إ".replacingOccurrences(of:" ",with:"")]
        return CorrectionMemory.matchKey(value).folding(options:.diacriticInsensitive,locale:Locale(identifier:"fa")).map{c in
            if let group=groups.first(where:{$0.contains(c)}),let first=group.first{return String(first)}
            return String(c)
        }.joined()
    }
    static func distance(_ a:String,_ b:String)->Int{
        let x=Array(a),y=Array(b)
        var row=Array(0...y.count)
        for (i,c) in x.enumerated(){
            var next=[i+1]
            for (j,d) in y.enumerated(){next.append(min(next[j]+1,row[j+1]+1,row[j]+(c==d ? 0:1)))}
            row=next
        }
        return row.last ?? x.count
    }
    static func similar(_ a:String,_ b:String)->Bool{
        let x=soundKey(a),y=soundKey(b)
        guard min(x.count,y.count)>=5,max(x.count,y.count)<=100,abs(x.count-y.count)<=2,
              x.first==y.first else{return false}
        let d=distance(x,y),length=max(x.count,y.count)
        return d<=1 || (length>=12 && d<=2)
    }
    static func scope(_ rule:CorrectionRule,_ memory:CorrectionMemory)->Set<String>{
        var domains=Set(rule.evidence.map{memory.trainingMetadata?[$0]?.domain ?? AdaptiveDomain.general})
        if rule.manual{domains.insert(memory.manualDomains?[rule.id.uuidString] ?? AdaptiveDomain.general)}
        return domains
    }
    static func reviewed(_ rule:CorrectionRule,_ memory:CorrectionMemory,domain:String)->Int{
        rule.evidence.filter{key in
            guard let m=memory.trainingMetadata?[key],m.reviewed else{return false}
            return m.domain==domain || m.domain==AdaptiveDomain.general
        }.count
    }
    static func rank(_ rule:CorrectionRule,_ memory:CorrectionMemory,domain:String,feedback:[AdaptiveDecision])->Int{
        let accepted=feedback.filter{$0.ruleID==rule.id && $0.outcome=="accepted"}.count
        let rejected=feedback.filter{$0.ruleID==rule.id && $0.outcome != "accepted"}.count
        let scoped=scope(rule,memory).contains(domain) && domain != AdaptiveDomain.general
        return min(30,reviewed(rule,memory,domain:domain)*3)+(scoped ? 8:0)+(rule.manual ? 3:0)+min(10,accepted)-min(20,rejected*3)
    }
    static func suggestions(_ memory:CorrectionMemory,text:String,domain:String,segment:String,adaptive:Bool)->[CorrectionRule]{
        let domain=AdaptiveDomain.normalize(domain)
        func dismissed(_ r:CorrectionRule)->Bool{
            guard let decision=memory.decisions?[decisionKey(segment,r)],decision.domain==domain else{return false}
            return decision.outcome != "accepted"
        }
        let feedback=(memory.decisions ?? [:]).values.filter{$0.domain==domain || $0.domain==AdaptiveDomain.general}
        func allowed(_ r:CorrectionRule)->Bool{
            let d=scope(r,memory)
            return r.enabled && (d.contains(AdaptiveDomain.general) || d.contains(domain))
        }
        // Scope before running the V1 context conflict resolver; preserve general rules.
        var scoped=memory
        scoped.rules=memory.rules.filter(allowed).map{rule in
            var r=rule
            r.evidence=rule.evidence.filter{key in
                let d=memory.trainingMetadata?[key]?.domain ?? AdaptiveDomain.general
                return d==domain || d==AdaptiveDomain.general
            }
            if r.manual,let d=memory.manualDomains?[r.id.uuidString],d != domain && d != AdaptiveDomain.general{r.manual=false}
            return r
        }
        let exact=scoped.suggestions(text,adaptive:adaptive)
        if !adaptive{return exact.filter{!dismissed($0)}}
        var result=exact.filter{!dismissed($0)}
        let tokens=TimedTextAlignment.tokens(text)
        guard tokens.count<=512 else{return result}
        // Conservative spelling/sound candidates. Only reviewed evidence,
        // known context, unique replacement, and an exact range in the editor.
        let exactKeys=Set(scoped.rules.map{CorrectionMemory.matchKey($0.source)})
        let candidates=scoped.rules.filter{r in
            reviewed(r,memory,domain:domain)>=2 && !r.evidence.isEmpty &&
            CorrectionMemory.tokens(r.source).count<=3
        }
        struct Candidate{let rule:CorrectionRule;let sound:String}
        var buckets:[String:[Candidate]]=[:]
        for r in candidates{
            let sound=soundKey(r.source)
            guard let first=sound.first else{continue}
            let bucket=String(CorrectionMemory.tokens(r.source).count)+":"+String(first)+":"+String(sound.count)
            buckets[bucket,default:[]].append(Candidate(rule:r,sound:sound))
        }
        let knownTargets=Set(scoped.rules.map{CorrectionMemory.matchKey($0.replacement)})
        var fuzzy:[String:[CorrectionRule]]=[:]
        let ns=text as NSString
        for i in tokens.indices{
            for length in 1...min(3,tokens.count-i){
                let lo=tokens[i].range.location,hi=NSMaxRange(tokens[i+length-1].range)
                let surface=ns.substring(with:NSRange(location:lo,length:hi-lo))
                let key=CorrectionMemory.matchKey(surface)
                guard !exactKeys.contains(key),!knownTargets.contains(key),key.count>=5 else{continue}
                let sound=soundKey(key)
                guard let first=sound.first else{continue}
                let minLength:Int=max(5,sound.count-2)
                let maxLength:Int=max(5,sound.count+2)
                let prefix:String=String(length)+":"+String(first)+":"
                var nearby:[Candidate]=[]
                for size in minLength...maxLength{
                    let bucketKey:String=prefix+String(size)
                    if let values=buckets[bucketKey]{nearby.append(contentsOf:values)}
                }
                let matches=nearby.filter{candidate in
                    let d=distance(sound,candidate.sound)
                    return d<=1 || (max(sound.count,candidate.sound.count)>=12 && d<=2)
                }
                guard !matches.isEmpty else{continue}
                let features=AdaptiveCorrectionModel.features(surface,in:text)
                guard features.count>=2 else{continue}
                for candidate in matches{
                    let r=candidate.rule
                    guard CorrectionMemory.matchKey(r.replacement) != key,
                          CorrectionMemory.ranges(surface,in:text).count==1 else{continue}
                    let examples=r.evidence.compactMap{e -> [AdaptiveCorrectionExample]? in
                        guard let m=memory.trainingMetadata?[e],m.reviewed,(m.domain==domain || m.domain==AdaptiveDomain.general) else{return nil}
                        return memory.adaptiveExamples?[e]?.filter{$0.ruleID==r.id}
                    }.flatMap{$0}
                    guard AdaptiveCorrectionModel.support(features,examples:examples)>=2 else{continue}
                    let rejects=feedback.filter{$0.ruleID==r.id && $0.outcome != "accepted"}.count
                    let accepts=feedback.filter{$0.ruleID==r.id && $0.outcome=="accepted"}.count
                    guard rejects<=accepts else{continue}
                    var proposal=r;proposal.source=surface
                    if !dismissed(proposal){fuzzy[key,default:[]].append(proposal)}
                }
            }
        }
        var ids=Set(result.map(\.id))
        for key in fuzzy.keys.sorted(){
            guard let group=fuzzy[key],Set(group.map(\.replacement)).count==1,
                  let rule=group.sorted(by:{$0.id.uuidString<$1.id.uuidString}).first,ids.insert(rule.id).inserted else{continue}
            result.append(rule)
        }
        let exactIDs=Set(exact.map(\.id))
        return result.sorted{a,b in
            let x=(exactIDs.contains(a.id) ? 100:0)+rank(a,memory,domain:domain,feedback:feedback)
            let y=(exactIDs.contains(b.id) ? 100:0)+rank(b,memory,domain:domain,feedback:feedback)
            return x==y ? a.id.uuidString<b.id.uuidString:x>y
        }
    }
}
struct AdaptiveStoreError:LocalizedError{
    let detail:String
    var errorDescription:String?{detail}
}
final class AdaptiveSQLiteStore{
    private var db:OpaquePointer?
    private var previous:[String:Data]=[:]
    private var dataVersion:Int?
    private let encoder=JSONEncoder()
    private let decoder=JSONDecoder()
    init(_ url:URL)throws{
        var handle:OpaquePointer?
        let status=sqlite3_open_v2(url.path,&handle,SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE|SQLITE_OPEN_FULLMUTEX,nil)
        guard status==SQLITE_OK,let handle=handle else{if let h=handle{sqlite3_close(h)};throw AdaptiveStoreError(detail:"Cannot open adaptive SQLite store")}
        db=handle
        encoder.outputFormatting=[.sortedKeys]
        do{
            sqlite3_busy_timeout(handle,3000)
            try exec("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;")
            let version=try scalar("PRAGMA user_version")
            guard version==0 || version==1 else{throw AdaptiveStoreError(detail:"Unsupported adaptive database schema")}
            if version==0{
                try exec("BEGIN IMMEDIATE")
                do{
                    try exec("CREATE TABLE IF NOT EXISTS records (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL); PRAGMA user_version=1;")
                    try exec("COMMIT")
                }catch{try? exec("ROLLBACK");throw error}
            }
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        }catch{sqlite3_close(handle);db=nil;throw error}
    }
    deinit{if let db=db{sqlite3_close(db)}}
    private func fail()->AdaptiveStoreError{AdaptiveStoreError(detail:db.map{String(cString:sqlite3_errmsg($0))} ?? "Database closed")}
    private func exec(_ sql:String)throws{
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else{throw fail()}
    }
    private func statement(_ sql:String)throws->OpaquePointer{
        var st:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&st,nil)==SQLITE_OK,let st=st else{throw fail()}
        return st
    }
    private func scalar(_ sql:String)throws->Int{
        let st=try statement(sql);defer{sqlite3_finalize(st)}
        guard sqlite3_step(st)==SQLITE_ROW else{throw fail()}
        return Int(sqlite3_column_int(st,0))
    }
    private func rows()throws->[String:Data]{
        let st=try statement("SELECT key,payload FROM records");defer{sqlite3_finalize(st)}
        var result:[String:Data]=[:]
        while true{
            let status=sqlite3_step(st)
            if status==SQLITE_DONE{return result}
            guard status==SQLITE_ROW,let k=sqlite3_column_text(st,0),let b=sqlite3_column_blob(st,1) else{throw fail()}
            result[String(cString:k)]=Data(bytes:b,count:Int(sqlite3_column_bytes(st,1)))
        }
    }
    struct Header:Codable{let order:[UUID];let flags:[Bool]}
    private func encoded(_ m:CorrectionMemory)throws->[String:Data]{
        var rows:[String:Data]=[:]
        rows["header"]=try encoder.encode(Header(order:m.rules.map(\.id),flags:[m.observations != nil,m.adaptiveExamples != nil,m.trainingMetadata != nil,m.decisions != nil,m.manualDomains != nil]))
        for rule in m.rules{rows["r:"+rule.id.uuidString]=try encoder.encode(rule)}
        for (k,v) in m.observations ?? [:]{rows["o:"+k]=try encoder.encode(v)}
        for (k,v) in m.adaptiveExamples ?? [:]{rows["a:"+k]=try encoder.encode(v)}
        for (k,v) in m.trainingMetadata ?? [:]{rows["m:"+k]=try encoder.encode(v)}
        for (k,v) in m.decisions ?? [:]{rows["d:"+k]=try encoder.encode(v)}
        for (k,v) in m.manualDomains ?? [:]{rows["s:"+k]=try encoder.encode(v)}
        return rows
    }
    func load(legacy:URL?)throws->CorrectionMemory{
        try exec("BEGIN")
        let data:[String:Data]
        do{dataVersion=try scalar("PRAGMA data_version");data=try rows();try exec("COMMIT")}
        catch{try? exec("ROLLBACK");throw error}
        if data.isEmpty{
            let m:CorrectionMemory
            if let legacy=legacy,FileManager.default.fileExists(atPath:legacy.path){m=try decoder.decode(CorrectionMemory.self,from:Data(contentsOf:legacy))}
            else{m=CorrectionMemory()}
            try save(m);return m
        }
        guard let h=data["header"] else{throw AdaptiveStoreError(detail:"Missing adaptive store header")}
        let header=try decoder.decode(Header.self,from:h)
        guard header.flags.count==5,Set(header.order).count==header.order.count else{throw AdaptiveStoreError(detail:"Invalid adaptive store header")}
        var m=CorrectionMemory()
        m.rules=try header.order.map{id in
            guard let bytes=data["r:"+id.uuidString] else{throw AdaptiveStoreError(detail:"Missing rule")}
            return try decoder.decode(CorrectionRule.self,from:bytes)
        }
        func dictionary<T:Decodable>(_ prefix:String,_ type:T.Type)throws->[String:T]{
            var output:[String:T]=[:]
            for (key,value) in data where key.hasPrefix(prefix){output[String(key.dropFirst(2))]=try decoder.decode(type,from:value)}
            return output
        }
        if header.flags[0]{m.observations=try dictionary("o:",String.self)}
        if header.flags[1]{m.adaptiveExamples=try dictionary("a:",[AdaptiveCorrectionExample].self)}
        if header.flags[2]{m.trainingMetadata=try dictionary("m:",AdaptiveTrainingMetadata.self)}
        if header.flags[3]{m.decisions=try dictionary("d:",AdaptiveDecision.self)}
        if header.flags[4]{m.manualDomains=try dictionary("s:",String.self)}
        previous=data;return m
    }
    func save(_ m:CorrectionMemory)throws{
        let next=try encoded(m)
        try exec("BEGIN IMMEDIATE")
        do{
            let version=try scalar("PRAGMA data_version")
            if let previousVersion=dataVersion,version != previousVersion{throw AdaptiveStoreError(detail:"Learning database changed in another instance; reopen before saving")}
            let put=try statement("INSERT OR REPLACE INTO records(key,payload) VALUES(?,?)")
            defer{sqlite3_finalize(put)}
            let del=try statement("DELETE FROM records WHERE key=?")
            defer{sqlite3_finalize(del)}
            let transient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
            for (key,value) in next where previous[key] != value{
                sqlite3_reset(put);sqlite3_clear_bindings(put)
                guard sqlite3_bind_text(put,1,key,-1,transient)==SQLITE_OK,
                      value.withUnsafeBytes({sqlite3_bind_blob(put,2,$0.baseAddress,Int32($0.count),transient)})==SQLITE_OK,
                      sqlite3_step(put)==SQLITE_DONE else{throw fail()}
            }
            for key in previous.keys where next[key]==nil{
                sqlite3_reset(del);sqlite3_clear_bindings(del)
                guard sqlite3_bind_text(del,1,key,-1,transient)==SQLITE_OK,sqlite3_step(del)==SQLITE_DONE else{throw fail()}
            }
            try exec("COMMIT");previous=next;dataVersion=version
        }catch{try? exec("ROLLBACK");throw error}
    }
}
struct AdaptiveEvaluation:Equatable{
    var segments=0,skipped=0,correct=0,proposed=0,expected=0
    var baselineCorrect=0,baselineProposed=0
    var rawErrors=0,simulatedErrors=0,baselineErrors=0,referenceWords=0
    var rawCharacterErrors=0,simulatedCharacterErrors=0,referenceCharacters=0
    static func evaluate(_ project:TranscriptProject,memory:CorrectionMemory)->AdaptiveEvaluation{
        var report=AdaptiveEvaluation()
        let approved=Set(project.approvedIDs ?? []),excluded=Set(project.excludedIDs ?? [])
        let rawHashes=Set((memory.trainingMetadata ?? [:]).values.map(\.rawDigest))
        let feedbackKeys=Set((memory.decisions ?? [:]).values.map(\.segment))
        for seg in project.segments where approved.contains(seg.id) && !excluded.contains(seg.id){
            let key=AdaptiveV2.key(media:project.mediaPath,seg:seg)
            if memory.observations?[key] != nil || feedbackKeys.contains(key) || rawHashes.contains(CorrectionMemory.digest(CorrectionMemory.matchKey(seg.text))){report.skipped+=1;continue}
            let reference=project.edits[seg.id] ?? seg.text
            let expected=Set(CorrectionMemory.changes(seg.text,reference).map{CorrectionMemory.matchKey($0.0)+"\u{001f}"+$0.1})
            let baseline=memory.suggestions(seg.text,adaptive:true)
            let current=AdaptiveV2.suggestions(memory,text:seg.text,domain:project.correctionDomain ?? AdaptiveDomain.general,segment:key,adaptive:true)
            func pair(_ r:CorrectionRule)->String{CorrectionMemory.matchKey(r.source)+"\u{001f}"+r.replacement}
            report.segments+=1;report.expected+=expected.count
            let currentPairs=Set(current.map(pair)),baselinePairs=Set(baseline.map(pair))
            report.proposed+=currentPairs.count;report.correct+=currentPairs.intersection(expected).count
            report.baselineProposed+=baselinePairs.count;report.baselineCorrect+=baselinePairs.intersection(expected).count
            var simulated=seg.text
            for r in current{if let span=CorrectionMemory.applicableRanges(r,in:simulated).first{simulated.replaceSubrange(span,with:r.replacement)}}
            let ref=CorrectionMemory.tokens(CorrectionMemory.matchKey(reference))
            report.referenceWords+=ref.count
            report.rawErrors+=wordDistance(CorrectionMemory.tokens(CorrectionMemory.matchKey(seg.text)),ref)
            report.simulatedErrors+=wordDistance(CorrectionMemory.tokens(CorrectionMemory.matchKey(simulated)),ref)
            var baselineText=seg.text
            for r in baseline{if let span=CorrectionMemory.applicableRanges(r,in:baselineText).first{baselineText.replaceSubrange(span,with:r.replacement)}}
            report.baselineErrors+=wordDistance(CorrectionMemory.tokens(CorrectionMemory.matchKey(baselineText)),ref)
            let referenceChars=CorrectionMemory.matchKey(reference).map(String.init)
            report.referenceCharacters+=referenceChars.count
            report.rawCharacterErrors+=wordDistance(CorrectionMemory.matchKey(seg.text).map(String.init),referenceChars)
            report.simulatedCharacterErrors+=wordDistance(CorrectionMemory.matchKey(simulated).map(String.init),referenceChars)
        }
        return report
    }
    static func wordDistance(_ a:[String],_ b:[String])->Int{
        var row=Array(0...b.count)
        for (i,x) in a.enumerated(){
            var next=[i+1]
            for (j,y) in b.enumerated(){next.append(min(next[j]+1,row[j+1]+1,row[j]+(x==y ? 0:1)))}
            row=next
        }
        return row.last ?? a.count
    }
}
// Keep search ranges in the original string, including mixed-direction text.
enum TranscriptSearchMatch{
    static func expression(_ query:String)->NSRegularExpression?{
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else{return nil}
        let normalized=term.replacingOccurrences(of:"ي",with:"ی").replacingOccurrences(of:"ك",with:"ک")
        let pieces=normalized.unicodeScalars.filter{!CharacterSet.nonBaseCharacters.contains($0)}
        var atoms:[String]=[]
        for scalar in pieces{
            let c=String(scalar)
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar.value==0x200C || scalar.value==0x200D{
                if atoms.last != #"[\s\u200C\u200D]+"#{atoms.append(#"[\s\u200C\u200D]+"#)}
            }else{
                switch c{case "ی":atoms.append("[یي]");case "ک":atoms.append("[کك]");default:atoms.append(NSRegularExpression.escapedPattern(for:c))}
            }
        }
        guard !atoms.isEmpty else{return nil}
        let pattern=atoms.joined(separator:#"[\p{M}\u200C\u200D]*"#)+#"[\p{M}]*"#
        return try? NSRegularExpression(pattern:pattern,options:.caseInsensitive)
    }
    static func ranges(_ query:String,in text:String)->[Range<String.Index>]{
        guard let regex=expression(query) else{return []}
        return ranges(regex,in:text)
    }
    static func ranges(_ regex:NSRegularExpression,in text:String)->[Range<String.Index>]{
        regex.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap{Range($0.range,in:text)}
    }
    static func matches(_ query:String,in text:String)->Bool{
        query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !ranges(query,in:text).isEmpty
    }
}
struct EditorHistory{
    private(set) var undo:[String]=[]
    private(set) var redo:[String]=[]
    mutating func record(_ previous:String){
        undo.append(previous);if undo.count>200{undo.removeFirst(undo.count-200)}
        redo=[]
    }
    mutating func backward(_ current:String)->String?{
        guard let value=undo.popLast() else{return nil}
        redo.append(current);return value
    }
    mutating func forward(_ current:String)->String?{
        guard let value=redo.popLast() else{return nil}
        undo.append(current);return value
    }
}
enum TranscriptQualityHint:Hashable{
    case repetition,counting,nearDuplicate
}
enum TranscriptQuality{
    static func tokens(_ text:String)->[String]{
        // Bound diagnostic work on very long malformed segments.
        let normalized=text.prefix(4096).lowercased()
            .replacingOccurrences(of:"ي",with:"ی").replacingOccurrences(of:"ك",with:"ک")
            .replacingOccurrences(of:"‌",with:" ")
        return normalized.split{!$0.isLetter && !$0.isNumber}.prefix(256).map(String.init)
    }
    static let numberWords:[String:Int]=["صفر":0,"یک":1,"دو":2,"سه":3,"چهار":4,"پنج":5,"شش":6,"هفت":7,"هشت":8,"نه":9,"ده":10,"یازده":11,"دوازده":12,"سیزده":13,"چهارده":14,"پانزده":15,"شانزده":16,"هفده":17,"هجده":18,"نوزده":19,"بیست":20,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10]
    static func number(_ token:String)->Int?{
        if let n=numberWords[token]{return n}
        let digits=token.compactMap{$0.wholeNumberValue}
        guard !digits.isEmpty,digits.count==token.count,digits.count<=3 else{return nil}
        return digits.reduce(0){$0*10+$1}
    }
    static func within(_ words:[String])->Set<TranscriptQualityHint>{
        var hints:Set<TranscriptQualityHint>=[]
        let filtered=words.filter{$0 != "و" && $0 != "and"}
        var run=0,previous:Int?
        for word in filtered{
            if let n=number(word){
                run=previous.map{n==$0+1 ? run+1:1} ?? 1;previous=n
                if run>=6{hints.insert(.counting)}
            }else{run=0;previous=nil}
        }
        let count=filtered.count
        if count>=4{
            for size in 1...min(12,count/2){
                for i in 0...(count-2*size){
                    let repetitions=size==1 ? 4:size<=2 ? 3:2
                    guard i+size*repetitions<=count else{continue}
                    let phrase=filtered[i..<i+size]
                    if (1..<repetitions).allSatisfy({phrase.elementsEqual(filtered[i+$0*size..<i+($0+1)*size])}){
                        hints.insert(.repetition);return hints
                    }
                }
            }
        }
        return hints
    }
    static func flags(_ segments:[LiveSegment])->[String:Set<TranscriptQualityHint>]{
        var result:[String:Set<TranscriptQualityHint>]=[:]
        var prior:LiveSegment?,priorTokens:[String]=[]
        for seg in segments{
            let words=tokens(seg.text),hints=within(words)
            if !hints.isEmpty{result[seg.id,default:[]].formUnion(hints)}
            if let previous=prior,words.count>=3,words==priorTokens,
               (seg.end-seg.start<=0.2 || previous.end-previous.start<=0.2),
               seg.start<=previous.end+0.2 && previous.start<=seg.end+0.2{
                result[previous.id,default:[]].insert(.nearDuplicate)
                result[seg.id,default:[]].insert(.nearDuplicate)
            }
            prior=seg;priorTokens=words
        }
        return result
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
enum ModelStorageLocation:Equatable{
    case internalStorage,externalStorage,unknown
    init(_ isInternal:Bool?){
        switch isInternal{case true?:self = .internalStorage;case false?:self = .externalStorage;case nil:self = .unknown}
    }
    static func locate(_ file:URL?)->Self{
        guard let file=file,FileManager.default.fileExists(atPath:file.path) else{return .unknown}
        return Self((try? file.resourceValues(forKeys:[.volumeIsInternalKey]))?.volumeIsInternal)
    }
    var cacheApplicable:Bool{self != .internalStorage}
}
enum ProcessingProfile:String,CaseIterable,Identifiable{
    case light,balanced,fast
    var id:String{rawValue}
    var threads:Int{
        switch self{case .light:return 1;case .balanced:return min(2,ProcessInfo.processInfo.activeProcessorCount);case .fast:return max(1,min(8,ProcessInfo.processInfo.activeProcessorCount))}
    }
}
struct WorkspaceVisibility{
    let completed:Bool
    let busy:Bool
    let autoStarting:Bool
    let inspector:Bool
    let completedDetails:Bool
    var showCompletedToggle:Bool{completed && !busy && !autoStarting}
    var showProcessingCard:Bool{!showCompletedToggle || completedDetails}
    // All start, pause and stop actions live exclusively in the inspector.
    // Reopen the inspector to reach them, without duplicating any main action.
    var showMainAction:Bool{false}
}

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
    static var appVersion:String{Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.12.6"}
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

    static let storageName=Bundle.main.bundleIdentifier == "local.whisper.transcription.deepfilter-lab" ? "Whisper Local DeepFilter Lab":"Whisper Local"
    static let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent(storageName,isDirectory:true).path
    static let resources=Bundle.main.resourceURL!.path
    static let engine=resources+"/Engine/whisper-worker"
    static let website=URL(string:"https://whisper.imoein.com")!
    static let repository=URL(string:"https://github.com/iMoein/whisper-local")!
    static let runtime=resources+"/Engine/whisper-runtime"
    static var deepFilterReady:Bool{FileManager.default.isExecutableFile(atPath:resources+"/Engine/deep-filter")}
    static var runtimeReady:Bool{
        FileManager.default.isExecutableFile(atPath:runtime) && FileManager.default.isExecutableFile(atPath:engine)
    }
    @Published var modelDirectory=URL(fileURLWithPath:UserDefaults.standard.string(forKey:"modelDirectory") ?? root+"/Models",isDirectory:true)
    @Published var dependenciesReady=false
    static let catalog=ModelCatalog.load(Bundle.main.resourceURL!.appendingPathComponent("Models.json"))
    var catalog:[CatalogEntry]{Self.catalog}
    var ids:[String]{catalog.map(\.id)}
    var files:[String]{catalog.map(\.name)}
    var names:[String]{catalog.map(\.title)}
    var sizes:[Int64]{catalog.map(\.size)}
    @Published var modelDirectories:[String]=UserDefaults.standard.stringArray(forKey:"modelDirectories") ?? []
    @Published var modelLocations:[URL?]=Array(repeating:nil,count:Studio.catalog.count)
    private var downloadLocations:[URL?]=Array(repeating:nil,count:Studio.catalog.count)
    var downloadFolderReady:Bool{ModelPaths.exists(modelDirectory.path)}
    func canDownload(_ i:Int)->Bool{catalog.indices.contains(i) && catalog[i].obtainable && downloadLocations.indices.contains(i) && downloadLocations[i] != nil}
    var modelFoldersLocked:Bool{busy || downloadBusy || autoStarting || dialogOpen || previewActive}
    func modelAvailability(_ i:Int)->String{
        if modelReady[i]{return tr("آماده","Ready")}
        if !catalog[i].obtainable{return tr("در دسترس نیست","Unavailable")}
        if catalog[i].downloadURL==nil{return tr("نیاز به آماده‌سازی","Preparation required")}
        return tr("نیاز به دانلود","Download required")
    }
    let languageCodes=["fa","en","auto","ar","tr","de","fr","es","nl","ru","zh","ja","ko","pt","it","hi","ur","az","uk","pl","ca","sv","id","fi","vi","he","el","ms","cs","ro","da","hu","ta","no","th","hr","bg","lt","la","mi","ml","cy","sk","te","lv","bn","sr","sl","kn","et","mk","br","eu","is","hy","ne","mn","bs","kk","sq","sw","gl","mr","pa","si","km","sn","yo","so","af","oc","ka","be","tg","sd","gu","am","yi","lo","uz","fo","ht","ps","tk","nn","mt","sa","lb","my","bo","tl","mg","as","tt","haw","ln","ha","ba","jw","su","yue"]
    @Published var speechLanguage=UserDefaults.standard.string(forKey:"speechLanguage") ?? "fa" {didSet{if !captureMode{UserDefaults.standard.set(speechLanguage,forKey:"speechLanguage")}}}
    @Published var page:WorkspacePage? = .transcript
    @Published var inspectorVisible=true
    // Capture-only fixture for deterministic layout tests, not a pressure detector.
    @Published var testPressurePulse=0
    @Published var completedDetailsVisible=false
    @Published var reviewToolsVisible=true
    var workspaceVisibility:WorkspaceVisibility{
        WorkspaceVisibility(completed:state == .done,busy:busy,autoStarting:autoStarting,inspector:inspectorVisible,completedDetails:completedDetailsVisible)
    }
    @Published private(set) var processingProfile=ProcessingProfile(rawValue:UserDefaults.standard.string(forKey:"processingProfile") ?? "") ?? .balanced
    @Published private(set) var appliedProcessingProfile:ProcessingProfile?
    @Published var fastModelCache=UserDefaults.standard.bool(forKey:"fastModelCache"){didSet{if !captureMode{UserDefaults.standard.set(fastModelCache,forKey:"fastModelCache")}}}
    @Published private(set) var cachedModelBytes:Int64=0
    @Published private(set) var cacheClearing=false
    @Published private(set) var cacheBypassed=false
    @Published private(set) var startupPhase="prepare"
    @Published private(set) var startupFraction:Double?
    private var jobControlURL:URL?
    static var modelCacheURL:URL{FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("Whisper Local/VerifiedModels",isDirectory:true)}
    var selectedModelStorage:ModelStorageLocation{
        guard modelLocations.indices.contains(model),files.indices.contains(model),let folder=modelLocations[model] else{return .unknown}
        return ModelStorageLocation.locate(folder.appendingPathComponent(files[model]))
    }
    var heavyModelRisk:Bool{
        guard sizes.indices.contains(model) else{return false}
        let memory=Double(ProcessInfo.processInfo.physicalMemory)
        return Double(sizes[model])>=max(1_500_000_000,memory*0.18)
    }
    func setProcessingProfile(_ profile:ProcessingProfile){
        if let file=jobControlURL{
            do{try profile.rawValue.write(to:file,atomically:true,encoding:.utf8)}
            catch{showActionError(tr("تغییر توان پردازش ممکن نشد.","Could not change processing profile."));return}
        }
        processingProfile=profile
        if !captureMode{UserDefaults.standard.set(profile.rawValue,forKey:"processingProfile")}
    }
    private func cleanJobControl(){
        if let file=jobControlURL{try? FileManager.default.removeItem(at:file.deletingLastPathComponent())}
        jobControlURL=nil
    }
    func refreshCacheSize(){
        let urls=(try? FileManager.default.contentsOfDirectory(at:Self.modelCacheURL,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey])) ?? []
        cachedModelBytes=urls.reduce(0){sum,url in
            let name=url.lastPathComponent
            guard name.hasSuffix(".bin"),name.count==68,let a=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),a.isRegularFile==true else{return sum}
            return sum+Int64(a.fileSize ?? 0)
        }
    }
    func clearModelCache(){
        guard !busy,!autoStarting,!previewActive,!cacheClearing else{return}
        cacheClearing=true
        DispatchQueue.global(qos:.utility).async{[weak self] in
            let task=Process();let pipe=Pipe()
            task.executableURL=URL(fileURLWithPath:Self.runtime);task.arguments=["clear-model-cache"]
            task.standardOutput=pipe;task.standardError=pipe
            var success=false
            do{try task.run();_ = pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit();success=task.terminationStatus==0}catch{}
            let done=success
            DispatchQueue.main.async{[weak self] in
                guard let self=self else{return}
                self.cacheClearing=false;self.refreshCacheSize()
                if !done{self.showActionError(self.tr("پاک کردن کش ممکن نشد؛ ممکن است در حال استفاده باشد.","Could not clear the cache; it may be in use."))}
            }
        }
    }
    @Published var enhancement=AudioEnhancement.simple
    @Published private(set) var jobEnhancement=AudioEnhancement.simple
    @Published var enhancementStage=false
    @Published var enhancementFraction=0.0
    @Published var enhancementSeconds=0.0
    private var enhancementBase=0.0
    let preview=EnhancementPreviewController()
    @Published var previewOpen=false
    var previewActive:Bool{previewOpen || preview.busy}
    func closeEnhancementPreview(){if preview.busy{preview.cancel()}else{preview.dispose()}}
    var enhancementLocked:Bool{busy || autoStarting || downloadBusy || previewActive}
    var enhancementEngineReady:Bool{!enhancement.enabled || !enhancement.usesDeepFilter || Self.deepFilterReady}
    var canPreviewEnhancement:Bool{enhancementEngineReady && !enhancementLocked && !dialogOpen && audio != nil && duration>0 && enhancement.enabled && enhancement.valid && selectedReady && dependenciesReady}
    func openEnhancementPreview(){
        refresh()
        guard canPreviewEnhancement else{return}
        clearSegmentPlayback();player.pause();playing=false;preview.dispose();previewOpen=true
    }
    func enhancementProfileName(_ profile:EnhancementProfile)->String{
        switch profile{case .gentle:return tr("ملایم","Gentle");case .balanced:return tr("متعادل","Balanced");case .strong:return tr("قوی","Strong")}
    }

    @Published var playbackCaptionVisible=UserDefaults.standard.object(forKey:"playbackCaptionVisible") as? Bool ?? true {
        didSet{if !captureMode{UserDefaults.standard.set(playbackCaptionVisible,forKey:"playbackCaptionVisible")}}
    }
    @Published var reviewModeContinuous=false
    @Published var reviewFilterSelection:ReviewFilter = .all
    @Published var reviewQuery=""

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
    private var jobSignature:[String]{[audio?.path ?? "",String(model),speechLanguage,start,destination.path,modelDirectory.path,enhancement.signature]}
    var startValid:Bool{guard let x=parseStart() else{return false};return duration<=0 || x<duration}
    var canRequestStart:Bool{
        !cacheClearing && !previewActive && enhancement.valid && enhancementEngineReady && audio != nil && startValid && volumeReady && dependenciesReady && !busy && !downloadBusy && !autoStarting && (selectedReady || (!downloadBusy && !externalPartial[model] && canDownload(model)))
    }
    @discardableResult func requestStart(forceNew:Bool=false)->Bool{
        guard !previewActive else{return false}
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
    @Published private(set) var qualityHints:[String:Set<TranscriptQualityHint>]=[:]
    @Published var completed:[LiveSegment]=[]{
        didSet{
            if !oldValue.isEmpty,completed.count>=oldValue.count,completed.prefix(oldValue.count).elementsEqual(oldValue){
                let boundary=max(0,oldValue.count-1)
                let added=TranscriptQuality.flags(Array(completed.dropFirst(boundary)))
                var hints=qualityHints
                for (id,new) in added{hints[id,default:[]].formUnion(new)}
                if hints != qualityHints{qualityHints=hints}
            }else{qualityHints=TranscriptQuality.flags(completed)}
            refreshReadingSegment()
        }
    }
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
    var reviewVisibleSegments:[LiveSegment]{
        let all=reviewModeContinuous ? completed:completed+provisional
        return all.filter{seg in
            let excluded=excludedIDs.contains(seg.id)
            guard reviewFilterSelection == .excluded ? excluded:!excluded else{return false}
            return reviewFilterSelection == .excluded || TranscriptReview.matches(reviewFilterSelection,id:seg.id,edits:edits,approved:approvedIDs) || editingID==seg.id
        }
    }
    var reviewMatchingSegments:[LiveSegment]{
        reviewVisibleSegments.filter{reviewQuery.isEmpty || TranscriptSearchMatch.matches(reviewQuery,in:segmentText($0)) || editingID==$0.id}
    }
    var reviewStatusCounts:[ReviewFilter:Int]{
        let included=includedSegments
        let live=provisional.filter{!excludedIDs.contains($0.id)}
        let source=reviewModeContinuous ? included:included+live
        return [.all:source.count,.unreviewed:source.filter{!approvedIDs.contains($0.id)}.count,
                .approved:included.filter{approvedIDs.contains($0.id)}.count,
                .edited:included.filter{edits[$0.id] != nil}.count,
                .excluded:completed.filter{excludedIDs.contains($0.id)}.count]
    }
    var reviewTimeline:ReviewTimeline{
        ReviewTimeline(completed,edited:Set(edits.keys),approved:approvedIDs,excluded:excludedIDs,duration:duration,start:jobStart)
    }
    @discardableResult func navigateReview(_ seg:LiveSegment,seekToStart:Bool=true)->Bool{
        guard completed.contains(where:{$0.id==seg.id}) else{return false}
        if editingID != nil && !finishEditing(){return false}
        reviewQuery="";reviewModeContinuous=false
        reviewFilterSelection=excludedIDs.contains(seg.id) ? .excluded:.all
        if seekToStart{seek(seg.start)}
        return true
    }
    @discardableResult func selectReviewStatus(_ value:ReviewFilter)->Bool{
        if editingID != nil && !finishEditing(){return false}
        reviewFilterSelection=reviewFilterSelection==value ? .all:value
        if reviewFilterSelection == .excluded{reviewModeContinuous=false}
        return true
    }
    @discardableResult func selectReviewMode(_ continuous:Bool)->Bool{
        if continuous && editingID != nil && !finishEditing(){return false}
        if continuous && reviewFilterSelection == .excluded{reviewFilterSelection = .all}
        reviewModeContinuous=continuous
        return true
    }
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
        if correctionLearning{correctionDirty.insert(seg.id)}
        scheduleSave()
    }
    @Published private(set) var editorHistory=EditorHistory()
    private var editorInitialText:String?
    private var applyingHistory=false
    @Published private(set) var finishedSearchEditID:String?
    func undoEditor(){
        guard let id=editingID,let seg=completed.first(where:{$0.id==id}),let value=editorHistory.backward(segmentText(seg)) else{return}
        cancelEditorAutoResume();applyingHistory=true;edit(seg,value);applyingHistory=false
    }
    func redoEditor(){
        guard let id=editingID,let seg=completed.first(where:{$0.id==id}),let value=editorHistory.forward(segmentText(seg)) else{return}
        cancelEditorAutoResume();applyingHistory=true;edit(seg,value);applyingHistory=false
    }
    func finishEditing()->Bool{
        let id=editingID
        let changed=id.flatMap{key in completed.first(where:{$0.id==key})}.map{segmentText($0) != editorInitialText} ?? false
        guard saveProject(manual:false) else{return false}
        if changed,!reviewQuery.isEmpty{
            // Contextual search remains active after saving an edit.
            // Keep the chosen status filter unless it hides the edited record.
            if let id=id,!excludedIDs.contains(id),!TranscriptReview.matches(reviewFilterSelection,id:id,edits:edits,approved:approvedIDs){reviewFilterSelection = .all}
            finishedSearchEditID=id
        }
        editingID=nil
        return true
    }
    func nextEditableSegment(after id:String)->LiveSegment?{
        NextEditSegment.find(after:id,in:completed,excluded:excludedIDs)
    }
    @discardableResult func saveAndEditNext()->Bool{
        guard let id=editingID,let next=nextEditableSegment(after:id) else{return false}
        guard finishEditing() else{return false}
        cancelEditorAutoResume()
        reviewQuery="";reviewModeContinuous=false
        if reviewFilterSelection == .excluded || !TranscriptReview.matches(reviewFilterSelection,id:next.id,edits:edits,approved:approvedIDs){reviewFilterSelection = .all}
        editingID=next.id
        seekSegment(next,to:listeningRange(next).start,resume:true)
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
        if approvedIDs.contains(seg.id){approvedIDs.remove(seg.id);if lastApprovedID==seg.id{lastApprovedID=nil};if correctionLearning,edits[seg.id] != nil{correctionDirty.insert(seg.id)}}
        else{
            approvedIDs.insert(seg.id);lastApprovedID=seg.id
            if correctionLearning,edits[seg.id] != nil{
                correctionDirty.insert(seg.id)
                _=saveProject()
                return
            }
        }
        scheduleSave()
    }
    @Published var wordSelectionRequest:WordSelectionRequest?
    @Published var wordSelectionUnavailable=false
    func selectTimedWord(_ seg:LiveSegment,index:Int){
        guard editingID==seg.id,seg.validWords.indices.contains(index) else{return}
        cancelEditorAutoResume()
        let current=segmentText(seg)
        if let range=TimedTextAlignment.selection(words:seg.validWords,index:index,original:seg.text,edited:current){
            wordSelectionUnavailable=false
            wordSelectionRequest=WordSelectionRequest(segmentID:seg.id,text:current,range:range)
        }else{
            // Clear any previous selection so typing cannot accidentally
            // replace an unrelated word after an ambiguous click.
            wordSelectionUnavailable=true
            wordSelectionRequest=WordSelectionRequest(segmentID:seg.id,text:current,range:NSRange(location:(current as NSString).length,length:0))
        }
        // Pause at the selected word so typing can begin immediately.
        seekSegment(seg,to:seg.validWords[index].start,resume:false)
    }
    @Published var editingID:String?{
        didSet{
            if oldValue != editingID{
                editorPausedID=nil;editorHistory=EditorHistory();wordSelectionRequest=nil;wordSelectionUnavailable=false
                if editingID != nil{finishedSearchEditID=nil}
                editorInitialText=editingID.flatMap{id in completed.first(where:{$0.id==id})}.map{segmentText($0)}
            }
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
        // Publication captures must not include transient success/info overlays.
        // Keep real errors visible and preserve all normal app and notification QA behavior.
        if publicationCapture && kind != .error{return}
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
    @Published private(set) var recentProjects:[RecentProject]=[]
    @Published private(set) var recentScanning=false
    private var recentScanGeneration=0
    private var recentStore:URL{URL(fileURLWithPath:Self.root).appendingPathComponent("recent-projects-v1.json")}
    func persistRecentProjects(){
        guard !captureMode else{return}
        if let data=try? JSONEncoder().encode(recentProjects){
            do{try data.write(to:recentStore,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:recentStore.path)}catch{}
        }
    }
    func rememberProject(_ url:URL,finished:Bool,duration:Double){
        let path=RecentProject.canonical(url),now=Date()
        if let old=recentProjects.first,old.path==path,old.finished==finished,old.duration==duration,now.timeIntervalSince(old.date)<30{return}
        // Replace rather than merge: reopening an unfinished project must
        // retain its actual status, even if a stale index entry exists.
        recentProjects=RecentProject.merged([RecentProject(path:path,date:now,finished:finished,duration:duration)]+recentProjects.filter{$0.path != path})
        persistRecentProjects()
    }
    func refreshRecentProjects(){
        guard !captureMode else{return}
        recentScanGeneration+=1;let generation=recentScanGeneration
        let roots=[destination,FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent(Self.storageName,isDirectory:true)]
        recentScanning=true
        DispatchQueue.global(qos:.utility).async{[weak self] in
            let found=RecentProject.discover(roots)
            DispatchQueue.main.async{
                guard let self=self,self.recentScanGeneration==generation else{return}
                self.recentProjects=RecentProject.merged(self.recentProjects+found)
                self.recentScanning=false;self.persistRecentProjects()
            }
        }
    }
    func loadRecentProjects(){
        guard !captureMode else{return}
        if let data=try? Data(contentsOf:recentStore),let saved=try? JSONDecoder().decode([RecentProject].self,from:data){recentProjects=RecentProject.merged(saved)}
        refreshRecentProjects()
    }
    func openRecentProject(_ entry:RecentProject){
        guard !busy,!autoStarting,!dialogOpen else{return}
        if !loadProject(URL(fileURLWithPath:entry.path)){showActionError(saveStatus)}
    }
    // Only the explicitly selected project file can be trashed. Never
    // delete media, exports, directories, or the active project.
    @discardableResult func removeRecentProject(_ entry:RecentProject,confirmed:Bool)->Bool{
        guard confirmed,!busy,!autoStarting,!dialogOpen,recentProjects.contains(where:{$0.path==entry.path}) else{return false}
        let url=URL(fileURLWithPath:entry.path)
        guard url.lastPathComponent.hasSuffix(".whisper.json"),
              RecentProject.canonical(url)==entry.path,
              !protectedPaths().contains(where:{sameFile(url,$0)}) else{
            showActionError(tr("این پروژه فعال است یا مسیر آن معتبر نیست.","This project is active or its path is invalid."));return false
        }
        do{
            let info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true else{
                showActionError(tr("فقط فایل پروژه قابل حذف است.","Only a regular project file can be removed."));return false
            }
            try FileManager.default.trashItem(at:url,resultingItemURL:nil)
        }catch{
            showActionError(tr("انتقال پروژه به سطل زباله ناموفق بود: ","Could not move project to Trash: ")+error.localizedDescription)
            return false
        }
        recentScanGeneration+=1;recentScanning=false
        recentProjects.removeAll{$0.path==entry.path};persistRecentProjects()
        notify(.success,.action,tr("پروژه به سطل زباله منتقل شد","Project moved to Trash"),entry.title)
        return true
    }
    // A disconnected disk or missing file can be removed from the local list
    // without deleting anything. A later discovery can find it again.
    func removeMissingRecentProject(_ entry:RecentProject){
        guard !FileManager.default.fileExists(atPath:entry.path) else{return}
        recentScanGeneration+=1;recentScanning=false
        recentProjects.removeAll{$0.path==entry.path};persistRecentProjects()
    }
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
        if projectURL==nil{jobStart=parseStart() ?? 0;jobLanguage=speechLanguage;jobModelID=ids[model];jobEnhancement=enhancement}
        projectLocation=url;manualLocationChosen=true
        if saveProject(manual:true){return true}
        projectLocation=previous;manualLocationChosen=chosen
        return false
    }
    @discardableResult func resumeTranscription()->Bool{
        guard canResume,!downloadBusy,!dialogOpen,!previewActive,let audio=audio else{return false}
        let identity=mediaIdentity(audio)
        if !FileManager.default.fileExists(atPath:audio.path) || (sourceSize != nil && identity.0 != sourceSize) || (sourceModified != nil && identity.1 != sourceModified){
            showActionError(tr("فایل صوتی اصلی تغییر کرده یا در دسترس نیست؛ ادامه امن نیست.","Original media changed or is unavailable; cannot safely resume."));return false
        }
        if let id=jobModelID{guard let i=ids.firstIndex(of:id) else{showActionError(tr("مدل اصلی در کتابخانه موجود نیست.","The original model is not in this library."));return false};model=i}
        if languageCodes.contains(jobLanguage){speechLanguage=jobLanguage}
        enhancement=jobEnhancement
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
        let previous=segmentText(seg)
        guard value != previous else{return}
        if editingID==seg.id && !applyingHistory{editorHistory.record(previous)}
        approvedIDs.remove(seg.id);if lastApprovedID==seg.id{lastApprovedID=nil};lastEditedID=seg.id
        if value==seg.text{edits.removeValue(forKey:seg.id)}else{edits[seg.id]=value}
        if correctionLearning{correctionDirty.insert(seg.id);reconcileDecisions(seg,previous:previous,edited:value)}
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
            let project=TranscriptProject(schema:jobEnhancement.enabled ? 2:1,mediaPath:audio.path,duration:duration,start:jobStart,language:jobLanguage,segments:completed,edits:edits,processed:processed,finished:state == .done,elapsed:elapsed,detectedLanguage:detectedLanguage,modelID:jobModelID,lastRunPath:lastRun?.path,sourceSize:sourceSize,sourceModified:sourceModified,approvedIDs:approvedIDs.sorted(),excludedIDs:excludedIDs.sorted(),lastEditedID:lastEditedID,lastApprovedID:lastApprovedID,manualLocationChosen:manualLocationChosen,rawStemPath:stem?.path,editedTXTPath:editedTXT?.path,editedSRTPath:editedSRT?.path,enhancement:jobEnhancement,enhancementSeconds:enhancementSeconds)
            var savedProject=project;savedProject.correctionDomain=correctionDomain
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            try encoder.encode(savedProject).write(to:url,options:.atomic)
            saveFailed=false;saveStatus=tr("پروژه ذخیره شد","Project saved")
            projectSaveState = .saved;lastSavedAt=Date();projectSaveError="";notices.removeAll{$0.source == .save && $0.kind == .error}
            if manual{clearNotice(.action);notify(.success,.save,tr("پروژه ذخیره شد","Project saved"),url.lastPathComponent)}
            learnSavedCorrections()
            rememberProject(url,finished:project.finished==true,duration:duration)
            return true
        }catch{
            saveFailed=true;projectSaveError=error.localizedDescription
            saveStatus=tr("ذخیره پروژه ناموفق: ","Project save failed: ")+projectSaveError
            projectSaveState = .failed;showSaveError();return false
        }
    }
    func exportEdited(_ timed:Bool,saveAs:Bool=false){
        guard !dialogOpen,!completed.isEmpty else{return}
        let previous=timed ? editedSRT:editedTXT
        if !saveAs{
            if let previous=previous,FileManager.default.fileExists(atPath:previous.deletingLastPathComponent().path){
                writeEditedExport(timed,to:previous);return
            }
            // The common export action produces a real file beside the saved
            // project. Never overwrite an unrelated file on the first export.
            let folder=projectURL?.deletingLastPathComponent() ?? destination
            let base=projectURL.map{String($0.lastPathComponent.dropLast(".whisper.json".count))} ?? audio?.deletingPathExtension().lastPathComponent ?? "Transcript"
            let ext=timed ? "srt":"txt"
            let fm=FileManager.default
            var url=folder.appendingPathComponent(base+"-edited."+ext)
            if fm.fileExists(atPath:url.path) || protectedPaths().contains(where:{sameFile(url,$0)}){
                url=folder.appendingPathComponent(base+"-edited-"+UUID().uuidString.prefix(8)+"."+ext)
            }
            writeEditedExport(timed,to:url,replaceExisting:false);return
        }
        let panel=NSSavePanel();panel.canCreateDirectories=true;panel.directoryURL=previous?.deletingLastPathComponent() ?? projectURL?.deletingLastPathComponent() ?? destination
        // SRT is UTF-8 text, but a .plainText fallback can force a .txt suffix.
        // Leave the native SRT panel unrestricted and enforce the extension on write.
        panel.allowedContentTypes=timed ? []:[.plainText]
        panel.allowsOtherFileTypes=timed
        panel.isExtensionHidden=false
        panel.canSelectHiddenExtension=true
        panel.nameFieldStringValue=previous?.lastPathComponent ?? ((audio?.deletingPathExtension().lastPathComponent ?? "Transcript")+"-edited."+(timed ? "srt":"txt"))
        panel.title=timed ? tr("ذخیره زیرنویس SRT","Save SRT subtitles"):tr("ذخیره متن TXT","Save TXT transcript")
        panel.message=timed ? tr("زیرنویس ویرایش‌شده با زمان‌های اصلی ذخیره می‌شود.","Save edited subtitles with original timestamps."):tr("متن یکپارچه ویرایش‌شده به‌صورت UTF-8 ذخیره می‌شود.","Save the edited continuous transcript as UTF-8.")
        choosePanel(panel){[weak self] url in self?.writeEditedExport(timed,to:url)}
    }
    func writeEditedExport(_ timed:Bool,to url:URL,replaceExisting:Bool=true){
        let other=timed ? editedTXT:editedSRT
        guard !protectedPaths().contains(where:{sameFile(url,$0)}),!(other.map{sameFile(url,$0)} ?? false),url.pathExtension.lowercased()==(timed ? "srt":"txt") else{notify(.error,.export,tr("خروجی ذخیره نشد","Export not saved"),tr("برای حفظ فایل اصلی، نام دیگری برای خروجی انتخاب کنید.","Choose a different filename to preserve the original."));return}
        do{
            let text=timed ? TranscriptExport.subtitles(includedSegments,edits):TranscriptExport.clean(includedSegments,edits)
            if replaceExisting{try text.write(to:url,atomically:true,encoding:.utf8)}
            else{try Data(text.utf8).write(to:url,options:.withoutOverwriting)}
            if timed{editedSRT=url}else{editedTXT=url}
            let saved=saveProject()
            if saved{notify(.success,.export,tr("خروجی ذخیره شد","Export saved"),url.path)}
            else{notify(.error,.export,tr("خروجی ذخیره شد؛ پروژه ذخیره نشد","Export saved; project not saved"),url.path+"\n"+saveStatus)}
        }catch{notify(.error,.export,tr("خروجی ذخیره نشد","Export not saved"),error.localizedDescription)}
    }
    var existingEditedExports:[URL]{
        [editedTXT,editedSRT].compactMap{$0}.filter{ModelPaths.fileSize($0) != nil}
    }
    func revealEditedExports(){
        let files=existingEditedExports
        guard !files.isEmpty else{showActionError(tr("ابتدا خروجی TXT یا SRT را ذخیره کنید.","Save a TXT or SRT export first."));return}
        NSWorkspace.shared.activateFileViewerSelecting(files)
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
        guard !busy,!autoStarting,!previewActive,saveProject() else{return false}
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
            correctionDomain=AdaptiveDomain.normalize(project.correctionDomain ?? AdaptiveDomain.general)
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
            jobEnhancement=project.enhancement ?? .simple;enhancement=jobEnhancement;enhancementSeconds=project.enhancementSeconds ?? 0
            if let id=project.modelID,let i=ids.firstIndex(of:id){model=i}
            if languageCodes.contains(project.language){speechLanguage=project.language}
            lastRun=project.lastRunPath.map{URL(fileURLWithPath:$0)} ?? (project.manualLocationChosen==nil ? stem:nil)
            elapsed=project.elapsed ?? 0;detectedLanguage=project.detectedLanguage ?? (completed.last?.language ?? "")
            processed=min(sourceLength,max(0,project.processed ?? ((completed.map(\.end).max() ?? jobStart)-jobStart)))
            progress=sourceLength>0 ? min(100,processed/sourceLength*100):0
            state = project.finished==true ? .done:.stopped; if state == .done{progress=100};saveFailed=false;saveStatus=tr("پروژه برای ویرایش باز شد","Project reopened for editing");projectSaveState = .saved;lastSavedAt=nil
            if correctionLearning{correctionDirty.formUnion(edits.keys);learnSavedCorrections()}
            rememberProject(url,finished:project.finished==true,duration:duration)
            clearNotice(.action);notify(.success,.action,tr("پروژه باز شد","Project opened"),url.lastPathComponent);return true
        }catch{
            saveFailed=true
            let detail:String
            switch error{
            case ProjectValidationError.extensionMismatch:detail=tr("پسوند فایل پروژه باید whisper.json باشد.","Expected a .whisper.json project.")
            case ProjectValidationError.unsupportedSchema:detail=tr("نسخه ساختار پروژه پشتیبانی نمی‌شود.","Unsupported project schema.")
            case ProjectValidationError.invalidTimeline:detail=tr("مدت فایل یا زمان شروع پروژه نامعتبر است.","Invalid project duration or start time.")
            case ProjectValidationError.duplicateIDs:detail=tr("شناسه تکراری در قطعات پروژه وجود دارد.","Duplicate segment identifiers.")
            case ProjectValidationError.invalidSegment(let index):detail=tr("زمان‌بندی قطعه شماره ","Invalid timing in segment ")+String(index)
            case ProjectValidationError.invalidEnhancement:detail=tr("تنظیمات یا نسخه موتور بهبود صدا پشتیبانی نمی‌شود.","Unsupported audio enhancement settings or engine version.")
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
    @Published var autoResumeEditor=UserDefaults.standard.object(forKey:"autoResumeEditor") as? Bool ?? true {
        didSet{if !captureMode{UserDefaults.standard.set(autoResumeEditor,forKey:"autoResumeEditor")};if !autoResumeEditor{editorPausedID=nil}}
    }
    static func clampedEditorRewind(_ value:Int)->Int{max(0,min(30,value))}
    @Published var editorRewindSeconds=Studio.clampedEditorRewind(UserDefaults.standard.object(forKey:"editorRewindSeconds") as? Int ?? 5){
        didSet{
            let clamped=Self.clampedEditorRewind(editorRewindSeconds)
            if clamped != editorRewindSeconds{editorRewindSeconds=clamped}
            if !captureMode{UserDefaults.standard.set(clamped,forKey:"editorRewindSeconds")}
        }
    }
    @Published var showOriginalWordTiming=UserDefaults.standard.object(forKey:"showOriginalWordTiming") as? Bool ?? true{
        didSet{if !captureMode{UserDefaults.standard.set(showOriginalWordTiming,forKey:"showOriginalWordTiming")}}
    }
    private var editorPausedID:String?
    func cancelEditorAutoResume(){editorPausedID=nil}
    func editorResumeTarget(_ seg:LiveSegment)->Double{
        max(segmentBounds(seg).0,playbackTime-Double(Self.clampedEditorRewind(editorRewindSeconds)))
    }
    // Both controls observe the same transport, including continuous playback
    // initiated by the main player. A segment ID describes a bounded session,
    // not whether the current audio clock belongs to the segment.
    func positionInSegment(_ seg:LiveSegment)->Double?{
        let bounds=segmentBounds(seg)
        guard bounds.1>bounds.0,playbackTime>=bounds.0,playbackTime<=bounds.1 else{return nil}
        return max(0,min(bounds.1-bounds.0,playbackTime-bounds.0))
    }
    func isPlayingSegment(_ seg:LiveSegment)->Bool{
        guard playing else{return false}
        // With overlapping timestamps, an explicitly selected segment owns
        // playback. Never display Pause on two different rows simultaneously.
        if let id=activeSegmentID{return id==seg.id}
        if let id=editingID,let editing=completed.first(where:{$0.id==id}),listeningRange(editing).contains(playbackTime){return id==seg.id}
        return readingSegmentID==seg.id
    }
    func miniPlayerPosition(_ seg:LiveSegment)->Double{positionInSegment(seg) ?? 0}
    func pausePlayback(){
        cancelEditorAutoResume()
        player.pause();playing=false
        if !segmentSeeking{
            let now=player.currentTime().seconds
            if now.isFinite{playbackTime=max(0,min(duration>0 ? duration:now,now))}
        }
    }
    func scrubEditor(_ seg:LiveSegment,relative:Double,resume:Bool){
        guard relative.isFinite,editingID==seg.id else{return}
        cancelEditorAutoResume()
        seekSegment(seg,to:segmentBounds(seg).0+relative,resume:resume)
    }
    // Destructive commands from the UI must be explicitly confirmed.
    func performSegmentChange(_ seg:LiveSegment,restoreRaw:Bool,confirmed:Bool){
        guard confirmed,completed.contains(where:{$0.id==seg.id}) else{return}
        cancelEditorAutoResume()
        if restoreRaw{edit(seg,seg.text)}
        else if !excludedIDs.contains(seg.id){toggleExclusion(seg)}
    }
    @Published var correctionLearning=UserDefaults.standard.object(forKey:"correctionLearning") as? Bool ?? true{
        didSet{if !captureMode{UserDefaults.standard.set(correctionLearning,forKey:"correctionLearning")};if !correctionLearning{correctionDirty.removeAll();pendingAdaptiveDecisions.removeAll();correctionSuggestionCache=nil}}
    }
    @Published var correctionSuggestionsEnabled=UserDefaults.standard.object(forKey:"correctionSuggestionsEnabled") as? Bool ?? true{
        didSet{if !captureMode{UserDefaults.standard.set(correctionSuggestionsEnabled,forKey:"correctionSuggestionsEnabled")}}
    }
    private var correctionDirty=Set<String>()
    @Published var correctionDomain=AdaptiveDomain.general{didSet{correctionSuggestionCache=nil}}
    @Published var adaptiveEvaluation:AdaptiveEvaluation?
    @Published var adaptiveEvaluating=false
    @Published var adaptiveEvaluationError=""
    private var adaptiveStore:AdaptiveSQLiteStore?
    @Published private var pendingAdaptiveDecisions:[String:AdaptiveDecision]=[:]
    func setCorrectionDomain(_ value:String){
        guard audio != nil else{return}
        correctionDomain=AdaptiveDomain.normalize(value)
        if correctionLearning{correctionDirty.formUnion(edits.keys)}
        _=saveProject()
    }
    func evaluateAdaptiveProject(){
        guard !adaptiveEvaluating else{return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.canChooseFiles=true;panel.allowsMultipleSelection=false
        choosePanel(panel){[weak self] url in
            guard let self=self else{return}
            self.adaptiveEvaluation=nil;self.adaptiveEvaluationError="";self.adaptiveEvaluating=true
            let memory=self.correctionMemory
            DispatchQueue.global(qos:.utility).async{
                do{
                    guard url.lastPathComponent.hasSuffix(".whisper.json") else{throw AdaptiveStoreError(detail:"Expected .whisper.json")}
                    let project=try JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:url))
                    _=try ProjectValidation.canonicalDuration(project)
                    let result=AdaptiveEvaluation.evaluate(project,memory:memory)
                    DispatchQueue.main.async{self.adaptiveEvaluation=result;self.adaptiveEvaluating=false}
                }catch{DispatchQueue.main.async{self.adaptiveEvaluationError=error.localizedDescription;self.adaptiveEvaluating=false}}
            }
        }
    }
    func decisionSegment(_ seg:LiveSegment)->String{
        AdaptiveV2.key(media:audio?.path ?? "",seg:seg)
    }
    func recordDecision(_ rule:CorrectionRule,seg:LiveSegment,outcome:String){
        guard correctionLearning else{return}
        let key=decisionSegment(seg)
        pendingAdaptiveDecisions[AdaptiveV2.decisionKey(key,rule)]=AdaptiveDecision(segment:key,ruleID:rule.id,source:rule.source,replacement:rule.replacement,domain:correctionDomain,outcome:outcome)
        correctionSuggestionCache=nil
    }
    func rejectCorrection(_ rule:CorrectionRule,to seg:LiveSegment){
        guard editingID==seg.id,correctionLearning,suggestionsForEditor(seg).contains(rule) else{return}
        recordDecision(rule,seg:seg,outcome:"rejected")
        _=saveProject()
    }
    func reconcileDecisions(_ seg:LiveSegment,previous:String,edited:String){
        guard correctionLearning else{return}
        let key=decisionSegment(seg)
        let known=(correctionMemory.decisions ?? [:]).merging(pendingAdaptiveDecisions){_,new in new}
        for (id,d) in known where d.segment==key && d.outcome != "rejected"{
            let oldTarget=CorrectionMemory.ranges(d.replacement,in:previous).count
            let newTarget=CorrectionMemory.ranges(d.replacement,in:edited).count
            let oldSource=CorrectionMemory.ranges(d.source,in:previous).count
            let newSource=CorrectionMemory.ranges(d.source,in:edited).count
            let outcome=d.outcome=="accepted" && newTarget<oldTarget && newSource>oldSource ? "reversed":d.outcome=="reversed" && applyingHistory && newTarget>oldTarget && newSource<oldSource ? "accepted":d.outcome
            if outcome != d.outcome{
                correctionSuggestionCache=nil
                pendingAdaptiveDecisions[id]=AdaptiveDecision(segment:d.segment,ruleID:d.ruleID,source:d.source,replacement:d.replacement,domain:d.domain,outcome:outcome)
            }
        }
    }
    @Published var correctionMemory=CorrectionMemory(){didSet{correctionSuggestionCache=nil}}
    @Published var adaptiveSuggestionsEnabled=UserDefaults.standard.object(forKey:"adaptiveSuggestionsEnabled") as? Bool ?? true{
        didSet{correctionSuggestionCache=nil;if !captureMode{UserDefaults.standard.set(adaptiveSuggestionsEnabled,forKey:"adaptiveSuggestionsEnabled")}}
    }
    private var correctionSuggestionCache:(text:String,segment:String,rules:[CorrectionRule])?
    func suggestionsForEditor(_ seg:LiveSegment)->[CorrectionRule]{
        guard correctionSuggestionsEnabled,!excludedIDs.contains(seg.id) else{return []}
        let text=segmentText(seg)
        let key=decisionSegment(seg)
        if let cache=correctionSuggestionCache,cache.text==text,cache.segment==key{return cache.rules}
        var memory=correctionMemory
        if !pendingAdaptiveDecisions.isEmpty{memory.decisions=(memory.decisions ?? [:]).merging(pendingAdaptiveDecisions){_,new in new}}
        let rules=AdaptiveV2.suggestions(memory,text:text,domain:correctionDomain,segment:key,adaptive:adaptiveSuggestionsEnabled)
        correctionSuggestionCache=(text,key,rules)
        return rules
    }
    @Published var correctionError=""
    private var correctionFile:URL{URL(fileURLWithPath:Self.root).appendingPathComponent("correction-memory-v1.json")}
    func loadCorrections(){
        guard !captureMode else{return}
        do{
            let url=URL(fileURLWithPath:Self.root).appendingPathComponent("adaptive-memory-v2.sqlite3")
            let store=try AdaptiveSQLiteStore(url)
            correctionMemory=try store.load(legacy:correctionFile);adaptiveStore=store
        }catch{correctionError=tr("خواندن حافظه یادگیری ناموفق بود؛ داده‌های قبلی محفوظ‌اند. ","Could not load learning memory; previous data preserved. ")+error.localizedDescription}
    }
    func updateCorrections(_ input:CorrectionMemory){
        guard correctionError.isEmpty else{return}
        var memory=input
        let valid=Dictionary(memory.rules.map{($0.id,Set($0.evidence))},uniquingKeysWith:{a,b in a.union(b)})
        if let examples=memory.adaptiveExamples{
            memory.adaptiveExamples=examples.compactMapValues{_ in []}
            for (key,items) in examples{
                let kept=items.filter{valid[$0.ruleID]?.contains(key)==true}
                if kept.isEmpty{memory.adaptiveExamples?.removeValue(forKey:key)}else{memory.adaptiveExamples?[key]=kept}
            }
        }
        if let domains=memory.manualDomains{
            let ids=Set(memory.rules.filter(\.manual).map{$0.id.uuidString})
            memory.manualDomains=domains.filter{ids.contains($0.key)}
        }
        if captureMode{correctionMemory=memory;return}
        do{
            guard let store=adaptiveStore else{throw AdaptiveStoreError(detail:"Adaptive store unavailable")}
            try store.save(memory);correctionMemory=memory
        }catch{correctionError=error.localizedDescription}
    }
    func learnSavedCorrections(){
        guard correctionLearning,(!correctionDirty.isEmpty || !pendingAdaptiveDecisions.isEmpty),let media=audio,correctionError.isEmpty else{return}
        var memory=correctionMemory
        for seg in completed where correctionDirty.contains(seg.id){
            let identity=AdaptiveV2.identity(media:media.path,seg:seg)
            let key=AdaptiveV2.key(media:media.path,seg:seg)
            let edited=excludedIDs.contains(seg.id) ? seg.text:(edits[seg.id] ?? seg.text)
            memory.observe(identity:identity,original:seg.text,edited:edited,legacyPrefix:identity)
            if memory.trainingMetadata==nil{memory.trainingMetadata=[:]}
            memory.trainingMetadata?[key]=AdaptiveTrainingMetadata(domain:correctionDomain,reviewed:approvedIDs.contains(seg.id) && !excludedIDs.contains(seg.id),rawDigest:CorrectionMemory.digest(CorrectionMemory.matchKey(seg.text)))
        }
        if !pendingAdaptiveDecisions.isEmpty{memory.decisions=(memory.decisions ?? [:]).merging(pendingAdaptiveDecisions){_,new in new}}
        if memory.rules != correctionMemory.rules || memory.observations != correctionMemory.observations || memory.adaptiveExamples != correctionMemory.adaptiveExamples || memory.trainingMetadata != correctionMemory.trainingMetadata || memory.decisions != correctionMemory.decisions{updateCorrections(memory)}
        if correctionError.isEmpty{correctionDirty.removeAll();pendingAdaptiveDecisions.removeAll()}
    }
    func importCurrentCorrections(){
        guard correctionLearning,!edits.isEmpty else{return}
        correctionDirty.formUnion(edits.keys)
        _=saveProject()
    }
    func correctionFeedback(_ seg:LiveSegment)->String?{
        guard correctionLearning,!excludedIDs.contains(seg.id),let edited=edits[seg.id] else{return nil}
        let count=CorrectionMemory.changes(seg.text,edited).count
        guard count>0 else{return nil}
        if !correctionError.isEmpty{return tr("ذخیره فرهنگ اصلاحات ناموفق است.","Dictionary could not be saved.")}
        return correctionDirty.contains(seg.id) ? tr("اصلاح قابل یادگیری؛ پس از ذخیره ثبت می‌شود.","Correction detected; learned after saving.") : tr("اصلاحات ذخیره‌شده برای یادگیری بررسی شدند.","Saved corrections processed for learning.")
    }
    func applyCorrection(_ rule:CorrectionRule,to seg:LiveSegment){
        let text=segmentText(seg)
        guard editingID==seg.id,correctionSuggestionsEnabled,!excludedIDs.contains(seg.id),
              let current=suggestionsForEditor(seg).first(where:{$0.id==rule.id}),
              current==rule,let range=CorrectionMemory.applicableRanges(current,in:text).first else{return}
        var revised=text;revised.replaceSubrange(range,with:rule.replacement)
        edit(seg,revised);recordDecision(rule,seg:seg,outcome:"accepted")
    }
    func resumeAfterEditorClick(_ seg:LiveSegment){
        guard autoResumeEditor,pauseOnEditorClick,editorPausedID==seg.id,editingID==seg.id,!playing,audio != nil,page == .transcript,!dialogOpen else{return}
        editorPausedID=nil
        seekSegment(seg,to:editorResumeTarget(seg),resume:true)
    }
    @Published var loopWhileEditing=UserDefaults.standard.object(forKey:"loopWhileEditing") as? Bool ?? true {
        didSet{if !captureMode{UserDefaults.standard.set(loopWhileEditing,forKey:"loopWhileEditing")}}
    }
    @Published var pauseOnEditorClick=UserDefaults.standard.object(forKey:"pauseOnEditorClick") as? Bool ?? true {
        didSet{if !captureMode{UserDefaults.standard.set(pauseOnEditorClick,forKey:"pauseOnEditorClick")};if !pauseOnEditorClick{editorPausedID=nil}}
    }
    static let playbackRates:[Float]=[0.5,0.75,1,1.25,1.5,2]
    static func rateLabel(_ rate:Float)->String{String(format:"%g",Double(rate))+"×"}
    @Published var playbackSpeed:Float=1
    @Published var volume:Float=1
    @Published var waveform:[Float]=[]
    @Published var waveformLoading=false
    private var waveformToken=UUID()
    private var waveformProcess:Process?
    func changeSpeed(_ rate:Float){guard Self.playbackRates.contains(rate) else{return};playbackSpeed=rate;if playing && !segmentSeeking{player.rate=rate}}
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
        correctionDirty.removeAll();pendingAdaptiveDecisions.removeAll();correctionDomain=AdaptiveDomain.general
        saveWork?.cancel();saveWork=nil;projectSaveState = .none;lastSavedAt=nil;projectSaveError="";clearNotice(.save);clearNotice(.action);clearNotice(.playback);clearNotice(.transcription);clearNotice(.export);edits=[:];approvedIDs=[];excludedIDs=[];lastEditedID=nil;lastApprovedID=nil;editedTXT=nil;editedSRT=nil;readingSegmentID=nil;editingID=nil;saveStatus="";saveFailed=false;completed=[];provisional=[];processed=0;processingSeconds=0;detectedLanguage="";jobLanguage="";jobStart=0;jobEnhancement = .simple;enhancementSeconds=0;enhancementStage=false;enhancementFraction=0
    }
    func copyTranscript(){
        guard !completed.isEmpty else{return}
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(TranscriptExport.clean(includedSegments,edits),forType:.string){notify(.success,.action,tr("متن کپی شد","Transcript copied"))}else{showActionError(tr("کپی متن انجام نشد.","Could not copy the transcript."))}
    }
    func clearSegmentPlayback(){
        editorPausedID=nil
        playbackGeneration+=1;playbackLimit=nil;playbackSegment=nil;segmentSeeking=false;activeSegmentID=nil
        if let observer=boundaryObserver{player.removeTimeObserver(observer);boundaryObserver=nil}
    }
    func listeningRange(_ seg:LiveSegment)->SegmentListeningRange{
        // Normal segments do not allocate or scan the transcript.
        let raw=SegmentListeningRange.resolve(seg,neighbors:[],mediaDuration:duration)
        guard raw.estimated else{return raw}
        return SegmentListeningRange.resolve(seg,neighbors:completed+provisional,mediaDuration:duration)
    }
    func segmentBounds(_ seg:LiveSegment)->(Double,Double){
        let range=listeningRange(seg)
        return (range.start,range.end)
    }
    func atSegmentEnd(){
        guard let seg=playbackSegment,!segmentSeeking,playing else{return}
        if editingID==seg.id && loopWhileEditing{
            seekSegment(seg,to:segmentBounds(seg).0,resume:true)
        }else{
            seekTransport(to:playbackLimit ?? segmentBounds(seg).1,segment:nil,resume:false)
        }
    }
    // A generation guards BOTH continuous and bounded seeks. AVPlayer may
    // complete an older seek after a user has already switched controls.
    private func seekTransport(to time:Double,segment:LiveSegment?,resume:Bool){
        guard audio != nil,time.isFinite else{return}
        clearSegmentPlayback();player.pause()
        let generation=playbackGeneration
        playbackSegment=segment;activeSegmentID=segment?.id
        playbackLimit=segment.map{segmentBounds($0).1}
        segmentSeeking=true;playing=resume;playbackTime=time
        player.seek(to:CMTime(seconds:time,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero){[weak self] ok in
            DispatchQueue.main.async{
                guard let self=self,self.playbackGeneration==generation else{return}
                self.segmentSeeking=false
                guard ok,self.player.currentItem?.status != .failed else{
                    self.playing=false;self.clearSegmentPlayback()
                    if self.player.currentItem?.status == .failed{
                        self.notify(.error,.playback,self.tr("پخش صوت ناموفق بود","Playback failed"),self.tr("پخش این فایل در پلیر ممکن نیست.","This media cannot be played in the player."))
                    }
                    return
                }
                if let end=self.playbackLimit{
                    self.boundaryObserver=self.player.addBoundaryTimeObserver(forTimes:[NSValue(time:CMTime(seconds:end,preferredTimescale:600))],queue:.main){[weak self] in
                        guard let self=self,self.playbackGeneration==generation else{return}
                        self.atSegmentEnd()
                    }
                }
                if self.playing{self.player.playImmediately(atRate:self.playbackSpeed)}
            }
        }
    }
    func seekSegment(_ seg:LiveSegment,to seconds:Double,resume:Bool){
        guard audio != nil,seconds.isFinite else{return}
        let bounds=segmentBounds(seg)
        guard bounds.1>bounds.0 else{return}
        let time=max(bounds.0,min(seconds,max(bounds.0,bounds.1-0.04)))
        seekTransport(to:time,segment:seg,resume:resume)
    }
    func playSegment(_ seg:LiveSegment){
        cancelEditorAutoResume()
        guard audio != nil else{return}
        if isPlayingSegment(seg){
            pausePlayback()
            return
        }
        let bounds=segmentBounds(seg)
        let position=positionInSegment(seg)
        // When main playback is already inside this segment, resume exactly
        // there. At its end, or outside it, start from the segment beginning.
        let time=position != nil && playbackTime<bounds.1-0.04 ? playbackTime:bounds.0
        seekSegment(seg,to:time,resume:true)
    }
    // Pause on pointer interaction only, not automatic focus, typing or redraw.
    // Keep an in-flight segment seek paused and retain its playback boundary.
    func pauseForEditorClick(_ seg:LiveSegment){
        guard pauseOnEditorClick,editingID==seg.id,playing,audio != nil else{return}
        if activeSegmentID==seg.id{playSegment(seg);editorPausedID=seg.id;return}
        let observed=segmentSeeking ? playbackTime:player.currentTime().seconds
        let now=observed.isFinite ? observed:playbackTime
        let bounds=segmentBounds(seg)
        if now>=bounds.0 && now<bounds.1{
            seekSegment(seg,to:now,resume:false);editorPausedID=seg.id
        }else{
            player.pause();playing=false;clearSegmentPlayback()
            playbackTime=max(0,min(duration,now))
        }
    }
    func skipSegment(_ seg:LiveSegment,_ delta:Double){
        let pos=segmentBounds(seg).0+(positionInSegment(seg) ?? 0)
        let resume=playing
        seekSegment(seg,to:pos+delta,resume:resume)
    }
    func seek(_ seconds:Double){
        guard audio != nil,seconds.isFinite else{return}
        // Main waveform and ±10 seconds always address the full file.
        let time=max(0,min(seconds,duration>0 ? duration:seconds))
        seekTransport(to:time,segment:nil,resume:playing && (duration<=0 || time<duration))
    }
    func handlePlaybackShortcut(_ event:NSEvent,textEditing:Bool)->Bool{
        guard audio != nil,(page ?? .transcript) == .transcript,!dialogOpen,!previewOpen,!previewActive,
              let action=PlaybackShortcut.action(key:event.keyCode,flags:event.modifierFlags,textEditing:textEditing) else{return false}
        cancelEditorAutoResume()
        if let seg=completed.first(where:{$0.id==editingID}){
            switch action{case .toggle:playSegment(seg);case .back:skipSegment(seg,-3);case .forward:skipSegment(seg,3)}
        }else{
            switch action{case .toggle:togglePlayback();case .back:seek(playbackTime-3);case .forward:seek(playbackTime+3)}
        }
        return true
    }
    func togglePlayback(){
        cancelEditorAutoResume()
        guard audio != nil else{return}
        if playing{pausePlayback();return}
        // The main play button resumes the shared current session; a main
        // waveform seek explicitly switches back to whole-file playback.
        // An in-flight seek already owns the target; change only the intent.
        if segmentSeeking{playing=true;return}
        if let seg=playbackSegment{playSegment(seg);return}
        if duration>0 && playbackTime>=duration{seekTransport(to:0,segment:nil,resume:true)}
        else{playing=true;player.playImmediately(atRate:playbackSpeed)}
    }
    @Published var partialBytes:[Int64]=Array(repeating:0,count:Studio.catalog.count)
    @Published var externalPartial=Array(repeating:false,count:Studio.catalog.count)
    @Published var downloading:Int?
    @Published var downloadState=""
    @Published var downloadError=""
    private var downloadProc:Process?
    private var downloadBuffer=Data()
    private var pauseRequested=false
    let captureMode=CommandLine.arguments.contains("--capture-ui")
    var publicationCapture:Bool{captureMode && CommandLine.arguments.contains("--capture-publication")}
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
    @Published var destination=URL(fileURLWithPath:UserDefaults.standard.string(forKey:"outputDirectory") ?? FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent(Studio.storageName,isDirectory:true).path,isDirectory:true)
    @Published var start="00:00:00"
    @Published var state:JobState = .idle{
        didSet{if oldValue != state{completedDetailsVisible=false}}
    }
    @Published var progress=0.0
    @Published var error=""
    @Published var stem:URL?
    @Published var modelReady=Array(repeating:false,count:Studio.catalog.count)
    @Published var downloadBytes:Int64=0
    @Published var transferReceived:Int64=0
    @Published var transferTotal:Int64=0
    @Published var preparationFraction:Double?=nil
    var transferFraction:Double{transferTotal>0 ? min(1,max(0,Double(transferReceived)/Double(transferTotal))):0}
    var preparingModel:Bool{downloadState=="PREPARING" || downloadState=="VERIFYING"}
    @Published var volumeReady=true
    @Published var elapsed=0.0
    @Published var lastLog=""
    private var runtimeFailure=""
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
            guard let self=self,let item=notification.object as? AVPlayerItem,item === self.player.currentItem,!self.segmentSeeking else{return}
            if let end=self.playbackLimit,self.player.currentTime().seconds>=end-0.1{self.atSegmentEnd()}
            else if self.playbackLimit==nil{self.playing=false;if self.duration>0{self.playbackTime=self.duration}}
        }
        modelDirectory=URL(fileURLWithPath:ModelPaths.canonical(modelDirectory.path),isDirectory:true)
        modelDirectories=ModelPaths.unique([modelDirectory.path]+modelDirectories)
        loadCorrections()
        loadRecentProjects()
        refreshCacheSize()
        refresh()
        timer=Timer.publish(every:1.5,on:.main,in:.common).autoconnect().sink{[weak self] _ in self?.refresh()}
    }
    func tr(_ f:String,_ e:String)->String{fa ? f:e}
    func refresh(){
        let folders=ModelPaths.candidates(modelDirectories)
        dependenciesReady=Self.runtimeReady
        volumeReady=dependenciesReady && !folders.isEmpty
        let locations=catalog.map{ModelPaths.resolve($0,in:folders)}
        let ready=locations.map{$0 != nil}
        let ext=catalog.map{ModelPaths.partial($0,in:folders,suffix:".part")}
        let external=ext.map{$0 != nil}
        let partial=catalog.map{ModelPaths.partial($0,in:folders,suffix:".download.part")}
        let recipes=catalog.map{entry -> (URL,Int64)? in
            guard entry.downloadURL==nil,let recipe=entry.preparation else{return nil}
            return folders.compactMap{f -> (URL,Int64)? in
                let c=f.appendingPathComponent(".whisper-preparation").appendingPathComponent(entry.id)
                let bytes=recipe.inputs.reduce(Int64(0)){sum,input in
                    sum+min(input.size,ModelPaths.fileSize(c.appendingPathComponent(input.name)) ?? ModelPaths.fileSize(c.appendingPathComponent(input.name+".download.part")) ?? 0)
                }
                return bytes>0 ? (f,bytes):nil
            }.max(by:{$0.1<$1.1})
        }
        let bytes=catalog.indices.map{i -> Int64 in
            if ready[i]{return sizes[i]}
            if let e=ext[i]{return e.1}
            if let recipe=recipes[i]{return recipe.1}
            return partial[i]?.1 ?? 0
        }
        if modelLocations != locations{modelLocations=locations}
        if modelReady != ready{modelReady=ready}
        if externalPartial != external{externalPartial=external}
        if partialBytes != bytes{partialBytes=bytes}
        downloadLocations=catalog.indices.map{i in
            if let p=partial[i]{return p.0}
            if let r=recipes[i]{return r.0}
            return downloadFolderReady ? modelDirectory:nil
        }
        downloadBytes=partialBytes[downloading ?? model]
        if busy,let date=startDate{elapsed=elapsedBase+Date().timeIntervalSince(date)}
    }
    func beginDownload(_ i:Int){
        guard !previewActive,!downloadBusy,!busy,modelReady.indices.contains(i),!modelReady[i],!externalPartial[i],Self.runtimeReady,canDownload(i),let folder=downloadLocations[i] else{return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:Self.runtime)
        task.arguments=["download",ids[i],folder.path]+ModelPaths.candidates(modelDirectories).map(\.path)
        task.standardOutput=pipe;task.standardError=pipe
        transferReceived=partialBytes[i];transferTotal=catalog[i].downloadSize;preparationFraction=nil
        clearNotice(.download);downloadProc=task;downloading=i;downloadState="DOWNLOADING";downloadError="";pauseRequested=false;downloadBuffer=Data()
        do{
            try task.run()
            DispatchQueue.global(qos:.userInitiated).async{[weak self] in
                let h=pipe.fileHandleForReading
                while true{
                    let data=h.availableData
                    if data.isEmpty{break}
                    DispatchQueue.main.async{self?.consumeDownload(data)}
                }
                task.waitUntilExit()
                let status=task.terminationStatus
                DispatchQueue.main.async{
                    guard let self=self else{return}
                    self.downloadProc=nil;self.downloading=nil;self.refresh()
                    if self.pauseRequested || status==130{self.downloadState="PAUSED"}
                    else if status==0 && self.modelReady[i]{self.downloadState="DONE"}
                    else{self.downloadState="ERROR";if self.downloadError.isEmpty{self.downloadError=self.tr("دریافت کامل نشد؛ دوباره ادامه دهید.","Setup incomplete; resume to retry.")}}
                    if self.downloadState=="ERROR"{self.notify(.error,.download,self.tr("دریافت مدل ناموفق بود","Model setup failed"),self.downloadError)}
                    else if self.downloadState=="DONE"{self.notify(.success,.download,self.tr("مدل آماده استفاده است","Model ready"),self.names[i])}
                    if self.autoStarting{self.finishAutoStart(status==0 && self.modelReady[i] && !self.pauseRequested)}
                }
            }
        }catch{downloadProc=nil;downloading=nil;downloadState="ERROR";downloadError=error.localizedDescription;notify(.error,.download,tr("دریافت مدل ناموفق بود","Model setup failed"),downloadError);finishAutoStart(false)}
    }
    func consumeDownload(_ data:Data){
        downloadBuffer.append(data)
        while let nl=downloadBuffer.firstIndex(of:10){
            let line=String(decoding:downloadBuffer.prefix(upTo:nl),as:UTF8.self);downloadBuffer.removeSubrange(...nl)
            if line.hasPrefix("ERROR "){
                let raw=String(line.dropFirst(6))
                if raw.hasPrefix("Not enough free storage") || raw.hasPrefix("Not enough free disk space"){downloadError=tr("فضای کافی نیست. در کتابخانه مدل‌ها، پوشه دانلود دیگری انتخاب کنید.","Not enough storage. Choose another download folder in Model Library.")}
                else if raw.contains("integrity check") || raw.contains("Checksum mismatch"){downloadError=tr("بررسی صحت مدل ناموفق بود. فایل‌های قبلی محفوظ هستند؛ دریافت را دوباره انجام دهید.","Model integrity check failed. Previous files are preserved; retry setup.")}
                else if raw.contains("Transfer incomplete") || raw.contains("Server refused resume"){downloadError=tr("دریافت به دلیل مشکل اتصال کامل نشد؛ دوباره ادامه دهید.","Network transfer incomplete; resume to retry.")}
                else{downloadError=raw}
            }
            else if line.hasPrefix("TRANSFER "){
                let parts=line.split(separator:" ")
                if parts.count==3,let got=Int64(parts[1]),let total=Int64(parts[2]),got>=0,total>0{transferReceived=min(got,total);transferTotal=total}
            }
            else if !pauseRequested && line.hasPrefix("PREPARING_PROGRESS "){
                let parts=line.split(separator:" ")
                if parts.count==3,let got=Double(parts[1]),let total=Double(parts[2]),total>0{preparationFraction=min(1,max(0,got/total))}
                downloadState="PREPARING"
            }
            else if !pauseRequested && line.hasPrefix("DOWNLOADING"){downloadState="DOWNLOADING"}
            else if !pauseRequested && ["VERIFYING","PREPARING","RETRYING","PAUSED","DONE"].contains(line){downloadState=line}
        }
    }
    func pauseDownload(){guard let p=downloadProc,p.isRunning else{return};pauseRequested=true;autoStartSignature=nil;autoStarting=false;downloadState="PAUSING";p.terminate()}
    var downloadTitle:String{
        switch downloadState {
        case "VERIFYING":return tr("در حال بررسی صحت فایل","Checking model integrity")
        case "PREPARING":return tr("در حال آماده‌سازی مدل","Preparing model")
        case "RETRYING":return tr("تلاش مجدد پس از قطع ارتباط","Retrying connection")
        case "PAUSING":return tr("در حال توقف دانلود","Pausing download")
        case "PAUSED":return tr("دریافت متوقف شده؛ فایل‌های دریافت‌شده محفوظ هستند","Paused; downloaded files preserved")
        case "DONE":return tr("مدل آماده استفاده است","Model ready")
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
        guard !busy,!autoStarting,!previewActive,url.isFileURL else{return}
        guard saveProject() else{showActionError(saveStatus);return}
        mediaTask?.cancel();authoritativeDuration=false;clearSegmentPlayback();player.pause();playing=false;playbackTime=0
        reviewModeContinuous=false;reviewFilterSelection = .all;reviewQuery=""
        enhancement = .simple
        audio=url;state = .idle;error="";progress=0;stem=nil;projectLocation=nil;manualLocationChosen=false;lastRun=nil;elapsed=0;duration=0;resetTranscript();page = .transcript;start="00:00:00"
        let identity=mediaIdentity(url);sourceSize=identity.0;sourceModified=identity.1
        let asset=AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        player.replaceCurrentItem(with:AVPlayerItem(asset:asset));prepareWaveform(url)
        mediaTask=Task { @MainActor [weak self] in
            if let d=try? await asset.load(.duration),d.seconds.isFinite,d.seconds>0,!Task.isCancelled,self?.audio==url,self?.authoritativeDuration==false{self?.duration=d.seconds}
        }
    }
    func persistFolders(){
        if !captureMode{
            UserDefaults.standard.set(modelDirectory.path,forKey:"modelDirectory")
            UserDefaults.standard.set(modelDirectories,forKey:"modelDirectories")
        }
        refresh()
    }
    func addModelFolder(_ url:URL){
        guard !modelFoldersLocked,ModelPaths.exists(url.path) else{return}
        modelDirectories=ModelPaths.added(url.path,to:modelDirectories);persistFolders()
    }
    func replaceModelFolders(_ url:URL,confirmed:Bool){
        guard confirmed,!modelFoldersLocked,ModelPaths.exists(url.path) else{return}
        modelDirectory=URL(fileURLWithPath:ModelPaths.canonical(url.path),isDirectory:true)
        modelDirectories=[modelDirectory.path];persistFolders()
    }
    func setDownloadFolder(_ path:String){
        guard !modelFoldersLocked,modelDirectories.contains(path),ModelPaths.exists(path) else{return}
        modelDirectory=URL(fileURLWithPath:path,isDirectory:true);persistFolders()
    }
    func removeModelFolder(_ path:String){
        guard !modelFoldersLocked,modelDirectories.count>1,modelDirectories.contains(path) else{return}
        modelDirectories.removeAll{$0==path}
        if modelDirectory.path==path{modelDirectory=URL(fileURLWithPath:modelDirectories.first(where:ModelPaths.exists) ?? modelDirectories[0],isDirectory:true)}
        persistFolders()
    }
    func pickModels(replace:Bool=false){
        guard !modelFoldersLocked else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=modelDirectory
        panel.message=replace ? tr("پوشه جایگزین را انتخاب کنید؛ فایل‌های قبلی حذف نمی‌شوند.","Select a replacement folder; existing files will not be deleted."):tr("پوشه جدید را اضافه کنید؛ پوشه‌های قبلی باقی می‌مانند.","Add another folder without losing existing folders.")
        choosePanel(panel){[weak self] url in
            guard let self=self else{return}
            if !replace{self.addModelFolder(url);return}
            let alert=NSAlert();alert.messageText=self.tr("جایگزینی همه پوشه‌های مدل؟","Replace all model folders?")
            alert.informativeText=self.tr("فقط دسترسی به پوشه‌های قبلی از کتابخانه حذف می‌شود. هیچ فایل مدلی پاک نمی‌شود.","Only library references are replaced. No model files are deleted.")
            alert.addButton(withTitle:self.tr("جایگزینی","Replace folders"));alert.addButton(withTitle:self.tr("انصراف","Cancel"))
            self.replaceModelFolders(url,confirmed:alert.runModal() == .alertFirstButtonReturn)
        }
    }
    func openModels(){
        if ModelPaths.exists(modelDirectory.path){NSWorkspace.shared.open(modelDirectory)}
        else{showActionError(tr("پوشه در دسترس نیست.","Folder is unavailable."))}
    }
    func pickDestination(){
        guard !busy,!autoStarting else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true;panel.directoryURL=destination
        choosePanel(panel){[weak self] url in self?.destination=url;if self?.captureMode==false{UserDefaults.standard.set(url.path,forKey:"outputDirectory");self?.refreshRecentProjects()}}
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
        guard let audio=audio,!busy,!downloadBusy,!previewActive,!cacheClearing else{return}
        guard FileManager.default.fileExists(atPath:audio.path) else{fail(tr("فایل صوتی در دسترس نیست.","Media is unavailable."));return}
        refresh()
        guard dependenciesReady,volumeReady,selectedReady,let resolved=modelLocations[model] else{fail(tr("مدل یا محل ذخیره‌سازی آن آماده نیست.","The model or its storage location is not ready."));return}
        guard let seconds=resume ? checkpoint:parseStart(),duration<=0 || seconds<duration else{fail(tr("زمان شروع معتبر نیست.","Invalid start time."));return}
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:Self.runtime)
        let runDestination=resume ? (lastRun?.deletingLastPathComponent() ?? stem?.deletingLastPathComponent() ?? destination):destination
        let settings=resume ? jobEnhancement:enhancement
        guard settings.valid else{showActionError(tr("حداقل یک گزینه بهبود صدا را انتخاب کنید.","Select at least one enhancement option."));return}
        guard !settings.enabled || !settings.usesDeepFilter || Self.deepFilterReady else{showActionError(tr("موتور DeepFilterNet در این نسخه موجود نیست.","DeepFilterNet engine is unavailable in this build."));return}
        task.standardOutput=pipe;task.standardError=pipe
        guard saveProject() else{return}
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("whisper-profile-"+UUID().uuidString,isDirectory:true)
        let control=folder.appendingPathComponent("profile")
        do{
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            try processingProfile.rawValue.write(to:control,atomically:true,encoding:.utf8)
        }catch{try? FileManager.default.removeItem(at:folder);showActionError(error.localizedDescription);return}
        jobControlURL=control
        task.arguments=["transcribe",audio.path,String(seconds),runDestination.path,ids[model],resolved.path,speechLanguage,settings.encoded(),control.path,fastModelCache ? "1":"0"]
        startupPhase="prepare";startupFraction=nil;cacheBypassed=false;appliedProcessingProfile=nil
        clearSegmentPlayback();player.pause();playing=false
        keepProject=resume || (projectURL != nil && lastRun==nil && completed.isEmpty && processed==0 && state != .done)
        resumeBase=resume ? processed:0;elapsedBase=resume ? elapsed:0;enhancementBase=resume ? enhancementSeconds:0
        enhancementStage=false;enhancementFraction=0
        resumePrefix=resume ? UUID().uuidString+"-":""
        if !resume{
            resetTranscript();jobStart=seconds;jobLanguage=speechLanguage;jobModelID=ids[model];jobEnhancement=settings
            if !keepProject{stem=nil;projectLocation=nil;manualLocationChosen=false};lastRun=nil
        }
        page = .transcript
        clearNotice(.transcription);pending=Data();progress=sourceLength>0 ? 100*resumeBase/sourceLength:0;error="";lastLog="";runtimeFailure="";elapsed=elapsedBase;state = .loading;stopRequested=false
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
                    self.proc=nil;self.provisional=[];self.enhancementStage=false;self.cleanJobControl();self.refreshCacheSize();self.startupFraction=nil;self.appliedProcessingProfile=nil
                    if let date=self.startDate{self.elapsed=self.elapsedBase+Date().timeIntervalSince(date)}
                    if self.stopRequested || status==130{self.state = .stopped}
                    else if status==0{self.state = .done;self.progress=100}
                    else{self.fail(!self.runtimeFailure.isEmpty ? self.runtimeFailure : self.tr("پردازش در موتور متوقف شد. بخش‌های تکمیل‌شده محفوظ هستند. کد خروج: ","The engine stopped. Completed sections are preserved. Exit code: ")+String(status))}
                    let saved=self.saveProject()
                    if self.state == .done{self.notify(.success,.transcription,self.tr("رونویسی تکمیل شد","Transcription complete"),self.tr("متن آماده بازبینی و خروجی است.","The transcript is ready to review and export."))}
                    else if self.state == .stopped{self.notify(.info,.transcription,self.tr("پردازش متوقف شد","Transcription stopped"),saved ? self.tr("بخش‌های تکمیل‌شده محفوظ هستند.","Completed segments are preserved."):"")}
                }
            }
        }catch{proc=nil;cleanJobControl();appliedProcessingProfile=nil;fail(error.localizedDescription)}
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
            else if line.hasPrefix("STARTUP "){
                startupPhase=String(line.dropFirst(8));startupFraction=nil
                if startupPhase=="load"{refreshCacheSize()}
            }
            else if line.hasPrefix("STARTUP_PROGRESS "),let v=Double(line.dropFirst(17)),v.isFinite{startupFraction=max(0,min(1,v))}
            else if line=="CACHE_BYPASS"{cacheBypassed=true}
            else if line.hasPrefix("PROFILE "),let profile=ProcessingProfile(rawValue:String(line.dropFirst(8))){appliedProcessingProfile=profile}
            else if line.hasPrefix("READY "){startupFraction=nil;if !stopRequested{state = .running}}
            else if line=="STAGE enhancement"{enhancementStage=true;enhancementFraction=0}
            else if line=="STAGE transcription"{enhancementStage=false}
            else if line.hasPrefix("ENHANCEMENT_PROGRESS "),let v=Double(line.dropFirst("ENHANCEMENT_PROGRESS ".count)),v.isFinite{enhancementFraction=max(0,min(1,v))}
            else if line.hasPrefix("ENHANCEMENT_SECONDS "),let v=Double(line.dropFirst("ENHANCEMENT_SECONDS ".count)),v.isFinite,v>=0{enhancementSeconds=enhancementBase+v}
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
            }else if line.hasPrefix("ERROR "){runtimeFailure=String(line.dropFirst(6));lastLog=line}
            else if !line.hasPrefix("DONE "){lastLog=line}
        }
    }
    func uniqueSegment(_ seg:LiveSegment)->LiveSegment{LiveSegment(id:resumePrefix+seg.id,start:seg.start,end:seg.end,text:seg.text,language:seg.language,words:seg.words)}
    func decode<T:Decodable>(_ type:T.Type,_ line:String,_ offset:Int)->T?{
        try? JSONDecoder().decode(type,from:Data(line.dropFirst(offset).utf8))
    }
    func stop(){guard let p=proc else{return};stopRequested=true;state = .stopping;if p.isRunning{p.terminate()}}
    var stateTitle:String{
        switch state{
        case .idle:return tr("آماده شروع","Ready to transcribe")
        case .loading:
            switch startupPhase{
            case "verify":return tr("بررسی صحت مدل","Verifying model")
            case "verify-cache":return tr("بررسی کش مدل روی SSD","Verifying SSD model cache")
            case "copy-cache":return tr("آماده‌سازی کش مدل روی SSD","Preparing SSD model cache")
            case "load":return tr("بارگذاری مدل در حافظه و Metal","Loading model into memory and Metal")
            default:return tr("آماده‌سازی پردازش","Preparing transcription")
            }
        case .running:return enhancementStage ? tr("در حال بهبود صدا","Enhancing audio"):tr("در حال تبدیل صوت به متن","Transcribing")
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
    var enabled:Bool=true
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
    var matchTriggerWidth:Bool=false
    var compact:Bool=false
    var actionMenu:Bool=false
    let choose:(String)->Void
    @State private var open=false
    @State private var query=""
    @State private var triggerWidth:CGFloat=315
    @FocusState private var searchFocus:Bool
    @Environment(\.colorScheme) var scheme
    var font:Font{fa ? .custom("Vazirmatn-Regular",size:13):.system(size:13)}
    var filtered:[ChoiceItem]{
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return term.isEmpty ? items:items.filter{ $0.title.localizedCaseInsensitiveContains(term) || $0.subtitle.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)}
    }
    var body:some View {
        Button{query="";open=true}label:{
            if actionMenu{
                HStack(spacing:6){
                    Image(systemName:icon).font(.system(size:12,weight:.medium))
                    if !compact{Text(title).font(fa ? .custom("Vazirmatn-Medium",size:12):.system(size:12,weight:.medium)).lineLimit(1)}
                    Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:32).contentShape(Rectangle())
            }else if compact{
                HStack(spacing:6){
                    Text(value).font(.system(size:12,weight:.semibold,design:.monospaced)).foregroundStyle(.primary)
                    Image(systemName:"chevron.up.chevron.down").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)
                }.padding(.horizontal,10).frame(height:32).contentShape(Rectangle())
            }else{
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
            }
        }.buttonStyle(.plain)
        .background(scheme == .dark ? Color(white:0.19):Color(white:0.91),in:RoundedRectangle(cornerRadius:11))
        .disabled(!enabled)
        .accessibilityLabel(title).accessibilityValue(value)
        .background(GeometryReader{geo in
            Color.clear.onAppear{if matchTriggerWidth{triggerWidth=geo.size.width}}
                .onChange(of:geo.size.width){_,width in if matchTriggerWidth{triggerWidth=width}}
        })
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
                            Button{
                                open=false
                                if actionMenu{DispatchQueue.main.async{choose(item.id)}}else{choose(item.id)}
                            }label:{
                                HStack(spacing:10){
                                    if !item.icon.isEmpty{Image(systemName:item.icon).frame(width:20).foregroundStyle(.secondary)}
                                    VStack(alignment:.leading,spacing:3){
                                        Text(item.title).font(font).foregroundStyle(.primary)
                                        if !item.subtitle.isEmpty{Text(item.subtitle).font(fa ? .custom("Vazirmatn-Regular",size:11):.system(size:11)).foregroundStyle(.secondary)}
                                    }
                                    Spacer()
                                    if selection==item.id{Image(systemName:"checkmark").font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentColor)}
                                }.padding(9).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!item.enabled).opacity(item.enabled ? 1:0.45)
                                .background(selection==item.id ? (scheme == .dark ? Color(white:0.24):Color(white:0.91)):Color.clear,in:RoundedRectangle(cornerRadius:8))
                                .accessibilityAddTraits(selection==item.id ? .isSelected:[])
                        }
                        if filtered.isEmpty{Text(fa ? "نتیجه‌ای یافت نشد":"No results").font(font).foregroundStyle(.secondary).padding(20)}
                    }
                }.frame(height:actionMenu ? CGFloat(min(10,max(1,items.count)))*42 : compact ? CGFloat(items.count)*38 : searchable ? 300:CGFloat(min(5,items.count))*52)
            }.padding(actionMenu ? 12:compact ? 10:14).frame(width:actionMenu ? 285:compact ? 210:matchTriggerWidth ? max(180,triggerWidth):315)
                .environment(\.layoutDirection,fa ? .rightToLeft:.leftToRight)
                .onAppear{if searchable{searchFocus=true}}
        }
    }
}
struct FullWidthSegments<Value:Hashable>:View{
    let values:[Value]
    @Binding var selection:Value
    let label:(Value)->String
    let font:Font
    let accessibilityTitle:String
    @Environment(\.isEnabled) private var enabled
    var body:some View{
        HStack(spacing:3){
            ForEach(values,id:\.self){value in
                Button{selection=value}label:{
                    Text(label(value)).font(font).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selection==value ? Color.white:Color.primary)
                        .frame(maxWidth:.infinity).frame(height:31)
                        .background(selection==value ? Color.accentColor:Color.clear,in:RoundedRectangle(cornerRadius:7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selection==value ? .isSelected:[])
            }
        }.padding(3).frame(maxWidth:.infinity)
            .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.primary.opacity(0.10)))
            .opacity(enabled ? 1:0.45)
            .accessibilityElement(children:.contain).accessibilityLabel(accessibilityTitle)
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
struct DictionaryTextInput:NSViewRepresentable{
    @Binding var value:String
    let placeholder:String
    let rtl:Bool
    final class Coordinator:NSObject,NSTextFieldDelegate{
        var parent:DictionaryTextInput
        init(_ parent:DictionaryTextInput){self.parent=parent}
        func controlTextDidChange(_ obj:Notification){
            if let field=obj.object as? NSTextField{parent.value=field.stringValue}
        }
        func controlTextDidBeginEditing(_ obj:Notification){
            if let field=obj.object as? NSTextField,let editor=field.currentEditor(){
                editor.alignment=parent.rtl ? .right:.left
                editor.baseWritingDirection=parent.rtl ? .rightToLeft:.leftToRight
            }
        }
    }
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->NSTextField{
        let field=NSTextField()
        field.isBordered=false;field.isBezeled=false;field.drawsBackground=false
        field.focusRingType = .none;field.delegate=context.coordinator
        field.setContentHuggingPriority(.defaultLow,for:.horizontal)
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.cell?.usesSingleLineMode=true
        return field
    }
    func updateNSView(_ field:NSTextField,context:Context){
        context.coordinator.parent=self
        field.font=rtl ? (NSFont(name:"Vazirmatn-Regular",size:13) ?? .systemFont(ofSize:13)):.systemFont(ofSize:13)
        field.alignment=rtl ? .right:.left
        field.cell?.baseWritingDirection=rtl ? .rightToLeft:.leftToRight
        field.placeholderString=placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != value{field.stringValue=value}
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
        sidebar=showSidebar ? max(0,min(max(160,min(340,sidebarWanted)),available-centerFloor-inspectorFloor)):0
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
    @Published private(set) var memoryPressure=0
    private var pressureSource:DispatchSourceMemoryPressure?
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
        let pressure=DispatchSource.makeMemoryPressureSource(eventMask:[.normal,.warning,.critical],queue:queue)
        pressureSource=pressure
        pressure.setEventHandler{[weak self] in
            guard let self=self,let data=self.pressureSource?.data else{return}
            let level=data.contains(.critical) ? 2:data.contains(.warning) ? 1:0
            DispatchQueue.main.async{[weak self] in self?.memoryPressure=level}
        }
        pressure.resume()
    }
    deinit{timer?.cancel();pressureSource?.cancel()}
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
class SegmentNativeTextView:NSTextView{
    var onPointerInteraction:(()->Void)?
    var onOutsideInteraction:(()->Void)?
    var onUndo:(()->Void)?
    var onRedo:(()->Void)?
    @objc func undoTranscriptEdit(_ sender:Any?){onUndo?()}
    @objc func redoTranscriptEdit(_ sender:Any?){onRedo?()}
    func handleHistoryKey(_ event:NSEvent)->Bool{
        guard isEditable,onUndo != nil,onRedo != nil,!hasMarkedText() else{return false}
        let flags=event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags.contains(.control),!flags.contains(.option) else{return false}
        if event.keyCode==6{
            if flags.contains(.shift){onRedo?()}else{onUndo?()};return true
        }
        if event.keyCode==16{onRedo?();return true}
        return false
    }
    override func performKeyEquivalent(with event:NSEvent)->Bool{
        if handleHistoryKey(event){return true}
        return super.performKeyEquivalent(with:event)
    }
    override func keyDown(with event:NSEvent){
        if handleHistoryKey(event){return}
        super.keyDown(with:event)
    }
    private var pointerMonitor:Any?
    private var pressedOutside=false
    deinit{if let monitor=pointerMonitor{NSEvent.removeMonitor(monitor)}}
    override func mouseDown(with event:NSEvent){
        notifyPointerInteraction()
        super.mouseDown(with:event)
    }
    func notifyPointerInteraction(){if isEditable{onPointerInteraction?()}}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        if let monitor=pointerMonitor{NSEvent.removeMonitor(monitor);pointerMonitor=nil}
        pressedOutside=false
        if window != nil && isEditable{
            pointerMonitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp]){[weak self] event in
                self?.observeEditorPointer(event)
                return event
            }
        }
        guard window != nil,!didRequestFocus else{return}
        didRequestFocus=true
        DispatchQueue.main.async{[weak self] in
            guard let self=self,let window=self.window,self.isEditable else{return}
            window.makeFirstResponder(self)
            self.setSelectedRange(NSRange(location:(self.string as NSString).length,length:0))
        }
    }
    func observeEditorPointer(_ event:NSEvent){
        guard let window=window,event.window===window,let scroll=enclosingScrollView else{pressedOutside=false;return}
        let outside = !scroll.bounds.contains(scroll.convert(event.locationInWindow,from:nil))
        if event.type == .leftMouseDown{pressedOutside=outside}
        else if pressedOutside && outside{
            pressedOutside=false
            DispatchQueue.main.async{[weak self] in self?.onOutsideInteraction?()}
        }else{pressedOutside=false}
    }
    private var didRequestFocus=false
}
final class SegmentEditorScrollView:NSScrollView{
    var backingTextStorage:NSTextStorage?
    private var syncing=false
    override func layout(){
        super.layout()
        synchronizeDocument()
    }
    func synchronizeDocument(){
        guard !syncing,let text=documentView as? SegmentNativeTextView,let container=text.textContainer,let manager=text.layoutManager else{return}
        let width=contentView.bounds.width
        guard width>1,width.isFinite else{return}
        syncing=true;defer{syncing=false}
        let height=contentView.bounds.height
        // TextKit's right-aligned glyphs use container width, not SwiftUI's proposal.
        // Keep the entire document within the actual clip view, including when a
        // vertical scroller appears or the inspector is resized.
        if abs(text.frame.width-width)>0.25{text.setFrameSize(NSSize(width:width,height:max(height,text.frame.height)))}
        let textWidth=max(1,width-2*text.textContainerInset.width)
        if abs(container.containerSize.width-textWidth)>0.25{
            container.containerSize=NSSize(width:textWidth,height:CGFloat.greatestFiniteMagnitude)
        }
        manager.ensureLayout(for:container)
        let used=manager.usedRect(for:container)
        let documentHeight=max(height,ceil(used.maxY+2*text.textContainerInset.height+4))
        if abs(text.frame.height-documentHeight)>0.5{text.setFrameSize(NSSize(width:width,height:documentHeight))}
        if abs(contentView.bounds.origin.x)>0.01{
            contentView.scroll(to:NSPoint(x:0,y:contentView.bounds.origin.y));reflectScrolledClipView(contentView)
        }
    }
}
struct SegmentNativeEditor:NSViewRepresentable{
    @Binding var value:String
    let rtl:Bool
    let title:String
    let onDeselect:()->Void
    let onPointerInteraction:()->Void
    let onOutsideInteraction:()->Void
    let onUndo:()->Void
    let onRedo:()->Void
    var wordSelection:WordSelectionRequest?=nil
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
    func makeNSView(context:Context)->SegmentEditorScrollView{
        let scroll=SegmentEditorScrollView()
        scroll.drawsBackground=false;scroll.borderType = .noBorder
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.hasHorizontalScroller=false;scroll.horizontalScrollElasticity = .none
        let storage=NSTextStorage(),manager=NSLayoutManager()
        let container=NSTextContainer(containerSize:NSSize(width:300,height:CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager);manager.addTextContainer(container);scroll.backingTextStorage=storage
        let text=SegmentNativeTextView(frame:NSRect(x:0,y:0,width:300,height:52),textContainer:container)
        text.isRichText=false;text.importsGraphics=false;text.allowsUndo=false
        text.isEditable=true;text.isSelectable=true;text.drawsBackground=false
        text.isAutomaticQuoteSubstitutionEnabled=false;text.isAutomaticDashSubstitutionEnabled=false
        text.isAutomaticTextReplacementEnabled=false
        text.isVerticallyResizable=true;text.isHorizontallyResizable=false
        text.autoresizingMask=[.width]
        text.minSize=NSSize(width:0,height:52);text.maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        text.textContainerInset=NSSize(width:12,height:10)
        text.textContainer?.lineFragmentPadding=3
        text.textContainer?.widthTracksTextView=false
        text.textContainer?.heightTracksTextView=false
        text.textContainer?.containerSize=NSSize(width:300,height:CGFloat.greatestFiniteMagnitude)
        text.defaultParagraphStyle=paragraph
        text.textStorage?.setAttributedString(NSAttributedString(string:value,attributes:attributes))
        text.typingAttributes=attributes
        text.setAccessibilityLabel(title)
        text.delegate=context.coordinator
        text.onPointerInteraction=onPointerInteraction;text.onOutsideInteraction=onOutsideInteraction;text.onUndo=onUndo;text.onRedo=onRedo
        scroll.documentView=text
        scroll.needsLayout=true
        return scroll
    }
    func updateNSView(_ scroll:SegmentEditorScrollView,context:Context){
        context.coordinator.parent=self
        guard let text=scroll.documentView as? SegmentNativeTextView else{return}
        text.onPointerInteraction=onPointerInteraction;text.onOutsideInteraction=onOutsideInteraction;text.onUndo=onUndo;text.onRedo=onRedo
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
        if let request=wordSelection,context.coordinator.appliedSelection != request.id,
           text.string==request.text,!text.hasMarkedText(),
           request.range.location>=0,NSMaxRange(request.range)<=(text.string as NSString).length{
            context.coordinator.appliedSelection=request.id
            text.window?.makeFirstResponder(text)
            text.setSelectedRange(request.range);text.scrollRangeToVisible(request.range)
        }
        scroll.needsLayout=true
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:SegmentEditorScrollView,context:Context)->CGSize?{
        guard let width=proposal.width,width.isFinite,width>0 else{return nil}
        let bounds=(value as NSString).boundingRect(with:NSSize(width:max(1,width-42),height:CGFloat.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attributes)
        return CGSize(width:width,height:max(76,min(260,ceil(bounds.height)+28)))
    }
    final class Coordinator:NSObject,NSTextViewDelegate{
        var parent:SegmentNativeEditor
        var appliedSelection:UUID?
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
// A selectable, read-only TextKit document. SwiftUI's RTL layout direction
// is not a paragraph writing direction and can reorder long selected Text.
final class ContinuousReaderTextView:SegmentNativeTextView{
    override func writeSelection(to pboard:NSPasteboard,types:[NSPasteboard.PasteboardType])->Bool{
        guard types.contains(.string) else{return super.writeSelection(to:pboard,types:types)}
        let source=string as NSString
        let parts=selectedRanges.map(\.rangeValue).filter{$0.location<=source.length && $0.length>0 && $0.length<=source.length-$0.location}.map{source.substring(with:$0)}
        guard !parts.isEmpty else{return false}
        return pboard.setString(parts.joined(separator:"\n"),forType:.string)
    }
    override func copy(_ sender:Any?){
        guard selectedRange().length>0 else{return}
        let board=NSPasteboard.general
        board.clearContents()
        _=writeSelection(to:board,types:[.string])
    }
}
struct ContinuousTranscriptReader:NSViewRepresentable{
    let value:String
    let rtl:Bool
    let title:String
    var query:String=""
    var activeIndex:Int=0
    var searchJump:UUID=UUID()
    var latestJump:UUID=UUID()
    var follow:Bool=false
    var onLatest:(Bool)->Void={_ in}
    @Environment(\.colorScheme) var scheme
    var paragraph:NSParagraphStyle{
        let p=NSMutableParagraphStyle()
        p.alignment=rtl ? .right:.left
        p.baseWritingDirection=rtl ? .rightToLeft:.leftToRight
        p.lineBreakMode = .byWordWrapping
        p.lineSpacing=7
        return p
    }
    var attributes:[NSAttributedString.Key:Any]{
        [.font:rtl ? (NSFont(name:"Vazirmatn-Regular",size:16) ?? .systemFont(ofSize:16)):.systemFont(ofSize:16),
         .foregroundColor:NSColor.labelColor,.paragraphStyle:paragraph]
    }
    final class Coordinator{
        var value=""
        var rtl:Bool?
        var scheme:ColorScheme?
        var query=""
        var activeIndex = -1
        var searchJump:UUID?
        var latestJump:UUID?
        var follow=false
        var onLatest:(Bool)->Void={_ in}
        var observation:NSObjectProtocol?
        deinit{if let observation=observation{NotificationCenter.default.removeObserver(observation)}}
    }
    func makeCoordinator()->Coordinator{Coordinator()}
    func makeNSView(context:Context)->SegmentEditorScrollView{
        let scroll=SegmentEditorScrollView()
        scroll.drawsBackground=false;scroll.borderType = .noBorder
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.hasHorizontalScroller=false;scroll.horizontalScrollElasticity = .none
        let storage=NSTextStorage(),manager=NSLayoutManager()
        let container=NSTextContainer(containerSize:NSSize(width:300,height:CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager);manager.addTextContainer(container);scroll.backingTextStorage=storage
        let text=ContinuousReaderTextView(frame:NSRect(x:0,y:0,width:300,height:100),textContainer:container)
        text.isRichText=false;text.importsGraphics=false;text.allowsUndo=false
        text.isEditable=false;text.isSelectable=true;text.drawsBackground=false
        text.isVerticallyResizable=true;text.isHorizontallyResizable=false
        text.autoresizingMask=[.width]
        text.minSize=NSSize(width:0,height:0);text.maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        text.textContainerInset=NSSize(width:20,height:16)
        container.lineFragmentPadding=3;container.widthTracksTextView=false;container.heightTracksTextView=false
        text.setAccessibilityIdentifier("continuous-transcript-reader")
        scroll.documentView=text
        scroll.contentView.postsBoundsChangedNotifications=true
        let c=context.coordinator
        c.observation=NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,object:scroll.contentView,queue:.main){[weak scroll,weak c] _ in
            guard let scroll=scroll,let c=c,let doc=scroll.documentView else{return}
            let bottom=scroll.contentView.bounds.maxY>=doc.frame.height-20
            DispatchQueue.main.async{c.onLatest(bottom)}
        }
        updateNSView(scroll,context:context)
        return scroll
    }
    func updateNSView(_ scroll:SegmentEditorScrollView,context:Context){
        guard let text=scroll.documentView as? SegmentNativeTextView,let storage=text.textStorage else{return}
        text.setAccessibilityLabel(title)
        let c=context.coordinator
        c.onLatest=onLatest
        let contentChanged=c.value != value || c.rtl != rtl || c.scheme != scheme
        let searchChanged=c.query != query || c.activeIndex != activeIndex
        let navigate=c.searchJump != searchJump
        let goLatest=c.latestJump != nil && c.latestJump != latestJump
        let startFollow=follow && !c.follow
        c.searchJump=searchJump;c.latestJump=latestJump;c.follow=follow
        guard contentChanged || searchChanged || navigate || goLatest || startFollow else{return}
        let oldOrigin=scroll.contentView.bounds.origin
        let selection=text.selectedRange()
        let restyle=c.rtl != rtl || c.scheme != scheme
        text.defaultParagraphStyle=paragraph
        // New committed chunks usually extend the existing document. Keep
        // selection and scroll position stable; never reverse or normalize text.
        let prefix=c.value.hasSuffix("\n") ? String(c.value.dropLast()):c.value
        if contentChanged && !restyle && value.hasPrefix(prefix) && storage.string==c.value{
            let suffix=String(value.dropFirst(prefix.count))
            let prefixLength=(prefix as NSString).length
            storage.replaceCharacters(in:NSRange(location:prefixLength,length:storage.length-prefixLength),with:NSAttributedString(string:suffix,attributes:attributes))
        }else if contentChanged{
            storage.setAttributedString(NSAttributedString(string:value,attributes:attributes))
        }
        let ranges=TranscriptSearchMatch.ranges(query,in:value)
        if contentChanged || searchChanged{
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor,range:NSRange(location:0,length:storage.length))
            for (i,range) in ranges.enumerated(){
                storage.addAttribute(.backgroundColor,value:NSColor.systemOrange.withAlphaComponent(i==activeIndex ? 0.7:0.28),range:NSRange(range,in:value))
            }
            storage.endEditing()
        }
        c.query=query;c.activeIndex=activeIndex
        let length=storage.length,location=min(selection.location,storage.length)
        text.setSelectedRange(NSRange(location:location,length:min(selection.length,length-location)))
        c.value=value;c.rtl=rtl;c.scheme=scheme
        scroll.needsLayout=true
        scroll.synchronizeDocument()
        let maxY=max(0,text.frame.height-scroll.contentView.bounds.height)
        let y=goLatest || (follow && (contentChanged || startFollow)) ? maxY:max(0,min(oldOrigin.y,maxY))
        scroll.contentView.scroll(to:NSPoint(x:0,y:y))
        scroll.reflectScrolledClipView(scroll.contentView)
        if navigate && !goLatest && ranges.indices.contains(activeIndex){text.scrollRangeToVisible(NSRange(ranges[activeIndex],in:value))}
        let bottom=scroll.contentView.bounds.maxY>=text.frame.height-20
        DispatchQueue.main.async{c.onLatest(bottom)}
    }
}
// Native single-line field: placeholder, paragraph and caret direction must
// agree, including when a Persian search begins with digits or Latin letters.
final class TranscriptSearchField:NSTextField{}
struct TranscriptSearchInput:NSViewRepresentable{
    @Binding var value:String
    let rtl:Bool
    let placeholder:String
    var onNavigate:(Int)->Void={_ in}
    @Environment(\.isEnabled) var enabled
    var nativeFont:NSFont{rtl ? (NSFont(name:"Vazirmatn-Regular",size:13) ?? .systemFont(ofSize:13)):.systemFont(ofSize:13)}
    var paragraph:NSParagraphStyle{
        let p=NSMutableParagraphStyle()
        p.alignment=rtl ? .right:.left
        p.baseWritingDirection=rtl ? .rightToLeft:.leftToRight
        p.lineBreakMode = .byClipping
        return p
    }
    var attributes:[NSAttributedString.Key:Any]{[.font:nativeFont,.foregroundColor:NSColor.labelColor,.paragraphStyle:paragraph]}
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->TranscriptSearchField{
        let f=TranscriptSearchField(frame:NSRect(x:0,y:0,width:160,height:24))
        f.isBordered=false;f.isBezeled=false;f.drawsBackground=false;f.focusRingType = .none
        f.isEditable=true;f.isSelectable=true;f.usesSingleLineMode=true;f.lineBreakMode = .byClipping
        f.cell?.isScrollable=true
        f.setContentHuggingPriority(.defaultLow,for:.horizontal)
        f.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        f.delegate=context.coordinator
        return f
    }
    func updateNSView(_ f:TranscriptSearchField,context:Context){
        let changed=context.coordinator.configuredRTL != rtl
        context.coordinator.parent=self
        context.coordinator.configuredRTL=rtl
        f.isEnabled=enabled
        f.setAccessibilityLabel(placeholder)
        if changed || f.font != nativeFont{
            f.font=nativeFont;f.textColor = .labelColor
            f.alignment=paragraph.alignment;f.baseWritingDirection=paragraph.baseWritingDirection
            f.placeholderAttributedString=NSAttributedString(string:placeholder,attributes:[.font:nativeFont,.foregroundColor:NSColor.placeholderTextColor,.paragraphStyle:paragraph])
        }
        if let editor=f.currentEditor() as? NSTextView {
            // Periodic playback redraws must not disrupt an active input method,
            // undo history, caret, or selection.
            guard !editor.hasMarkedText() else{return}
            if editor.string != value{
                let selection=editor.selectedRange()
                editor.textStorage?.setAttributedString(NSAttributedString(string:value,attributes:attributes))
                let length=(value as NSString).length
                let location=min(selection.location,length)
                editor.setSelectedRange(NSRange(location:location,length:min(selection.length,length-location)))
                context.coordinator.applyDirection(editor)
            }else if changed || editor.baseWritingDirection != paragraph.baseWritingDirection || editor.alignment != paragraph.alignment{
                context.coordinator.applyDirection(editor)
            }
        }else if changed || f.stringValue != value{
            f.attributedStringValue=NSAttributedString(string:value,attributes:attributes)
        }
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:TranscriptSearchField,context:Context)->CGSize?{
        guard let width=proposal.width,width.isFinite else{return nil}
        return CGSize(width:max(0,width),height:24)
    }
    final class Coordinator:NSObject,NSTextFieldDelegate{
        var parent:TranscriptSearchInput
        var configuredRTL:Bool?
        init(_ parent:TranscriptSearchInput){self.parent=parent}
        func applyDirection(_ editor:NSTextView){
            guard !editor.hasMarkedText() else{return}
            let selection=editor.selectedRange()
            editor.defaultParagraphStyle=parent.paragraph
            editor.alignment=parent.paragraph.alignment
            editor.baseWritingDirection=parent.paragraph.baseWritingDirection
            let length=(editor.string as NSString).length
            if length>0{editor.textStorage?.addAttribute(.paragraphStyle,value:parent.paragraph,range:NSRange(location:0,length:length))}
            editor.typingAttributes=parent.attributes
            editor.setSelectedRange(NSRange(location:min(selection.location,length),length:min(selection.length,length-min(selection.location,length))))
            editor.isAutomaticQuoteSubstitutionEnabled=false;editor.isAutomaticDashSubstitutionEnabled=false
            editor.isAutomaticTextReplacementEnabled=false;editor.isAutomaticSpellingCorrectionEnabled=false
        }
        func controlTextDidBeginEditing(_ notification:Notification){
            if let field=notification.object as? TranscriptSearchField,let editor=field.currentEditor() as? NSTextView{applyDirection(editor)}
        }
        func controlTextDidChange(_ notification:Notification){
            guard let field=notification.object as? TranscriptSearchField else{return}
            let value=(field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if let editor=field.currentEditor() as? NSTextView,!editor.hasMarkedText(){
                let length=(editor.string as NSString).length
                if length>0{editor.textStorage?.addAttributes(parent.attributes,range:NSRange(location:0,length:length))}
                editor.typingAttributes=parent.attributes
            }
            if parent.value != value{parent.value=value}
        }
        func control(_ control:NSControl,textView:NSTextView,doCommandBy commandSelector:Selector)->Bool{
            if commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)){
                if !textView.hasMarkedText(){parent.onNavigate(NSApp.currentEvent?.modifierFlags.contains(.shift)==true ? -1:1);return true}
            }
            return false
        }
    }
}
struct EnhancementPreviewResult:Decodable{
    let start:Double
    let length:Double
    let originalText:String
    let enhancedText:String
    let originalSeconds:Double
    let enhancedSeconds:Double
    let preparationSeconds:Double
    let originalLanguage:String
    let enhancedLanguage:String
}
final class EnhancementPreviewController:ObservableObject{
    @Published var busy=false
    @Published var stage=""
    @Published var error=""
    @Published var result:EnhancementPreviewResult?
    @Published var audition=""
    private var directory:URL?
    private var process:Process?
    private var audioPlayer:AVAudioPlayer?
    private var cancelRequested=false
    func stopAudio(){audioPlayer?.stop();audioPlayer=nil;audition=""}
    func dispose(){
        guard !busy else{return}
        stopAudio();result=nil;stage="";error=""
        if let directory=directory{try? FileManager.default.removeItem(at:directory)}
        directory=nil
    }
    func cancel(){cancelRequested=true;stage="stopping";if let p=process,p.isRunning{p.terminate()}}
    func play(_ variant:String){
        guard let directory=directory,result != nil,!busy,["original","enhanced"].contains(variant) else{return}
        if audition==variant && audioPlayer?.isPlaying==true{stopAudio();return}
        stopAudio()
        do{let p=try AVAudioPlayer(contentsOf:directory.appendingPathComponent(variant+".wav"));audioPlayer=p
            if p.play(){audition=variant
                DispatchQueue.main.asyncAfter(deadline:.now()+p.duration+0.15){[weak self,weak p] in
                    if let self=self,self.audioPlayer===p{self.stopAudio()}
                }
            }else{error="Cannot play sample"}
        }catch{self.error=error.localizedDescription}
    }
    func start(media:URL,start:Double,length:Double,model:String,modelFolder:URL,language:String,settings:AudioEnhancement){
        guard !busy,settings.enabled,settings.valid else{return}
        dispose()
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("whisper-preview-"+UUID().uuidString,isDirectory:true)
        do{try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
        catch{self.error=error.localizedDescription;return}
        directory=folder;busy=true;stage="enhancement";cancelRequested=false
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:Studio.runtime)
        p.arguments=["preview-enhancement",media.path,String(start),String(length),folder.path,model,modelFolder.path,language,settings.encoded()]
        p.standardOutput=pipe;p.standardError=pipe;process=p
        do{
            try p.run()
            DispatchQueue.global(qos:.userInitiated).async{[weak self] in
                var pending=Data(),failure=""
                let h=pipe.fileHandleForReading
                while true{
                    let data=h.availableData;if data.isEmpty{break};pending.append(data)
                    while let nl=pending.firstIndex(of:10){
                        let line=String(decoding:pending.prefix(upTo:nl),as:UTF8.self);pending.removeSubrange(...nl)
                        if line.hasPrefix("PREVIEW_STAGE "){let stage=String(line.dropFirst(14));DispatchQueue.main.async{if self?.cancelRequested==false{self?.stage=stage}}}
                        else if line.hasPrefix("ERROR "){failure=String(line.dropFirst(6))}
                    }
                    if pending.count>65536{pending.removeAll()}
                }
                p.waitUntilExit()
                let result=(p.terminationStatus==0 ? try? JSONDecoder().decode(EnhancementPreviewResult.self,from:Data(contentsOf:folder.appendingPathComponent("preview.json"))):nil)
                let detail=failure
                DispatchQueue.main.async{
                    guard let self=self else{return};self.process=nil;self.busy=false
                    if self.cancelRequested || p.terminationStatus==130{self.dispose();self.stage="cancelled"}
                    else if let result=result{self.result=result;self.stage="done"}
                    else{self.dispose();self.error=detail.isEmpty ? "Sample processing failed (exit "+String(p.terminationStatus)+")":detail}
                }
            }
        }catch{process=nil;busy=false;dispose();self.error=error.localizedDescription}
    }
}
struct EnhancementPreviewSheet:View{
    @ObservedObject var s:Studio
    @ObservedObject var preview:EnhancementPreviewController
    @Environment(\.dismiss) var dismiss
    @State var start:String
    @State private var length:Int=30
    func t(_ f:String,_ e:String)->String{s.tr(f,e)}
    func font(_ n:CGFloat,_ bold:Bool=false)->Font{s.fa ? .custom(bold ? "Vazirmatn-SemiBold":"Vazirmatn-Regular",size:n):.system(size:n,weight:bold ? .semibold:.regular)}
    var stageTitle:String{
        switch preview.stage{
        case "enhancement":return t("آماده‌سازی نمونه","Preparing sample")
        case "loading":return t("بارگذاری مدل","Loading model")
        case "original":return t("رونویسی صدای اصلی","Recognizing original")
        case "enhanced":return t("رونویسی صدای بهبودیافته","Recognizing enhanced")
        case "stopping":return t("در حال توقف","Stopping")
        case "cancelled":return t("نمونه لغو شد","Sample cancelled")
        default:return ""
        }
    }
    @Environment(\.colorScheme) private var scheme
    var accent:Color{scheme == .dark ? Color(red:0.32,green:0.66,blue:0.95):Color(red:0.09,green:0.42,blue:0.75)}
    var surface:Color{scheme == .dark ? Color(white:0.145):Color.white}
    var border:Color{Color.primary.opacity(0.10)}
    func previewSection<Content:View>(_ title:String,_ icon:String,@ViewBuilder content:()->Content)->some View{
        VStack(alignment:.leading,spacing:10){
            Label(title,systemImage:icon).font(font(12,true)).foregroundStyle(.primary)
            content()
        }.padding(12).frame(maxWidth:.infinity,minHeight:100,alignment:.topLeading)
            .background(surface,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(border))
    }
    func infoItem(_ title:String,_ value:String,_ icon:String)->some View{
        HStack(spacing:8){
            Image(systemName:icon).foregroundStyle(accent).frame(width:20)
            VStack(alignment:.leading,spacing:3){
                Text(title).font(font(10)).foregroundStyle(.secondary)
                Text(value).font(font(12,true)).lineLimit(2)
            }
            Spacer(minLength:0)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var validStart:Bool{guard let offset=TimecodeMask.seconds(start) else{return false};return offset<s.duration}
    var body:some View{
        VStack(alignment:.leading,spacing:0){
            HStack(alignment:.center,spacing:12){
                Image(systemName:"waveform.path").font(.system(size:22,weight:.medium)).foregroundStyle(accent)
                    .frame(width:44,height:44).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:12))
                VStack(alignment:.leading,spacing:4){
                    Text(t("مقایسه نمونه صدا","Audio sample comparison")).font(font(19,true))
                    Text(t("یک بازه یکسان با همان مدل و زبان؛ قبل از شروع پردازش اصلی.","Same interval, recognition model and language, before the full run.")).font(font(12)).foregroundStyle(.secondary)
                }
                Spacer(minLength:12)
                Button{preview.dispose();dismiss()}label:{Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(.secondary)}.buttonStyle(.plain).disabled(preview.busy).accessibilityLabel(t("بستن","Close"))
            }.padding(22)
            Divider()
            VStack(alignment:.leading,spacing:12){
                HStack(alignment:.top,spacing:12){
                    previewSection(t("زمان شروع نمونه","Sample start"),"clock"){
                        TimecodeField(value:$start,fa:s.fa,maximum:s.duration).frame(maxWidth:.infinity)
                    }
                    previewSection(t("مدت نمونه","Sample duration"),"timer"){
                        FullWidthSegments(values:s.fa ? [60,30,15]:[15,30,60],selection:$length,label:{n in s.fa ? TimecodeMask.local(String(n),true)+" ثانیه":String(n)+" sec"},font:font(12,true),accessibilityTitle:t("مدت نمونه","Sample duration"))
                    }
                }.disabled(preview.busy)
                Text(t("در انتهای فایل، مدت به مقدار موجود محدود می‌شود.","Clipped to the available audio at the end.")).font(font(11)).foregroundStyle(.secondary)
                HStack(spacing:12){
                    infoItem(t("مدل تشخیص گفتار","Recognition model"),s.names[s.model],"cpu")
                    Divider().frame(height:32)
                    infoItem(t("زبان گفتار","Language"),s.languageName(s.speechLanguage),"character.bubble")
                    Divider().frame(height:32)
                    infoItem(t("موتور بهبود صدا","Enhancement engine"),s.enhancement.engineDisplayName,"waveform.path")
                }.padding(12).background(surface,in:RoundedRectangle(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(border))
                if preview.busy{
                    VStack(spacing:12){
                        ProgressView().controlSize(.large).tint(accent)
                        Text(stageTitle).font(font(14,true))
                        Text(t("در حال آماده‌سازی دو نسخه برای مقایسه.","Preparing both versions for comparison.")).font(font(12)).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,minHeight:220)
                        .background(surface,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(border))
                }else if let result=preview.result{
                    HStack{
                        Label(t("بازه نمونه: ","Sample: ")+TimecodeMask.local(Studio.clock(result.start),s.fa)+" – "+TimecodeMask.local(Studio.clock(result.start+result.length),s.fa),systemImage:"clock").font(font(11))
                        Spacer()
                        Text(t("آماده‌سازی: ","Preparation: ")+TimecodeMask.local(String(format:"%.2f",result.preparationSeconds),s.fa)+t(" ثانیه"," s")).font(font(11))
                    }.foregroundStyle(.secondary)
                    HStack(alignment:.top,spacing:12){
                        sampleCard(t("صدای اصلی","Original"),"original",result.originalText,result.originalLanguage,result.originalSeconds)
                        sampleCard(t("صدای بهبودیافته","Enhanced"),"enhanced",result.enhancedText,result.enhancedLanguage,result.enhancedSeconds)
                    }
                }else{
                    VStack(spacing:12){
                        Image(systemName:preview.error.isEmpty ? "waveform.badge.magnifyingglass":"exclamationmark.triangle")
                            .font(.system(size:30,weight:.medium)).foregroundStyle(preview.error.isEmpty ? accent:Color.orange)
                            .frame(width:64,height:64).background(accent.opacity(0.09),in:RoundedRectangle(cornerRadius:16))
                        Text(!preview.error.isEmpty ? t("ساخت نمونه ناموفق بود","Sample generation failed"):preview.stage=="cancelled" ? stageTitle:t("نمونه‌ای برای مقایسه بسازید","Generate a sample to compare")).font(font(15,true))
                        Text(preview.error.isEmpty ? t("هر دو صدا را بشنوید و متن‌های استخراج‌شده را مقایسه کنید.","Listen to both versions and compare the transcripts."):preview.error)
                            .font(font(12)).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }.padding(20).frame(maxWidth:.infinity,minHeight:220)
                        .background(surface,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(border))
                }
                HStack(alignment:.top,spacing:8){
                    Image(systemName:"info.circle").foregroundStyle(accent)
                    Text(t("بهبود صدا همیشه دقت را بیشتر نمی‌کند. این نمونه کوتاه است و نویزگیری در بخش کامل ممکن است اندکی متفاوت باشد. فایل اصلی تغییر نمی‌کند.","Enhancement does not always improve accuracy. Noise estimates can differ slightly on full chunks. The original file is unchanged.")).font(font(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.padding(.vertical,4)
            }.padding(.horizontal,22).padding(.vertical,16)
            Divider()
            HStack(spacing:10){
                if preview.busy{
                    Button(t("لغو پردازش","Cancel processing")){preview.cancel()}.buttonStyle(.bordered).disabled(preview.stage=="stopping")
                }else{
                    Button{
                        if let media=s.audio,let offset=TimecodeMask.seconds(start),let folder=s.modelLocations[s.model]{
                            preview.start(media:media,start:offset,length:Double(length),model:s.ids[s.model],modelFolder:folder,language:s.speechLanguage,settings:s.enhancement)
                        }
                    }label:{Label(preview.result == nil ? t("ساخت نمونه","Generate sample"):t("ساخت دوباره","Regenerate"),systemImage:"waveform.badge.plus")}
                        .buttonStyle(.borderedProminent).disabled(!s.selectedReady || !validStart)
                    if preview.result != nil{
                        Button(t("استفاده از این تنظیمات","Use these settings")){preview.dispose();dismiss()}.buttonStyle(.bordered)
                    }
                }
                Spacer()
                Button(t("بازگشت","Back")){preview.dispose();dismiss()}.buttonStyle(.bordered).disabled(preview.busy)
            }.controlSize(.large).padding(.horizontal,22).padding(.vertical,15)
        }.frame(width:760).environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .interactiveDismissDisabled(preview.busy).onDisappear{if !preview.busy{preview.dispose()}}
        .font(font(13))
    }
    func sampleCard(_ title:String,_ variant:String,_ text:String,_ language:String,_ seconds:Double)->some View{
        VStack(alignment:.leading,spacing:9){
            HStack{Text(title).font(font(13,true));Spacer();Button{preview.play(variant)}label:{Label(preview.audition==variant ? t("توقف","Stop"):t("پخش","Play"),systemImage:preview.audition==variant ? "stop.fill":"play.fill")}.buttonStyle(.bordered)}
            Divider()
            ScrollView{Text(text.isEmpty ? t("گفتاری تشخیص داده نشد.","No speech recognized."):text)
                .font(font(13)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                .environment(\.layoutDirection,SegmentWritingDirection.isRTL(language,text) ? .rightToLeft:.leftToRight)
            }.frame(height:145)
            Text(t("زمان رونویسی: ","Recognition: ")+TimecodeMask.local(String(format:"%.2f",seconds),s.fa)+t(" ثانیه"," s")).font(font(11)).foregroundStyle(.secondary)
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.primary.opacity(0.12)))
    }
}

private struct TranscriptEndPosition:PreferenceKey{
    static var defaultValue:CGFloat = .greatestFiniteMagnitude
    static func reduce(value:inout CGFloat,nextValue:()->CGFloat){value=nextValue()}
}
private struct TranscriptScrollObserver:NSViewRepresentable{
    let onScroll:()->Void
    final class Coordinator{
        var action:()->Void
        var token:Any?
        init(_ action:@escaping()->Void){self.action=action}
        deinit{if let token=token{NSEvent.removeMonitor(token)}}
    }
    func makeCoordinator()->Coordinator{Coordinator(onScroll)}
    func makeNSView(context:Context)->NSView{
        let view=NSView()
        let c=context.coordinator
        c.token=NSEvent.addLocalMonitorForEvents(matching:.scrollWheel){[weak view,weak c] event in
            if let view=view,view.window===event.window,view.bounds.contains(view.convert(event.locationInWindow,from:nil)),
               abs(event.scrollingDeltaY)>0, event.momentumPhase == []{
                c?.action()
            }
            return event
        }
        return view
    }
    func updateNSView(_ nsView:NSView,context:Context){context.coordinator.action=onScroll}
    static func dismantleNSView(_ nsView:NSView,coordinator:Coordinator){
        if let token=coordinator.token{NSEvent.removeMonitor(token);coordinator.token=nil}
    }
}
// Local event targets for isolated playback UI regression tests only.
final class PlaybackClickProbeView:NSView{
    static var targets:[String:PlaybackClickProbeView]=[:]
    override func hitTest(_ point:NSPoint)->NSView?{nil}
}
struct PlaybackClickProbe:NSViewRepresentable{
    let id:String
    func makeNSView(context:Context)->PlaybackClickProbeView{
        let view=PlaybackClickProbeView();PlaybackClickProbeView.targets[id]=view;return view
    }
    func updateNSView(_ view:PlaybackClickProbeView,context:Context){PlaybackClickProbeView.targets[id]=view}
}
extension View{
    @ViewBuilder func playbackClickProbe(_ id:String)->some View{
        if CommandLine.arguments.contains("--test-zero-length-player-ui") || CommandLine.arguments.contains("--test-contextual-navigation-ui") || CommandLine.arguments.contains("--test-stability-ui"){self.background(PlaybackClickProbe(id:id))}
        else{self}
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
    private var continuous:Bool{get{s.reviewModeContinuous} nonmutating set{s.reviewModeContinuous=newValue}}
    private var reviewFilter:ReviewFilter{get{s.reviewFilterSelection} nonmutating set{s.reviewFilterSelection=newValue}}
    private var search:String{get{s.reviewQuery} nonmutating set{s.reviewQuery=newValue}}
    private struct SearchHit:Equatable{let id:String;let occurrence:Int}
    @State private var searchHits:[SearchHit]=[]
    @State private var searchIndex=0
    @State private var searchJump=UUID()
    @State private var latestJump=UUID()
    @State private var atLatest=true
    @State private var seenCount=0
    private var activeHit:SearchHit?{searchHits.indices.contains(searchIndex) ? searchHits[searchIndex]:nil}
    private var searching:Bool{!search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    private func refreshSearch(reset:Bool=false){
        let prior=activeHit
        var hits:[SearchHit]=[]
        if searching,let regex=TranscriptSearchMatch.expression(search){
            if continuous{
                let value=TranscriptExport.clean(matchingSegments,s.edits)
                hits=TranscriptSearchMatch.ranges(regex,in:value).indices.map{SearchHit(id:"continuous",occurrence:$0)}
            }else{
                for seg in matchingSegments{
                    hits += TranscriptSearchMatch.ranges(regex,in:s.segmentText(seg)).indices.map{SearchHit(id:seg.id,occurrence:$0)}
                }
            }
        }
        if hits != searchHits || reset{
            searchHits=hits
            searchIndex=reset ? 0:(prior.flatMap{hits.firstIndex(of:$0)} ?? min(searchIndex,max(0,hits.count-1)))
        }
        if reset && searching{
            followLive=false;followPlayback=false
            if !hits.isEmpty{searchJump=UUID()}
        }
    }
    private func moveSearch(_ delta:Int){
        guard !searchHits.isEmpty else{return}
        s.page = .transcript;followLive=false;followPlayback=false
        searchIndex=(searchIndex+delta+searchHits.count)%searchHits.count
        searchJump=UUID()
    }
    private func latest(){
        if s.editingID != nil && !s.finishEditing(){return}
        reviewFilter = .all;search="";followPlayback=false;followLive=true
        latestJump=UUID();seenCount=s.segmentCount
    }
    private func markLatest(_ value:Bool){
        if atLatest != value{atLatest=value}
        if value && seenCount != s.segmentCount{seenCount=s.segmentCount}
    }
    private var latestButton:some View{
        Button{latest()}label:{
            HStack(spacing:6){
                Image(systemName:"arrow.down.to.line")
                Text(t("آخرین متن","Latest text")).font(uiFont(12,.medium))
                if s.segmentCount>seenCount{Text(localizedDigits(String(s.segmentCount-seenCount))).font(uiFont(11,.semibold)).padding(.horizontal,6).background(accent.opacity(0.15),in:Capsule())}
            }.foregroundStyle(accent).padding(.horizontal,13).padding(.vertical,9)
                .background(surface,in:Capsule()).overlay(Capsule().strokeBorder(accent.opacity(0.35))).shadow(color:.black.opacity(0.12),radius:5,y:2)
        }.buttonStyle(.plain).help(t("بازگشت به آخرین متن استخراج‌شده","Jump to latest transcript")).accessibilityIdentifier("transcript-jump-latest").playbackClickProbe("search-latest")
    }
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
    @State private var enhancementExpanded=CommandLine.arguments.contains("--test-enhancement-preview")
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
    private let pageInset:CGFloat=18
    @State private var sidebarWanted:CGFloat=252
    @State private var inspectorWanted:CGFloat=330
    @State private var sidebarDrag:CGFloat?
    @State private var inspectorDrag:CGFloat?

    var body:some View {
        GeometryReader{geo in
            let showInspector=s.inspectorVisible && (s.audio != nil || s.segmentCount>0 || s.busy) && (s.page ?? .transcript) == .transcript
            let compactSidebar=geo.size.height<760
            let w=WorkspaceWidths(total:geo.size.width,showSidebar:true,showInspector:showInspector,sidebarWanted:geo.size.width<1000 ? min(sidebarWanted,218):sidebarWanted,inspectorWanted:inspectorWanted)
            HStack(spacing:0){
                Group{
                    VStack(alignment:.leading,spacing:10){
                        sidebarSearch
                        ScrollView{
                            VStack(alignment:.leading,spacing:7){
                                sidebarRow(.transcript,t("استودیوی رونویسی","Studio"),"waveform",compact:compactSidebar)
                                sidebarRow(.models,t("مدل‌ها","Models"),"square.3.layers.3d",compact:compactSidebar)
                                sidebarRow(.dictionary,t("فرهنگ اصلاحات","Corrections"),"book.closed",compact:compactSidebar)
                                sidebarRow(.settings,t("تنظیمات","Settings"),"gearshape",compact:compactSidebar)
                                sidebarRow(.about,t("درباره","About"),"info.circle",compact:compactSidebar)
                                Divider().padding(.vertical,4)
                                if !s.completed.isEmpty{sidebarReviewProgress(compact:compactSidebar)}
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,2)
                        }.scrollIndicators(.automatic).frame(maxHeight:.infinity)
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
                        if compactSidebar{compactMonitorWidget}else{monitorWidget}
                    }.padding(10).frame(width:w.sidebar,height:geo.size.height)
                        .background(surface).clipped()
                    resizeDivider(isSidebar:true,actual:w.sidebar)
                }
                VStack(spacing:0){
                    if let reason=pressureReason{pressureBanner(reason).fixedSize(horizontal:false,vertical:true).layoutPriority(2)}
                    GeometryReader{remaining in
                        Group{
                            switch s.page ?? .transcript{
                            case .transcript: workspace(w,height:remaining.size.height)
                            case .models: management
                            case .dictionary: dictionaryPage(w.detail)
                            case .settings: preferences
                            case .about: aboutPage
                            case .monitor: monitoring
                            }
                        }.frame(width:remaining.size.width,height:remaining.size.height,alignment:.top)
                    }.layoutPriority(1)
                }
                .frame(width:w.detail,height:geo.size.height)
                .overlay(alignment:.bottomLeading){
                    if (s.page ?? .transcript) != .transcript{
                        dockedNotice(width:w.detail)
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
        .onChange(of:s.testPressurePulse){_,_ in
            if s.captureMode && CommandLine.arguments.contains("--test-stability-ui"){
                pressureReason=t("فشار حافظه توسط macOS گزارش شده است.","macOS reported memory pressure.")
            }
        }
        .onChange(of:monitor.memoryPressure){_,_ in checkProcessingPressure()}
        .onChange(of:monitor.current.thermal){_,_ in checkProcessingPressure()}
        .onChange(of:s.state){_,state in
            if state == .loading{pressureOffered=false;pressureReason=nil;checkProcessingPressure()}
            else if !s.busy{pressureOffered=false;pressureReason=nil}
        }
        .onChange(of:s.processingProfile){_,profile in if profile == .light{pressureReason=nil}}
        .alert(segmentConfirmation?.restoreRaw == true ? t("بازگرداندن متن خام؟","Restore original text?"):t("حذف قطعه از خروجی؟","Exclude segment from output?"),
            isPresented:Binding(get:{segmentConfirmation != nil},set:{if !$0{segmentConfirmation=nil}}),presenting:segmentConfirmation){request in
                Button(t("انصراف","Cancel"),role:.cancel){segmentConfirmation=nil}
                Button(request.restoreRaw ? t("بازگردانی","Restore"):t("حذف از خروجی","Exclude"),role:.destructive){
                    s.performSegmentChange(request.seg,restoreRaw:request.restoreRaw,confirmed:true);segmentConfirmation=nil
                }
            }message:{request in
                Text(request.restoreRaw ? t("اصلاحات این قطعه با متن اولیه جایگزین می‌شوند.","Edits in this segment will be replaced by the original text."):t("قطعه از خروجی کنار گذاشته می‌شود و از فیلتر حذف‌شده‌ها قابل بازگردانی است. فایل صوتی و متن خام محفوظ می‌مانند.","This segment is excluded from output and can be restored from the Excluded filter. Audio and original text remain intact."))
            }
        .sheet(isPresented:$s.previewOpen,onDismiss:{s.closeEnhancementPreview()}){
            EnhancementPreviewSheet(s:s,preview:s.preview,start:Studio.clock(s.parseStart() ?? 0))
        }
    }

    @State private var pressureReason:String?
    @State private var pressureOffered=false
    private func checkProcessingPressure(){
        guard s.busy,!s.captureMode,!pressureOffered,s.processingProfile != .light else{return}
        let hot=monitor.current.thermal == .serious || monitor.current.thermal == .critical
        guard hot || monitor.memoryPressure>0 else{return}
        pressureOffered=true
        pressureReason=monitor.memoryPressure>0 ? t("فشار حافظه توسط macOS گزارش شده است.","macOS reported memory pressure."):t("فشار حرارتی دستگاه بالا رفته است.","System thermal pressure has increased.")
    }
    func pressureBanner(_ reason:String)->some View{
        VStack(alignment:.leading,spacing:8){
            HStack(alignment:.top,spacing:8){
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment:.leading,spacing:4){
                    Text(reason).font(uiFont(12,.semibold)).fixedSize(horizontal:false,vertical:true)
                    Text(t("حالت کم‌فشار می‌تواند بار CPU را کم کند و از قطعه بعدی اعمال می‌شود؛ حافظه مدل و بار GPU لزوما کمتر نمی‌شود.","Gentle mode reduces CPU work from the next chunk; model RAM and GPU pressure may not decrease.")).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            ViewThatFits(in:.horizontal){
                HStack(spacing:8){pressureGentleButton;pressureKeepButton}
                VStack(alignment:.leading,spacing:6){pressureGentleButton;pressureKeepButton}
            }.font(uiFont(11))
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(surface,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.orange.opacity(0.45)))
        .padding(.horizontal,12).padding(.vertical,8).playbackClickProbe("pressure-banner")
    }
    var pressureGentleButton:some View{
        Button(t("حالت کم‌فشار","Gentle mode")){s.setProcessingProfile(.light);if s.processingProfile == .light{pressureReason=nil}}
            .buttonStyle(.borderedProminent).playbackClickProbe("pressure-gentle").accessibilityIdentifier("pressure-gentle")
    }
    var pressureKeepButton:some View{
        Button(t("ادامه حالت فعلی","Keep current mode")){pressureReason=nil}
            .buttonStyle(.bordered).playbackClickProbe("pressure-keep").accessibilityIdentifier("pressure-keep")
    }
    @ViewBuilder func dockedNotice(width:CGFloat)->some View{
        if let notice=s.visibleNotice{
            noticeCard(notice)
                .frame(width:min(360,max(220,width-20)))
                .padding(8)
                .id(notice.id)
                .accessibilityIdentifier("workspace-notice")
        }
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
                        sidebarWanted=max(160,min(340,(sidebarDrag ?? actual)+direction*value.translation.width))
                    }else{
                        if inspectorDrag==nil{inspectorDrag=actual}
                        inspectorWanted=max(250,min(370,(inspectorDrag ?? actual)-direction*value.translation.width))
                    }
                }
                .onEnded{_ in if isSidebar{sidebarDrag=nil}else{inspectorDrag=nil}})
            .accessibilityLabel(isSidebar ? t("تغییر عرض سایدبار","Resize sidebar"):t("تغییر عرض تنظیمات","Resize inspector"))
            .accessibilityAdjustableAction{direction in
                let delta:CGFloat=direction == .increment ? 12:-12
                if isSidebar{sidebarWanted=max(160,min(340,actual+delta))}
                else{inspectorWanted=max(250,min(370,actual+delta))}
            }
    }

    func sidebarRow(_ page:WorkspacePage,_ title:String,_ icon:String,compact:Bool=false)->some View{
        Button{s.page=page}label:{
            HStack(spacing:10){
                Image(systemName:icon).font(.system(size:16,weight:.medium)).frame(width:20)
                Text(title).font(uiFont(13,.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:0)
            }.foregroundStyle(s.page==page ? Color.white:Color.primary)
                .padding(.horizontal,11).frame(height:compact ? 32:39).contentShape(Rectangle())
                .background{if s.page==page{RoundedRectangle(cornerRadius:10).fill(actionColor)}}
        }.buttonStyle(.plain).accessibilityAddTraits(s.page==page ? .isSelected:[])
    }
    var primaryAction:some View{
        Group{
            if s.busy {
                Button(role:.destructive){s.stop()}label:{Label(t("توقف تبدیل","Stop transcription"),systemImage:"stop.fill").font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48).foregroundStyle(.white).background(Color(red:0.72,green:0.23,blue:0.25),in:RoundedRectangle(cornerRadius:11))}
                    .buttonStyle(.plain).disabled(s.state == .stopping).opacity(s.state == .stopping ? 0.5:1)
            }else if s.autoStarting{
                Button{s.pauseDownload()}label:{Label(t("توقف دریافت مدل","Pause model setup"),systemImage:"pause.fill").font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48).foregroundStyle(.white).background(actionColor,in:RoundedRectangle(cornerRadius:11))}.buttonStyle(.plain)
            }else{
                Button{_=s.requestStart()}label:{
                    Label(s.canResume ? t("ادامه استخراج متن","Resume transcription"):s.selectedReady ? t("شروع تبدیل","Transcribe"):!s.catalog[s.model].obtainable ? t("مدل در دسترس نیست","Model unavailable"):t("دریافت و تبدیل","Get model & transcribe"),systemImage:s.canResume || s.selectedReady ? "play.fill":"arrow.down.circle")
                        .font(uiFont(15,.semibold)).frame(maxWidth:.infinity).frame(height:48)
                        .foregroundStyle(.white).background(actionColor,in:RoundedRectangle(cornerRadius:11))
                }.buttonStyle(.plain).disabled((!s.canResume && !s.canRequestStart) || s.dialogOpen).opacity(s.canResume || s.canRequestStart ? 1:0.45)
                .keyboardShortcut(.return,modifiers:[.command])
            }
        }
    }
    @State private var compactMetricsOpen=false
    func workspace(_ w:WorkspaceWidths,height:CGFloat)->some View{
        HStack(spacing:0){
            VStack(spacing:height<740 ? 7:14){
                HStack(alignment:.center,spacing:10){
                    VStack(alignment:.leading,spacing:4){
                        Text(s.audio?.deletingPathExtension().lastPathComponent ?? t("استودیوی رونویسی","Transcription studio")).font(uiFont(w.transcript<500 ? 17:23,.semibold)).lineLimit(1)
                        HStack(spacing:8){
                            Text(t("رونویسی، ویرایش و خروجی","Transcribe, edit and export")).font(uiFont(12)).foregroundStyle(.secondary).lineLimit(1)
                            if s.projectSaveState != .none{Circle().fill(Color.secondary.opacity(0.5)).frame(width:3,height:3);saveIndicator}
                        }
                    }
                    Spacer(minLength:0)
                    workspaceHeaderButton(t("باز کردن پروژه","Open project"),"folder",enabled:!s.busy && !s.autoStarting && !s.dialogOpen){s.openProject()}
                    workspaceHeaderButton(t("ذخیره پروژه","Save project"),"square.and.arrow.down",enabled:s.audio != nil && !s.dialogOpen){s.saveProjectManually()}
                    if s.workspaceVisibility.showCompletedToggle{
                        completedDetailsToggle(w.transcript)
                    }
                    workspaceHeaderButton(t("نمایش تنظیمات پردازش","Toggle inspector"),s.fa ? "sidebar.left":"sidebar.right"){s.inspectorVisible.toggle()}
                }
                if s.workspaceVisibility.showProcessingCard && (s.audio != nil || s.segmentCount>0 || s.busy){
                    if height<740 || w.transcript<500{compactTimeline}
                    else{timeline(w.transcript)}
                }
                transcriptArea(w.transcript)
                    .layoutPriority(1)
                    .overlay(alignment:.bottomLeading){dockedNotice(width:w.transcript-20)}
                if s.audio != nil || s.segmentCount>0{
                    VStack(spacing:6){playbackCaption(w.transcript);playerBar}.fixedSize(horizontal:false,vertical:true)
                }
            }.padding(w.transcript<460 ? 10:18).frame(width:w.transcript,height:height,alignment:.top).clipped()
            if w.inspector>0{
                resizeDivider(isSidebar:false,actual:w.inspector)
                inspector.frame(width:w.inspector).frame(maxHeight:.infinity).clipped()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(base).clipped()
    }

    func workspaceHeaderButton(_ title:String,_ icon:String,enabled:Bool=true,action:@escaping()->Void)->some View{
        Button(action:action){
            Image(systemName:icon).font(.system(size:13,weight:.medium)).foregroundStyle(Color.secondary)
                .frame(width:34,height:32).background(raised,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(outline)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1:0.45).help(title).accessibilityLabel(title)
    }
    func completedDetailsToggle(_ width:CGFloat)->some View{
        let expanded=s.completedDetailsVisible
        let title=expanded ? t("جمع کردن جزئیات تبدیل","Hide transcription details"):t("نمایش جزئیات تبدیل تکمیل‌شده","Show completed transcription details")
        return Button{
            withAnimation(.easeInOut(duration:0.18)){s.completedDetailsVisible.toggle()}
        }label:{
            HStack(spacing:5){
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                if width>=650{Text(t("تبدیل تکمیل شد","Transcription complete")).font(uiFont(11,.medium)).lineLimit(1)}
                Image(systemName:expanded ? "chevron.up":"chevron.down").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal,9).frame(height:32)
                .background(raised,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityValue(expanded ? t("باز","Expanded"):t("جمع‌شده","Collapsed"))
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
    var compactTimeline:some View{
        let fraction=max(0,min(1,s.autoStarting ? s.preparationFraction ?? s.transferFraction:s.state == .loading ? s.startupFraction ?? 0:s.progress/100))
        return VStack(alignment:.leading,spacing:6){
            HStack(spacing:7){
                Text(s.autoStarting ? s.downloadTitle:s.stateTitle).font(uiFont(12,.semibold)).lineLimit(1)
                Spacer(minLength:2)
                Text(s.state == .loading && s.startupFraction==nil ? "…":localizedDigits(String(Int(fraction*100)))+"%").font(uiFont(12,.medium)).monospacedDigit()
                Button{compactMetricsOpen.toggle()}label:{Image(systemName:"chart.bar.xaxis").foregroundStyle(accent)}
                    .buttonStyle(.plain).help(t("جزئیات پردازش","Processing details"))
                    .popover(isPresented:$compactMetricsOpen){
                        VStack(alignment:.leading,spacing:12){
                            Label(s.names[s.model],systemImage:"cpu").font(uiFont(13,.semibold))
                            timeMetrics(2)
                        }.padding(16).frame(width:285)
                    }
            }
            if (s.autoStarting && s.preparingModel && s.preparationFraction==nil) || (s.state == .loading && s.startupFraction==nil){ProgressView().controlSize(.small)}
            else{ProgressView(value:fraction).tint(accent)}
            if s.enhancementStage && s.busy{enhancementStageView}
            if s.state == .failed{
                Button{s.notify(.error,.transcription,t("پردازش ناموفق بود","Transcription failed"),s.error)}label:{
                    Label(t("مشاهده جزئیات خطا","View error details"),systemImage:"exclamationmark.circle").font(uiFont(11))
                }.buttonStyle(.plain).foregroundStyle(.red)
            }
        }.padding(9).background(surface,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(outline))
    }
    func timeline(_ width:CGFloat)->some View{
        let fraction=max(0,min(1,s.autoStarting ? s.preparationFraction ?? s.transferFraction:s.state == .loading ? s.startupFraction ?? 0:s.progress/100))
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
            if s.enhancementStage && s.busy{enhancementStageView}
            if s.state == .failed{Button{s.notify(.error,.transcription,t("پردازش ناموفق بود","Transcription failed"),s.error)}label:{Label(t("مشاهده جزئیات خطا","View error details"),systemImage:"exclamationmark.circle")}.buttonStyle(.borderless).font(uiFont(12,.medium)).foregroundStyle(.red)}
        }.padding(15).background(surface,in:RoundedRectangle(cornerRadius:15)).overlay(RoundedRectangle(cornerRadius:15).strokeBorder(outline))
    }
    func progressBlock(_ fraction:Double)->some View{
        HStack(spacing:12){
            VStack(alignment:.leading,spacing:8){
                Text(s.autoStarting ? s.downloadTitle:s.stateTitle).font(uiFont(14,.semibold)).lineLimit(2)
                if (s.autoStarting && s.preparingModel && s.preparationFraction==nil) || (s.state == .loading && s.startupFraction==nil){ProgressView().controlSize(.small)}else{ProgressView(value:fraction).tint(accent)}
            }.frame(maxWidth:.infinity,alignment:.leading)
            ZStack{
                Circle().stroke(raised,lineWidth:7)
                Circle().trim(from:0,to:fraction).stroke(accent,style:StrokeStyle(lineWidth:7,lineCap:.round)).rotationEffect(.degrees(-90))
                Text((s.autoStarting && s.preparingModel && s.preparationFraction==nil) || (s.state == .loading && s.startupFraction==nil) ? "…":localizedDigits(String(Int(fraction*100)))+"%").font(uiFont(15,.semibold)).monospacedDigit()
            }.frame(width:60,height:60).accessibilityLabel(t("پیشرفت پردازش","Transcription progress"))
        }
    }
    func timeMetrics(_ columns:Int)->some View{
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:10,alignment:.leading),count:columns),spacing:9){
            metric(t("پردازش‌شده","Processed"),Studio.clock(s.coveredAudio))
            metric(t("باقی‌مانده صوت","Remaining audio"),s.duration>0 ? Studio.clock(s.remainingAudio):"—")
            metric(t("زمان پردازش","Elapsed"),Studio.clock(s.elapsed))
            metric(t("برآورد پایان","ETA"),s.eta.map(Studio.clock) ?? "—")
            if s.jobEnhancement.enabled{metric(t("زمان بهبود صدا","Enhancement time"),Studio.clock(s.enhancementSeconds))}
        }
    }

    func metric(_ caption:String,_ value:String)->some View{
        VStack(alignment:.leading,spacing:5){
            Text(caption).font(uiFont(11)).foregroundStyle(.secondary).lineLimit(2)
            Text(localizedDigits(value)).font(numberFont).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText()).environment(\.layoutDirection,.leftToRight)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    var matchingSegments:[LiveSegment]{s.reviewVisibleSegments}
    var reviewCounts:[ReviewFilter:Int]{s.reviewStatusCounts}
    func selectReviewFilter(_ value:ReviewFilter){
        if s.selectReviewStatus(value){jumpID=nil}
    }
    func toolbarMenuLabel(_ title:String,_ symbol:String,compact:Bool,menu:Bool=true)->some View{
        HStack(spacing:6){
            Image(systemName:symbol).font(.system(size:12,weight:.medium))
            if !compact{Text(title).font(uiFont(12,.medium)).lineLimit(1)}
            if menu{Image(systemName:"chevron.down").font(.system(size:8,weight:.semibold)).foregroundStyle(.secondary)}
        }.padding(.horizontal,9).frame(height:32)
            .foregroundStyle(Color.primary)
            .background(raised.opacity(0.55),in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(outline))
            .accessibilityLabel(title)
    }
    var jumpChoices:[ChoiceItem]{
        [ChoiceItem(id:"first",title:t("اولین رکورد","First segment"),icon:"backward.end",enabled:!s.includedSegments.isEmpty),
         ChoiceItem(id:"edited",title:t("آخرین ویرایش","Last edited"),icon:"pencil",enabled:s.lastEditTarget != nil),
         ChoiceItem(id:"approved",title:t("آخرین تایید","Last approved"),icon:"checkmark.seal",enabled:s.lastApprovalTarget != nil),
         ChoiceItem(id:"pending",title:t("اولین بازبینی‌نشده","First unreviewed"),icon:"circle",enabled:s.includedSegments.contains(where:{!s.approvedIDs.contains($0.id)})),
         ChoiceItem(id:"last",title:t("آخرین رکورد","Last segment"),icon:"forward.end",enabled:!s.includedSegments.isEmpty)]
    }
    var exportChoices:[ChoiceItem]{
        let ready = !s.completed.isEmpty
        return [ChoiceItem(id:"txt",title:t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)"),icon:"doc.text",enabled:ready),
         ChoiceItem(id:"srt",title:t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)"),icon:"captions.bubble",enabled:ready),
         ChoiceItem(id:"txtAs",title:t("ذخیره متن با نام دیگر…","Save text as…"),icon:"square.and.arrow.down",enabled:ready),
         ChoiceItem(id:"srtAs",title:t("ذخیره زیرنویس با نام دیگر…","Save subtitles as…"),icon:"square.and.arrow.down",enabled:ready),
         ChoiceItem(id:"project",title:t("ذخیره پروژه","Save project"),icon:"folder",enabled:s.audio != nil),
         ChoiceItem(id:"projectAs",title:t("ذخیره پروژه با نام دیگر…","Save project as…"),icon:"folder.badge.plus",enabled:s.audio != nil && !s.busy),
         ChoiceItem(id:"copy",title:t("کپی متن ویرایش‌شده","Copy edited text"),icon:"doc.on.doc",enabled:ready),
         ChoiceItem(id:"rawTXT",title:t("متن خام (TXT)","Raw transcript (TXT)"),icon:"doc",enabled:s.stem != nil),
         ChoiceItem(id:"rawSRT",title:t("زیرنویس خام (SRT)","Raw subtitles (SRT)"),icon:"captions.bubble",enabled:s.stem != nil),
         ChoiceItem(id:"log",title:t("باز کردن گزارش","Open log"),icon:"list.bullet.rectangle",enabled:s.stem != nil)]
    }
    func chooseToolbar(_ id:String){
        switch id{
        case "first":jumpTo(s.includedSegments.first?.id)
        case "edited":jumpTo(s.lastEditTarget)
        case "approved":jumpTo(s.lastApprovalTarget)
        case "pending":jumpTo(s.includedSegments.first(where:{!s.approvedIDs.contains($0.id)})?.id)
        case "last":jumpTo(s.includedSegments.last?.id)
        case "txt":s.exportEdited(false)
        case "srt":s.exportEdited(true)
        case "txtAs":s.exportEdited(false,saveAs:true)
        case "srtAs":s.exportEdited(true,saveAs:true)
        case "project":s.saveProjectManually()
        case "projectAs":s.saveProjectManually(saveAs:true)
        case "copy":s.copyTranscript()
        case "rawTXT":s.openResult("txt")
        case "rawSRT":s.openResult("srt")
        case "log":s.openResult("log")
        default:break
        }
    }
    func toolbarChoice(_ title:String,_ icon:String,_ items:[ChoiceItem],compact:Bool)->some View{
        ChoiceRow(title:title,icon:icon,value:title,items:items,selection:"",fa:s.fa,enabled:items.contains(where:{$0.enabled}),searchable:false,compact:compact,actionMenu:true,choose:chooseToolbar)
            .fixedSize().help(title)
    }
    func toolbarActions(compact:Bool)->some View{
        HStack(spacing:7){
            if s.busy{
                Button{followLive.toggle()}label:{toolbarMenuLabel(t("دنبال کردن استخراج زنده","Follow transcription"),followLive ? "link.circle.fill":"link.circle",compact:true,menu:false)}
                    .buttonStyle(.plain).foregroundStyle(followLive ? accent:Color.secondary).help(t("دنبال کردن استخراج زنده","Follow transcription"))
            }
            if !s.completed.isEmpty{
                toolbarChoice(t("پیمایش","Jump"),"arrow.up.arrow.down",jumpChoices,compact:compact)
                Button{s.copyTranscript()}label:{toolbarMenuLabel(t("کپی","Copy"),"doc.on.doc",compact:true,menu:false)}.buttonStyle(.plain).help(t("کپی متن ویرایش‌شده","Copy edited text"))
            }
            toolbarChoice(t("خروجی","Export"),"square.and.arrow.up",exportChoices,compact:compact)
        }
    }
    var compactReviewActions:some View{
        HStack(spacing:5){
            if s.busy{
                Button{followLive.toggle()}label:{toolbarMenuLabel(t("دنبال کردن استخراج زنده","Follow transcription"),followLive ? "link.circle.fill":"link.circle",compact:true,menu:false)}.buttonStyle(.plain)
            }
            toolbarChoice(t("ابزارها","Tools"),"ellipsis.circle",jumpChoices+exportChoices,compact:true)
        }
    }
    func reviewChip(_ value:ReviewFilter,_ title:String,_ symbol:String,_ tint:Color,count:Int)->some View{
        let selected=reviewFilter==value
        return Button{selectReviewFilter(value)}label:{
            HStack(spacing:5){
                Image(systemName:symbol).font(.system(size:11,weight:.medium)).foregroundStyle(selected ? tint:Color.secondary)
                Text(title).font(uiFont(12,.medium)).lineLimit(1).minimumScaleFactor(0.7)
                Text(localizedDigits(String(count))).font(uiFont(11,.semibold).monospacedDigit())
                    .padding(.horizontal,6).padding(.vertical,2)
                    .background(selected ? tint.opacity(0.15):Color.primary.opacity(0.06),in:Capsule())
            }.foregroundStyle(selected ? tint:Color.secondary)
                .padding(.horizontal,6).frame(maxWidth:.infinity).frame(height:30)
                .background(selected ? tint.opacity(0.10):surface,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(selected ? tint.opacity(0.6):outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected:[])
            .accessibilityLabel((value == .unreviewed ? t("نیازمند بازبینی","Needs review"):title)+" "+localizedDigits(String(count)))
            .help(value == .unreviewed ? t("رکوردهای تاییدنشده","Segments not yet approved"):title)
    }
    func reviewChips(_ width:CGFloat)->some View{
        let counts=reviewCounts
        let columns=width>=680 ? 5:3
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:6),count:columns),alignment:.leading,spacing:6){
            reviewChip(.all,t("همه","All"),"list.bullet",accent,count:counts[.all] ?? 0)
            reviewChip(.unreviewed,width<520 ? t("بازبینی","Review"):t("نیازمند بازبینی","Needs review"),"circle.dashed",accent,count:counts[.unreviewed] ?? 0)
            reviewChip(.approved,t("تاییدشده","Approved"),"checkmark.seal",.green,count:counts[.approved] ?? 0)
            reviewChip(.edited,t("ویرایش‌شده","Edited"),"pencil",.orange,count:counts[.edited] ?? 0)
            reviewChip(.excluded,t("حذف‌شده","Excluded"),"trash",.red,count:counts[.excluded] ?? 0)
        }
    }
    @State private var reviewProgressOverride:Bool?
    @State private var reviewHoverTime:Double?
    func reviewTimeColor(_ state:ReviewTimeState)->Color{
        switch state{case .approved:return .green;case .excluded:return .red;case .edited:return .orange;case .pending:return Color.secondary.opacity(0.55)}
    }
    func reviewTimeName(_ state:ReviewTimeState)->String{
        switch state{case .approved:return t("تاییدشده","Approved");case .excluded:return t("حذف‌شده","Excluded");case .edited:return t("ویرایش‌شده، نیازمند تایید","Edited, needs approval");case .pending:return t("نیازمند بازبینی","Needs review")}
    }
    func reviewClock(_ seconds:Double)->String{localizedDigits(Studio.clock(seconds))}
    func reviewNavigate(_ seg:LiveSegment?,seekToStart:Bool=true){
        guard let seg=seg,s.navigateReview(seg,seekToStart:seekToStart) else{return}
        s.page = .transcript;followLive=false;followPlayback=false;jumpID=seg.id;jumpToken=UUID()
    }
    func reviewMetric(_ label:String,_ seconds:Double,_ color:Color)->some View{
        VStack(alignment:.leading,spacing:2){
            Text(label).font(uiFont(10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            Text(reviewClock(seconds)).font(uiFont(13,.semibold).monospacedDigit()).foregroundStyle(color)
                .environment(\.layoutDirection,.leftToRight)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    func reviewJumpButton(_ title:String,_ symbol:String,_ target:LiveSegment?,seekToStart:Bool=true)->some View{
        Button{reviewNavigate(target,seekToStart:seekToStart)}label:{
            Image(systemName:symbol).font(.system(size:12,weight:.medium))
                .foregroundStyle(target == nil ? Color.secondary:accent)
                .frame(width:30,height:27).background(raised,in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(outline))
        }.buttonStyle(.plain).disabled(target==nil).help(title).accessibilityLabel(title)
    }
    func reviewTrack(_ timeline:ReviewTimeline,_ current:Double)->some View{
        GeometryReader{geo in
            let scale=geo.size.width/max(0.001,timeline.end)
            ZStack(alignment:.topLeading){
                RoundedRectangle(cornerRadius:4).fill(Color.secondary.opacity(0.12)).frame(height:10).offset(y:5)
                Canvas{ctx,size in
                    for span in timeline.spans{
                        let x=CGFloat(span.start)*scale,w=max(0,CGFloat(span.end-span.start)*scale)
                        ctx.fill(Path(CGRect(x:x,y:5,width:w,height:10)),with:.color(reviewTimeColor(span.state)))
                    }
                }.clipShape(Rectangle())
                let marker=max(0,min(geo.size.width,CGFloat(current)*scale))
                Rectangle().fill(accent).frame(width:2,height:20).offset(x:max(0,min(geo.size.width-2,marker-1)))
                if let hover=reviewHoverTime{
                    Rectangle().fill(Color.primary.opacity(0.65)).frame(width:1,height:20).offset(x:max(0,min(geo.size.width-1,CGFloat(hover)*scale)))
                }
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onEnded{v in reviewNavigate(timeline.target(at:timeline.time(at:Double(v.location.x/max(1,geo.size.width)))))})
                .onContinuousHover{phase in
                    switch phase{
                    case .active(let point):reviewHoverTime=timeline.time(at:Double(point.x/max(1,geo.size.width)))
                    case .ended:reviewHoverTime=nil
                    }
                }
        }.frame(height:20).environment(\.layoutDirection,.leftToRight)
            .accessibilityLabel(t("خط زمانی بازبینی","Review timeline"))
            .accessibilityValue(localizedDigits(String(Int(timeline.fraction*100)))+"%")
            .accessibilityHint(t("برای پیمایش روی خط زمانی کلیک کنید.","Click the timeline to navigate."))
    }
    func reviewProgress(_ width:CGFloat)->some View{
        let timeline=s.reviewTimeline
        let current=s.completed.first(where:{$0.id==s.editingID})?.start ?? s.playbackTime
        let hover=reviewHoverTime.flatMap{timeline.target(at:$0)}
        let expanded=reviewProgressOverride ?? (width>=650)
        return VStack(alignment:.leading,spacing:6){
            HStack(spacing:6){
                Button{withAnimation(.easeInOut(duration:0.15)){reviewProgressOverride = !expanded}}label:{
                    HStack(spacing:5){
                        Image(systemName:"chart.bar.xaxis")
                        Text(t("پیشرفت بازبینی","Review progress")).font(uiFont(11,.semibold)).lineLimit(1)
                        Image(systemName:expanded ? "chevron.up":"chevron.down").font(.system(size:9,weight:.semibold))
                    }.foregroundStyle(accent)
                }.buttonStyle(.plain)
                Text(localizedDigits(String(Int(timeline.fraction*100)))+"%").font(uiFont(12,.semibold).monospacedDigit())
                    .foregroundStyle(timeline.fraction==1 ? Color.green:accent)
                    .help(t("نسبت زمان بازبینی‌شده به متن آماده","Reviewed time divided by committed speech time"))
                Spacer(minLength:0)
                reviewJumpButton(t("اولین بخش بررسی‌نشده","First unreviewed segment"),"backward.end",timeline.firstPending)
                reviewJumpButton(t("بخش بعدی بررسی‌نشده","Next unreviewed segment"),"forward.end",timeline.nextPending(after:current))
                reviewJumpButton(t("موقعیت فعلی پخش","Current playback position"),"scope",timeline.target(at:s.playbackTime),seekToStart:false)
            }
            if expanded{
                let metrics=width>=650 ? 4:2
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:8),count:metrics),alignment:.leading,spacing:5){
                    reviewMetric(t("بازبینی‌شده","Reviewed"),timeline.reviewedSeconds,.green)
                    reviewMetric(t("باقی از متن آماده","Ready to review"),timeline.remainingSeconds,.primary)
                    reviewMetric(t("ویرایش‌شده","Edited"),timeline.editedSeconds,.orange)
                    reviewMetric(t("کل متن آماده","Committed speech"),timeline.readySeconds,.secondary)
                }
                reviewTrack(timeline,current)
                HStack(spacing:5){
                    if let seg=hover{
                        Text(reviewClock(seg.start)+" – "+reviewClock(seg.end)).font(uiFont(10).monospacedDigit()).environment(\.layoutDirection,.leftToRight)
                        Text(reviewTimeName(timeline.state(seg))).foregroundStyle(reviewTimeColor(timeline.state(seg)))
                        Text(s.segmentText(seg)).lineLimit(1).foregroundStyle(.secondary)
                    }else{
                        Text(t("موقعیت","Position")+" "+reviewClock(current)).monospacedDigit()
                        Spacer(minLength:2)
                        Text(t("مدت فایل","File")+" "+reviewClock(timeline.end)).monospacedDigit()
                    }
                }.font(uiFont(10)).foregroundStyle(.secondary).frame(height:15).lineLimit(1)
                if width>=650{
                    HStack(spacing:9){
                        ForEach(ReviewTimeState.allCases,id:\.rawValue){state in
                            HStack(spacing:4){Circle().fill(reviewTimeColor(state)).frame(width:6,height:6);Text(reviewTimeName(state)).lineLimit(1)}
                        }
                        Spacer(minLength:0)
                    }.font(uiFont(9)).foregroundStyle(.secondary)
                }
                Text(t("صوت تبدیل‌نشده: ","Audio not transcribed: ")+reviewClock(s.remainingAudio)+t(" · درصد فقط از گفتار قطعی، بدون سکوت."," · Percentage excludes silence and untranscribed audio."))
                    .font(uiFont(10)).foregroundStyle(.secondary).lineLimit(2)
            }else{
                reviewTrack(timeline,current)
                HStack(spacing:5){
                    if let seg=hover{
                        Text(reviewClock(seg.start)+" – "+reviewClock(seg.end)).monospacedDigit()
                        Text(reviewTimeName(timeline.state(seg))).foregroundStyle(reviewTimeColor(timeline.state(seg)))
                    }else{
                        Text(t("بازبینی","Reviewed")+" "+reviewClock(timeline.reviewedSeconds))
                        Spacer(minLength:2)
                        Text(t("باقی","Left")+" "+reviewClock(timeline.remainingSeconds))
                    }
                }.font(uiFont(10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            }
        }.padding(9).background(base,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(outline))
    }
    var modeSelector:some View{
        HStack(spacing:3){
            modeButton(t("بخش‌بندی‌شده","Segments"),false,"list.bullet")
            modeButton(t("متن یکپارچه","Continuous"),true,"doc.text")
        }.padding(3).background(base,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(outline))
    }
    var sidebarSearch:some View{
        VStack(alignment:.leading,spacing:9){
            HStack(spacing:5){
                Text(t("جستجو در متن","Search transcript")).font(uiFont(12,.semibold)).lineLimit(1)
                Spacer(minLength:0)
                if searching{Text(localizedDigits(searchHits.isEmpty ? "0":"\(searchIndex+1)/\(searchHits.count)")).font(uiFont(11,.semibold).monospacedDigit()).foregroundStyle(accent).environment(\.layoutDirection,.leftToRight)}
            }
            HStack(spacing:6){
                Image(systemName:"magnifyingglass").font(.system(size:12)).foregroundStyle(.secondary)
                TranscriptSearchInput(value:Binding(get:{search},set:{search=$0;s.page = .transcript}),rtl:s.fa,placeholder:t("عبارت مورد نظر…","Find a phrase…"),onNavigate:moveSearch).frame(maxWidth:.infinity).frame(height:25)
                if !search.isEmpty{Button{search=""}label:{Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)}.buttonStyle(.plain).help(t("پاک کردن جستجو","Clear search"))}
            }.padding(.horizontal,9).frame(height:38).background(base,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(search.isEmpty ? outline:accent.opacity(0.7)))
                .disabled(s.segmentCount==0)
            if searching{
                HStack(spacing:6){
                    if searchHits.isEmpty{Text(t("بدون نتیجه","No matches")).font(uiFont(11)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)}
                    else{
                        Button{moveSearch(-1)}label:{Label(t("قبلی","Previous"),systemImage:"chevron.up").font(uiFont(11,.medium)).frame(maxWidth:.infinity)}.playbackClickProbe("search-prev")
                        Button{moveSearch(1)}label:{Label(t("بعدی","Next"),systemImage:"chevron.down").font(uiFont(11,.medium)).frame(maxWidth:.infinity)}.playbackClickProbe("search-next")
                    }
                }.buttonStyle(.bordered).controlSize(.small)
            }
            HStack(spacing:4){
                Image(systemName:"link.circle").foregroundStyle(followPlayback ? accent:Color.secondary)
                Text(t("دنبال کردن پخش","Follow playback")).font(uiFont(11,.medium)).lineLimit(1)
                Spacer(minLength:0)
                Toggle("",isOn:$followPlayback).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .accessibilityLabel(t("دنبال کردن پخش","Follow playback"))
            }.padding(7).background(base,in:RoundedRectangle(cornerRadius:7))
                .disabled(s.segmentCount==0)
        }.padding(10).background(raised,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(outline))
            .accessibilityIdentifier("sidebar-transcript-search")
            .onAppear{refreshSearch(reset:true)}
            .onChange(of:search){_,_ in refreshSearch(reset:true)}
            .onChange(of:s.completed){_,_ in if searching{refreshSearch()}}
            .onChange(of:s.provisional){_,_ in if searching{refreshSearch()}}
            .onChange(of:s.edits){_,_ in if searching{refreshSearch()}}
            .onChange(of:s.editingID){_,_ in if searching{refreshSearch()}}
            .onChange(of:s.approvedIDs){_,_ in if searching{refreshSearch()}}
            .onChange(of:s.excludedIDs){_,_ in if searching{refreshSearch()}}
            .onChange(of:reviewFilter){_,_ in refreshSearch(reset:true)}
            .onChange(of:continuous){_,_ in refreshSearch(reset:true);atLatest=true;seenCount=s.segmentCount}
            .onChange(of:s.audio){_,_ in atLatest=true;seenCount=0;followLive=true;followPlayback=true}
            .onChange(of:s.page){_,page in if page == .transcript && searching && !searchHits.isEmpty{searchJump=UUID()}}
    }
    func sidebarTimeMetric(_ title:String,_ seconds:Double,_ color:Color,_ icon:String)->some View{
        HStack(spacing:5){
            Image(systemName:icon).font(.system(size:11,weight:.medium)).foregroundStyle(color).frame(width:16)
            Text(title).font(uiFont(10,.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength:3)
            Text(reviewClock(seconds)).font(uiFont(12,.semibold).monospacedDigit()).foregroundStyle(color).environment(\.layoutDirection,.leftToRight)
        }.padding(.horizontal,7).padding(.vertical,6).background(base,in:RoundedRectangle(cornerRadius:6))
    }
    func sidebarJump(_ title:String,_ symbol:String,_ target:LiveSegment?,seekToStart:Bool=true)->some View{
        Button{reviewNavigate(target,seekToStart:seekToStart)}label:{
            Image(systemName:symbol).font(.system(size:13,weight:.medium)).foregroundStyle(target==nil ? Color.secondary:accent)
                .frame(maxWidth:.infinity).frame(height:32).background(base,in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(outline)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(target==nil).help(title).accessibilityLabel(title)
    }
    func sidebarReviewProgress(compact:Bool)->some View{
        let timeline=s.reviewTimeline
        let current=s.completed.first(where:{$0.id==s.editingID})?.start ?? s.playbackTime
        return VStack(alignment:.leading,spacing:compact ? 5:8){
            HStack(spacing:5){
                Image(systemName:"chart.bar.xaxis").foregroundStyle(accent)
                Text(t("بازبینی پروژه","Project review")).font(uiFont(12,.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength:0)
                Text(localizedDigits(String(Int(timeline.fraction*100)))+"%").font(uiFont(22,.semibold).monospacedDigit()).foregroundStyle(timeline.fraction==1 ? Color.green:accent)
            }
            GeometryReader{geo in
                ZStack(alignment:.leading){
                    Capsule().fill(base)
                    Capsule().fill(Color.green).frame(width:geo.size.width*timeline.fraction)
                }
            }.frame(height:7).environment(\.layoutDirection,.leftToRight).accessibilityLabel(t("درصد بازبینی","Review percentage"))
            reviewTrack(timeline,current)
            if compact{
                HStack(spacing:6){
                    reviewMetric(t("بازبینی","Reviewed"),timeline.reviewedSeconds,.green)
                    reviewMetric(t("باقی","Left"),timeline.remainingSeconds,.primary)
                }
                sidebarTimeMetric(t("ویرایش‌شده","Edited"),timeline.editedSeconds,.orange,"pencil")
            }else{
                sidebarTimeMetric(t("بازبینی‌شده","Reviewed"),timeline.reviewedSeconds,.green,"checkmark.circle")
                sidebarTimeMetric(t("باقی‌مانده","Remaining"),timeline.remainingSeconds,.primary,"clock")
                sidebarTimeMetric(t("ویرایش‌شده","Edited"),timeline.editedSeconds,.orange,"pencil")
            }
            HStack(spacing:5){
                sidebarJump(t("اولین بخش بررسی‌نشده","First unreviewed segment"),"backward.end",timeline.firstPending)
                sidebarJump(t("بخش بعدی بررسی‌نشده","Next unreviewed segment"),"forward.end",timeline.nextPending(after:current))
                sidebarJump(t("موقعیت فعلی پخش","Current playback position"),"scope",timeline.target(at:s.playbackTime),seekToStart:false)
            }
            Button{withAnimation(.easeInOut(duration:0.15)){s.page = .transcript;s.reviewToolsVisible=true;reviewProgressOverride=true}}label:{
                HStack{Text(t("نمایش جزئیات","Show details")).font(uiFont(11,.medium));Spacer(minLength:0);Image(systemName:"arrow.up.left.and.arrow.down.right")}
                    .foregroundStyle(accent).padding(7).background(base,in:RoundedRectangle(cornerRadius:7))
            }.buttonStyle(.plain)
        }.padding(10).background(raised,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(outline))
            .accessibilityIdentifier("sidebar-review-progress")
    }
    func reviewToolsToggle(_ width:CGFloat)->some View{
        let visible=s.reviewToolsVisible
        let filtered=reviewFilter != .all || !search.isEmpty
        let title=visible ? t("جمع کردن فیلترها و پیشرفت بازبینی","Hide filters and review progress"):t("نمایش فیلترها و پیشرفت بازبینی","Show filters and review progress")
        return Button{
            withAnimation(.easeInOut(duration:0.18)){s.reviewToolsVisible.toggle()}
        }label:{
            HStack(spacing:5){
                Image(systemName:visible ? "rectangle.compress.vertical":"rectangle.expand.vertical")
                    .font(.system(size:12,weight:.medium))
                if width>=1000{Text(t("بازبینی","Review")).font(uiFont(11,.medium))}
                if !visible && filtered{Circle().fill(accent).frame(width:5,height:5)}
                Image(systemName:visible ? "chevron.up":"chevron.down").font(.system(size:8,weight:.semibold))
            }.foregroundStyle(visible ? Color.secondary:accent)
                .padding(.horizontal,7).frame(height:31)
                .background(visible ? raised:accent.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(visible ? outline:accent.opacity(0.35)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityValue(visible ? t("باز","Expanded"):t("جمع‌شده","Collapsed"))
            .accessibilityHint(filtered ? t("فیلتر یا جستجو فعال است.","A filter or search is active."):"")
    }
    func transcriptToolbar(_ width:CGFloat)->some View{
        VStack(alignment:.leading,spacing:width<500 ? 6:9){
            if width<500{
                HStack(spacing:6){modeSelector;Spacer(minLength:0);if s.segmentCount>0{reviewToolsToggle(width)};compactReviewActions}
            }else if width>=650{
                HStack(spacing:8){modeSelector;Spacer(minLength:4);if s.segmentCount>0{reviewToolsToggle(width)};toolbarActions(compact:width<900)}
            }else{
                HStack{modeSelector;Spacer(minLength:0);if s.segmentCount>0{reviewToolsToggle(width)}}
                HStack{toolbarActions(compact:width<530);Spacer(minLength:0)}
            }
            if !s.completed.isEmpty{exportQuickActions}
            if s.segmentCount>0 && s.reviewToolsVisible{
                reviewChips(width)
                if !s.completed.isEmpty && (reviewProgressOverride ?? (width>=650)){reviewProgress(width)}

            }
        }.padding(width<500 ? 8:11)
            .background(surface,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(outline))
    }
    var exportQuickActions:some View{
        HStack(spacing:6){
            Button{s.exportEdited(false)}label:{
                Label("TXT",systemImage:"doc.text").font(uiFont(12,.medium)).frame(maxWidth:.infinity)
            }.buttonStyle(.bordered).help(t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT) beside project"))
                .accessibilityLabel(t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)"))
                .playbackClickProbe("export-txt")
            Button{s.exportEdited(true)}label:{
                Label("SRT",systemImage:"captions.bubble").font(uiFont(12,.medium)).frame(maxWidth:.infinity)
            }.buttonStyle(.bordered).help(t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT) beside project"))
                .accessibilityLabel(t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)"))
                .playbackClickProbe("export-srt")
            Button{s.revealEditedExports()}label:{Image(systemName:"folder").font(uiFont(12,.medium))}
                .buttonStyle(.bordered).disabled(s.existingEditedExports.isEmpty)
                .help(t("نمایش خروجی‌ها در Finder","Show exports in Finder"))
                .accessibilityLabel(t("نمایش خروجی‌ها در Finder","Show exports in Finder"))
        }.disabled(s.dialogOpen)
    }
    @State private var showAllRecent=false
    @State private var recentDelete:RecentProject?
    func recentProjectRow(_ entry:RecentProject)->some View{
        let available=FileManager.default.fileExists(atPath:entry.path)
        return HStack(spacing:8){
            Button{s.openRecentProject(entry)}label:{
                HStack(spacing:10){
                    Image(systemName:available ? "doc.text":"externaldrive.badge.exclamationmark").font(.system(size:17))
                        .foregroundStyle(available ? accent:Color.orange).frame(width:34,height:34).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                    VStack(alignment:.leading,spacing:4){
                        Text(entry.title).font(uiFont(13,.semibold)).lineLimit(1).truncationMode(.middle)
                        HStack(spacing:5){
                            Text(!available ? t("در دسترس نیست","Unavailable"):entry.finished==true ? t("تکمیل‌شده","Completed"):entry.finished==false ? t("ذخیره‌شده","Saved"):t("پروژه ذخیره‌شده","Saved project"))
                            if let duration=entry.duration{Text("· "+reviewClock(duration))}
                            Text("· "+entry.date.formatted(date:.abbreviated,time:.shortened))
                        }.font(uiFont(10)).foregroundStyle(.secondary).lineLimit(1)
                        HStack(spacing:4){
                            Image(systemName:"folder").font(.system(size:10)).foregroundStyle(.secondary)
                            Text(entry.path).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                                .lineLimit(2).truncationMode(.middle).environment(\.layoutDirection,.leftToRight)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Image(systemName:s.fa ? "chevron.left":"chevron.right").foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!available).help(entry.path)
            editorIcon("folder",t("نمایش در Finder","Show in Finder")){
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:entry.path)])
            }.disabled(!available).opacity(available ? 1:0.4)
            editorIcon("trash",t("حذف پروژه","Remove project"),color:.red){recentDelete=entry}
        }.padding(9).background(raised,in:RoundedRectangle(cornerRadius:9))
            .contextMenu{
                Button(t("کپی مسیر پروژه","Copy project path")){
                    NSPasteboard.general.clearContents();NSPasteboard.general.setString(entry.path,forType:.string)
                }
                if available{Button(t("نمایش در Finder","Show in Finder")){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:entry.path)])}}
                Button(t("حذف پروژه","Remove project"),role:.destructive){recentDelete=entry}
            }
    }
    var welcomeWorkspace:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:16){
                HStack(spacing:12){
                    Image(systemName:"waveform").font(.system(size:28,weight:.medium)).foregroundStyle(accent)
                        .frame(width:56,height:56).background(accent.opacity(0.12),in:RoundedRectangle(cornerRadius:14))
                    VStack(alignment:.leading,spacing:5){
                        Text(t("شروع یک پروژه","Start a project")).font(uiFont(23,.semibold))
                        Text(t("فایل جدید وارد کنید یا رونویسی قبلی را ادامه دهید.","Import new media or continue a saved transcript.")).font(uiFont(13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                }
                ViewThatFits(in:.horizontal){
                    HStack(spacing:10){welcomeAction(t("وارد کردن صدا یا ویدیو","Import audio or video"),"plus.circle",primary:true){s.pickAudio()};welcomeAction(t("باز کردن پروژه","Open project"),"folder",primary:false){s.openProject()}}
                    VStack(spacing:8){welcomeAction(t("وارد کردن صدا یا ویدیو","Import audio or video"),"plus.circle",primary:true){s.pickAudio()};welcomeAction(t("باز کردن پروژه","Open project"),"folder",primary:false){s.openProject()}}
                }
                Panel{
                    VStack(alignment:.leading,spacing:10){
                        HStack{
                            groupTitle(t("پروژه‌های اخیر","Recent projects"),"clock.arrow.circlepath")
                            Spacer()
                            Button{s.refreshRecentProjects()}label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).foregroundStyle(accent).help(t("بروزرسانی فهرست","Refresh projects"))
                        }
                        if s.recentScanning{ProgressView().controlSize(.small)}
                        if s.recentProjects.isEmpty{
                            Text(t("هنوز پروژه‌ای در فهرست نیست. یک پروژه ذخیره‌شده را باز کنید.","No recent projects yet. Open a saved project to add it.")).font(uiFont(12)).foregroundStyle(.secondary).padding(.vertical,16)
                        }else{
                            ForEach(Array(s.recentProjects.prefix(showAllRecent ? RecentProject.limit:8))){entry in
                                recentProjectRow(entry)
                            }
                            if s.recentProjects.count>8{
                                Button(showAllRecent ? t("نمایش کمتر","Show less"):t("نمایش پروژه‌های بیشتر","Show more projects")){showAllRecent.toggle()}.buttonStyle(.plain).foregroundStyle(accent)
                            }
                        }
                    }
                }
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
        }
        .alert(t("حذف پروژه؟","Remove project?"),isPresented:Binding(get:{recentDelete != nil},set:{if !$0{recentDelete=nil}}),presenting:recentDelete){entry in
            Button(t("انصراف","Cancel"),role:.cancel){recentDelete=nil}
            if FileManager.default.fileExists(atPath:entry.path){
                Button(t("انتقال به سطل زباله","Move to Trash"),role:.destructive){
                    _=s.removeRecentProject(entry,confirmed:true);recentDelete=nil
                }
            }else{
                Button(t("حذف از فهرست اخیر","Remove from recent list"),role:.destructive){
                    s.removeMissingRecentProject(entry);recentDelete=nil
                }
            }
        }message:{entry in
            Text(entry.title+"\n"+entry.path+"\n\n"+t("فقط فایل پروژه به سطل زباله منتقل می‌شود. صوت، ویدیو و فایل‌های خروجی حذف نمی‌شوند. اگر فایل در دسترس نباشد، فقط از فهرست اخیر حذف می‌شود.","Only the project file is moved to Trash. Audio, video and exports are not deleted. If the file is unavailable, only its recent-list entry is removed."))
        }
    }
    func welcomeAction(_ title:String,_ icon:String,primary:Bool,action:@escaping()->Void)->some View{
        Button(action:action){
            Label(title,systemImage:icon).font(uiFont(13,.semibold)).frame(maxWidth:.infinity).frame(height:48)
                .foregroundStyle(primary ? Color.white:Color.primary).background(primary ? actionColor:raised,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(primary ? Color.clear:outline))
        }.buttonStyle(.plain)
    }
    func transcriptArea(_ width:CGFloat)->some View{
        VStack(spacing:7){
            if s.audio==nil && s.segmentCount==0 && !s.busy && !s.autoStarting{
                welcomeWorkspace
            }else{
            transcriptToolbar(width)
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
                let transcript=TranscriptExport.clean(matchingSegments,s.edits)
                let language=s.jobLanguage.isEmpty || s.jobLanguage=="auto" ? s.detectedLanguage:s.jobLanguage
                if transcript.isEmpty{
                    Text(t("متنی مطابق فیلتر یا جستجو پیدا نشد.","No matching transcript."))
                        .font(uiFont(14)).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(surface,in:RoundedRectangle(cornerRadius:13))
                }else{
                    ContinuousTranscriptReader(value:transcript,rtl:SegmentWritingDirection.isRTL(language,transcript),title:t("متن یکپارچه","Continuous transcript"),query:search,activeIndex:searchIndex,searchJump:searchJump,latestJump:latestJump,follow:followLive && s.busy && !s.playing && !searching && reviewFilter == .all && s.editingID==nil,onLatest:markLatest)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .environment(\.layoutDirection,.leftToRight)
                        .background(surface,in:RoundedRectangle(cornerRadius:13))
                        .clipShape(RoundedRectangle(cornerRadius:13))
                        .background(TranscriptScrollObserver{followLive=false;followPlayback=false})
                        .overlay(alignment:.bottom){if !atLatest{latestButton.padding(.bottom,12)}}
                }
            }else{
                ScrollViewReader{proxy in
                    GeometryReader{viewport in
                    ScrollView{
                        LazyVStack(alignment:.leading,spacing:6){
                            if matchingSegments.isEmpty{
                                VStack(spacing:9){
                                    Image(systemName:"line.3.horizontal.decrease.circle").font(.system(size:25)).foregroundStyle(.secondary)
                                    Text(t("رکوردی مطابق انتخاب شما نیست.","No matching segments.")).font(uiFont(13,.medium))
                                    Button(t("نمایش همه رکوردها","Show all segments")){reviewFilter = .all;search=""}.buttonStyle(.bordered)
                                }.frame(maxWidth:.infinity).padding(25)
                            }
                            ForEach(matchingSegments){seg in
                                segmentRow(seg,width:width-36)
                            }
                            Color.clear.frame(height:1).id("end")
                                .background(GeometryReader{g in Color.clear.preference(key:TranscriptEndPosition.self,value:g.frame(in:.named("transcript-scroll")).maxY)})
                        }.padding(.vertical,6)
                    }.coordinateSpace(name:"transcript-scroll")
                    .onPreferenceChange(TranscriptEndPosition.self){y in markLatest(y<=viewport.size.height+20)}
                    .background(TranscriptScrollObserver{followPlayback=false;followLive=false})
                    .overlay(alignment:.bottom){if !atLatest{latestButton.padding(.bottom,12)}}
                    .onChange(of:searchJump){_,_ in if let hit=activeHit{DispatchQueue.main.async{withAnimation(.easeInOut(duration:0.22)){proxy.scrollTo(hit.id,anchor:.center)}}}}
                    .onChange(of:latestJump){_,_ in DispatchQueue.main.async{withAnimation(.easeInOut(duration:0.22)){proxy.scrollTo("end",anchor:.bottom)}}}
                    .onChange(of:followLive){_,enabled in if enabled && s.busy && !searching && reviewFilter == .all && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
                    .onAppear{if let id=activeHit?.id ?? s.editingID ?? jumpID{DispatchQueue.main.async{proxy.scrollTo(id,anchor:.center)}}}
                    .onChange(of:s.editingID){_,id in
                        if let id=id{DispatchQueue.main.async{proxy.scrollTo(id,anchor:.top)}}
                    }
                    .onChange(of:s.finishedSearchEditID){_,id in
                        if let id=id{DispatchQueue.main.async{proxy.scrollTo(id,anchor:.center)}}
                    }
                    .onChange(of:jumpToken){_,_ in if let id=jumpID{DispatchQueue.main.async{withAnimation(.easeInOut(duration:0.22)){proxy.scrollTo(id,anchor:.center)}}}}
                    .onChange(of:s.audio){_,_ in jumpID=nil}
                    .onChange(of:s.segmentCount){_,_ in if atLatest{seenCount=s.segmentCount};if followLive && s.busy && !s.playing && reviewFilter == .all && search.isEmpty && s.editingID==nil{proxy.scrollTo("end",anchor:.bottom)}}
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
            }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .onChange(of:s.editingID){_,_ in editorSuggestionsExpanded=false;showAllEditorSuggestions=false;editorScrubValue=nil}
        .onExitCommand{deselectEditor()}
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:nil){providers in
            guard !s.busy,!s.autoStarting,let provider=providers.first else{return false}
            _=provider.loadObject(ofClass:URL.self){url,_ in if let url=url{DispatchQueue.main.async{s.setAudio(url)}}};return true
        }
    }
    func playbackCaption(_ width:CGFloat)->some View{
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:8){
                Button{
                    withAnimation(.easeInOut(duration:0.18)){s.playbackCaptionVisible.toggle()}
                }label:{
                    HStack(spacing:7){
                        Image(systemName:"waveform").foregroundStyle(accent)
                        Text(t("متن همگام با پخش","Playback transcript")).font(uiFont(12,.semibold)).foregroundStyle(.primary)
                        Image(systemName:s.playbackCaptionVisible ? "chevron.up":"chevron.down").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(s.playbackCaptionVisible ? t("پنهان کردن متن","Hide transcript"):t("نمایش متن","Show transcript"))
                    .accessibilityLabel(s.playbackCaptionVisible ? t("پنهان کردن متن همگام","Hide playback transcript"):t("نمایش متن همگام","Show playback transcript"))
                Spacer(minLength:4)
                if s.playbackCaptionVisible,let seg=s.readingSegment{
                    Button{jumpTo(seg.id)}label:{Image(systemName:"scope").font(.system(size:13)).foregroundStyle(accent)}
                        .buttonStyle(.plain).help(t("نمایش رکورد در فهرست","Reveal segment in list"))
                }
                Text(localizedDigits(Studio.clock(s.playbackTime))).font(uiFont(11).monospacedDigit()).foregroundStyle(.secondary)
            }.padding(.horizontal,11).frame(height:34)
            if s.playbackCaptionVisible{
                Divider().overlay(outline)
                if let seg=s.readingSegment{
                    let rtl=SegmentWritingDirection.isRTL(seg.language,s.segmentText(seg))
                    ScrollViewReader{proxy in
                        ScrollView{
                            Text(s.segmentText(seg))
                                .font(rtl ? .custom("Vazirmatn-Regular",size:15):.system(size:15))
                                .lineSpacing(5).textSelection(.enabled)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
                                .padding(.horizontal,11).padding(.vertical,9).id(seg.id)
                        }.frame(height:width<500 ? 50:70)
                            .onChange(of:seg.id){_,id in proxy.scrollTo(id,anchor:.top)}
                    }
                }else{
                    Text(t("در این لحظه متن ثبت‌شده‌ای برای پخش وجود ندارد.","No committed transcript at this position."))
                        .font(uiFont(12)).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(11)
                }
            }
        }.background(surface,in:RoundedRectangle(cornerRadius:11))
            .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(s.playbackCaptionVisible ? accent.opacity(0.25):outline))
    }
    func modeButton(_ title:String,_ value:Bool,_ symbol:String)->some View{
        Button{_=s.selectReviewMode(value)}label:{
            Label(title,systemImage:symbol).font(uiFont(12,.medium)).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,9).padding(.vertical,7)
                .foregroundStyle(continuous==value ? Color.white:Color.secondary)
                .background{if continuous==value{RoundedRectangle(cornerRadius:8).fill(actionColor)}}
        }.buttonStyle(.plain).accessibilityAddTraits(continuous==value ? .isSelected:[])
    }
    func segmentRow(_ seg:LiveSegment,width:CGFloat)->some View{
        let pending=s.provisional.contains(where:{$0.id==seg.id})
        let active=s.isPlayingSegment(seg)
        let current=s.readingSegmentID==seg.id && s.playing
        let approved=s.approvedIDs.contains(seg.id)
        let editing=s.editingID==seg.id && !pending
        let excluded=s.excludedIDs.contains(seg.id)
        return Group{
            if editing{
                VStack(alignment:.leading,spacing:12){
                    HStack(spacing:9){
                        Image(systemName:"pencil.line").font(.system(size:15,weight:.medium)).foregroundStyle(accent)
                            .frame(width:32,height:32).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                        segmentTime(seg)
                        Spacer(minLength:4)
                        if width>=680{segmentActions(seg,pending:pending,editing:true)}
                    }
                    if width<680{segmentActions(seg,pending:pending,editing:true,compact:width<440)}
                    segmentTextView(seg,pending:pending,editing:true)
                }
            }else if width>=680{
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
            .playbackClickProbe("search-row-"+seg.id)
            .id(seg.id)
    }
    func segmentPlay(_ seg:LiveSegment,active:Bool)->some View{
        Button{s.playSegment(seg)}label:{
            Image(systemName:active ? "pause.fill":"play.fill").font(.system(size:13,weight:.semibold)).frame(width:34,height:34).foregroundStyle(.white).background(active ? accent:raised,in:Circle())
        }.buttonStyle(.plain).help(t("پخش همین بخش","Play this segment"))
            .accessibilityLabel(active ? t("مکث قطعه","Pause segment"):t("پخش قطعه","Play segment"))
            .accessibilityIdentifier("segment-play-"+seg.id).playbackClickProbe("segment-play-"+seg.id)
    }
    func segmentTime(_ seg:LiveSegment)->some View{
        VStack(alignment:.leading,spacing:3){
            Text(localizedDigits(TranscriptExport.stamp(seg.start).replacingOccurrences(of:",",with:".")))
            Text(localizedDigits(TranscriptExport.stamp(seg.end).replacingOccurrences(of:",",with:".")))
        }.font(uiFont(11,.medium).monospacedDigit()).foregroundStyle(.secondary)
        .environment(\.layoutDirection,.leftToRight).lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityLabel(t("شروع و پایان قطعه","Segment start and end"))
    }
    func editorIcon(_ symbol:String,_ title:String,color:Color=Color.secondary,selected:Bool=false,seconds:Bool=false,action:@escaping()->Void)->some View{
        Button(action:action){
            HStack(spacing:3){
                Image(systemName:symbol).font(.system(size:13,weight:.semibold))
                if seconds{Text(localizedDigits("3")).font(uiFont(11,.semibold))}
            }.foregroundStyle(selected ? Color.white:color).frame(width:seconds ? 46:34,height:34)
                .background(selected ? actionColor:raised,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(selected ? Color.clear:outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
    struct SegmentConfirmation:Identifiable{
        let seg:LiveSegment
        let restoreRaw:Bool
        var id:String{seg.id+(restoreRaw ? "-restore":"-exclude")}
    }
    @State private var segmentConfirmation:SegmentConfirmation?
    func requestSegmentChange(_ seg:LiveSegment,restoreRaw:Bool){
        s.cancelEditorAutoResume()
        segmentConfirmation=SegmentConfirmation(seg:seg,restoreRaw:restoreRaw)
    }
    func segmentActions(_ seg:LiveSegment,pending:Bool,editing:Bool,compact:Bool=false)->some View{
        HStack(spacing:6){
            if pending{Text(t("موقت","Live draft")).font(uiFont(10)).foregroundStyle(.secondary)}
            else if editing{
                if s.edits[seg.id] != nil{
                    editorIcon("arrow.uturn.backward",t("بازگرداندن متن خام","Restore original text")){requestSegmentChange(seg,restoreRaw:true)}
                }
                editorIcon("trash",t("حذف از متن نهایی (قابل بازگردانی)","Exclude from transcript (reversible)"),color:.red){requestSegmentChange(seg,restoreRaw:false)}
                editorIcon("xmark",t("خروج از انتخاب و حفظ تغییرات (Esc)","Deselect and keep changes (Esc)")){deselectEditor()}
                Button{deselectEditor()}label:{
                    Label(compact ? t("پایان","Done"):t("پایان ویرایش","Done"),systemImage:"checkmark").font(uiFont(11,.semibold))
                        .foregroundStyle(.white).padding(.horizontal,10).frame(height:34)
                        .background(actionColor,in:RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(t("ذخیره و پایان ویرایش","Save and finish editing"))
                if s.nextEditableSegment(after:seg.id) != nil{
                    Button{
                        if s.saveAndEditNext(){followLive=false;editorSuggestionsExpanded=false}
                    }label:{
                        HStack(spacing:5){
                            Text(compact ? t("بعدی","Next"):t("ذخیره و بعدی","Save & next")).font(uiFont(11,.semibold)).lineLimit(1)
                            Image(systemName:s.fa ? "chevron.left":"chevron.right").font(.system(size:11,weight:.semibold))
                        }.foregroundStyle(accent).padding(.horizontal,9).frame(height:34)
                            .background(raised,in:RoundedRectangle(cornerRadius:8))
                            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(accent.opacity(0.5))).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(t("ذخیره و باز کردن قطعه بعدی","Save and edit next segment"))
                        .accessibilityIdentifier("save-edit-next")
                }
            }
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
                        editorSuggestionsExpanded=false;s.editingID=seg.id;followLive=false
                        if s.activeSegmentID != seg.id || !s.playing{s.playSegment(seg)}
                    }
                }label:{Image(systemName:editing ? "checkmark":"pencil").frame(width:27,height:27).background(editing ? accent.opacity(0.6):raised,in:RoundedRectangle(cornerRadius:7))}
                .buttonStyle(.plain).help(editing ? t("پایان ویرایش","Finish editing"):t("ویرایش متن","Edit text"))
                if editing{
                    Button{deselectEditor()}label:{Image(systemName:"xmark").frame(width:27,height:27).foregroundStyle(Color.secondary).background(raised,in:RoundedRectangle(cornerRadius:7))}
                        .buttonStyle(.plain).help(t("خروج از انتخاب و حفظ تغییرات (Esc)","Deselect and keep changes (Esc)"))
                        .accessibilityLabel(t("خروج از انتخاب","Deselect segment"))
                }
                Button{requestSegmentChange(seg,restoreRaw:false)}label:{Image(systemName:"trash").frame(width:27,height:27).foregroundStyle(Color.red.opacity(0.85)).background(raised,in:RoundedRectangle(cornerRadius:7))}
                    .buttonStyle(.plain).help(t("حذف از متن نهایی (قابل بازگردانی)","Exclude from transcript (reversible)"))
                if s.edits[seg.id] != nil{
                    Button{requestSegmentChange(seg,restoreRaw:true)}label:{Image(systemName:"arrow.uturn.backward").frame(width:27,height:27).background(raised,in:RoundedRectangle(cornerRadius:7))}
                        .buttonStyle(.plain).help(t("بازگرداندن متن خام","Restore original text"))
                }
            }
        }
    }
    func highlightedSearchText(_ value:String,id:String)->Text{
        var styled=AttributedString(value)
        for (i,match) in TranscriptSearchMatch.ranges(search,in:value).enumerated(){
            if let lo=AttributedString.Index(match.lowerBound,within:styled),let hi=AttributedString.Index(match.upperBound,within:styled){
                styled[lo..<hi].backgroundColor=Color.orange.opacity(activeHit==SearchHit(id:id,occurrence:i) ? 0.72:0.28)
                styled[lo..<hi].foregroundColor=Color.primary
            }
        }
        return Text(styled)
    }
    func editorHistoryButton(_ icon:String,_ title:String,enabled:Bool,action:@escaping()->Void)->some View{
        Button{s.cancelEditorAutoResume();action()}label:{
            Image(systemName:icon).font(.system(size:12,weight:.medium)).foregroundStyle(enabled ? accent:Color.secondary)
                .frame(width:29,height:26).background(raised,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(outline))
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1:0.45).help(title).accessibilityLabel(title)
    }
    var editorSuggestionsButton:some View{
        editorOption(t("پیشنهاد جایگزینی","Replacement suggestions"),icon:"sparkles",active:editorSuggestionsExpanded,
            help:t("نمایش یا جمع کردن پیشنهادهای فرهنگ اصلاحات","Show or hide dictionary suggestions")){editorSuggestionsExpanded.toggle()}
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
                    if editing{
                        Spacer(minLength:4)
                        editorHistoryButton("arrow.uturn.backward",t("بازگردانی ویرایش (Ctrl/⌘ Z)","Undo edit (Ctrl/⌘ Z)"),enabled:!s.editorHistory.undo.isEmpty){s.undoEditor()}
                        editorHistoryButton("arrow.uturn.forward",t("انجام دوباره (Ctrl/⌘ Y)","Redo edit (Ctrl/⌘ Y)"),enabled:!s.editorHistory.redo.isEmpty){s.redoEditor()}
                    }
                }.font(uiFont(10)).lineLimit(1)
            }
            if !pending,!s.approvedIDs.contains(seg.id),!s.excludedIDs.contains(seg.id),let hints=s.qualityHints[seg.id],!hints.isEmpty{
                Label(t("نیازمند بررسی صوت","Check against audio"),systemImage:"exclamationmark.triangle")
                    .font(uiFont(10,.medium)).foregroundStyle(.orange)
                    .help(t("الگوی شمارش، تکرار متن یا رکورد بسیار کوتاهِ مشابه شناسایی شده است. این علامت به معنی خطا یا حذف نیست؛ صدا را بررسی کنید.","Counting, repetition or a similar very short segment was detected. This is not proof of an error; listen before editing. Nothing is removed."))
            }
            if editing{
                SegmentNativeEditor(value:Binding(get:{s.segmentText(seg)},set:{s.edit(seg,$0)}),rtl:rtl,title:t("متن بخش","Segment text"),onDeselect:deselectEditor,onPointerInteraction:{s.pauseForEditorClick(seg)},onOutsideInteraction:{s.resumeAfterEditorClick(seg)},onUndo:{s.undoEditor()},onRedo:{s.redoEditor()},wordSelection:s.wordSelectionRequest?.segmentID==seg.id ? s.wordSelectionRequest:nil)
                    .frame(maxWidth:.infinity)
                    .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(accent.opacity(0.65),lineWidth:1))
                    .environment(\.layoutDirection,.leftToRight)
                wordTimingPanel(seg)
                editorPlaybackControls(seg)
                ViewThatFits(in:.horizontal){
                    HStack(spacing:6){
                        editorPauseToggle;editorResumeToggle;editorLoopToggle
                        Spacer(minLength:2)
                        editorSuggestionsButton
                    }
                    VStack(alignment:.leading,spacing:6){
                        ViewThatFits(in:.horizontal){
                            HStack(spacing:6){editorPauseToggle;editorResumeToggle}
                            VStack(alignment:.leading,spacing:6){editorPauseToggle;editorResumeToggle}
                        }
                        ViewThatFits(in:.horizontal){
                            HStack(spacing:6){editorLoopToggle;editorSuggestionsButton}
                            VStack(alignment:.leading,spacing:6){editorLoopToggle;editorSuggestionsButton}
                        }
                    }
                }
                if editorSuggestionsExpanded{correctionSuggestions(seg)}
            }else{
                Button{s.playSegment(seg)}label:{
                    highlightedSearchText(s.segmentText(seg).isEmpty ? t("متن حذف شده","Text removed"):s.segmentText(seg),id:seg.id)
                        .font(font).lineSpacing(6)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .environment(\.layoutDirection,rtl ? .rightToLeft:.leftToRight)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(pending ? 0.75:1)
                    .help(t("برای شنیدن این قسمت روی متن کلیک کنید","Click text to listen to this segment"))
            }
        }
    }

    @State private var rewindSettingsOpen=false
    var editorResumeToggle:some View{
        HStack(spacing:4){
            editorOption(t("ادامه از ","Resume −")+localizedDigits(String(s.editorRewindSeconds))+t(" ثانیه قبل","s"),icon:"gobackward",active:s.autoResumeEditor,enabled:s.pauseOnEditorClick,
                help:t("پس از کلیک بیرون متن، پخش از زمان تنظیم‌شده ادامه می‌یابد.","Resume after an outside click using the configured rewind.")){s.autoResumeEditor.toggle()}
            Button{s.cancelEditorAutoResume();rewindSettingsOpen=true}label:{
                Image(systemName:"slider.horizontal.3").font(.system(size:12,weight:.medium)).foregroundStyle(accent)
                    .frame(width:32,height:34).background(raised,in:RoundedRectangle(cornerRadius:8))
                    .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(outline))
            }.buttonStyle(.plain).help(t("تنظیم زمان عقب‌گرد","Configure rewind duration"))
                .accessibilityLabel(t("تنظیم زمان عقب‌گرد","Configure rewind duration"))
                .popover(isPresented:$rewindSettingsOpen,arrowEdge:.bottom){
                    VStack(alignment:.leading,spacing:12){
                        Text(t("زمان عقب‌گرد خودکار","Automatic rewind duration")).font(uiFont(14,.semibold))
                        rewindDurationControl
                        Text(t("صفر یعنی ادامه از همان نقطه؛ عقب‌گرد از ابتدای قطعه عبور نمی‌کند.","Zero resumes at the same position; rewind never crosses the segment start.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }.padding(16).frame(width:260)
                    .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
                }
        }
    }
    var rewindDurationControl:some View{
        VStack(alignment:.leading,spacing:7){
            Stepper(value:$s.editorRewindSeconds,in:0...30){
                Text(localizedDigits(String(s.editorRewindSeconds))+t(" ثانیه"," seconds")).font(uiFont(14,.medium)).monospacedDigit()
            }
            Slider(value:Binding(get:{Double(s.editorRewindSeconds)},set:{s.editorRewindSeconds=Int($0.rounded())}),in:0...30,step:1)
                .accessibilityLabel(t("مدت عقب‌گرد خودکار","Automatic rewind seconds"))
        }
    }
    @ViewBuilder func wordTimingPanel(_ seg:LiveSegment)->some View{
        let words=seg.validWords
        if !words.isEmpty{
            let activeIndex=WordTimingNavigation.activeIndex(words,at:s.playbackTime)
            VStack(alignment:.leading,spacing:6){
                Button{
                    withAnimation(.easeInOut(duration:0.15)){s.showOriginalWordTiming.toggle()}
                }label:{
                    HStack(spacing:6){
                        Image(systemName:"waveform.path").foregroundStyle(accent)
                        Text(t("زمان کلمات متن خام","Original word timing")).font(uiFont(11,.medium))
                        Text(localizedDigits(String(words.count))).font(uiFont(10,.medium)).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                        if s.showOriginalWordTiming{
                            Label(t("همگام با پخش","Follow playback"),systemImage:"link.circle.fill").font(uiFont(10)).foregroundStyle(accent)
                        }
                        Image(systemName:s.showOriginalWordTiming ? "chevron.up":"chevron.down").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
                    }.padding(.horizontal,9).frame(height:30)
                        .background(raised,in:RoundedRectangle(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(outline)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(t("نمایش یا پنهان کردن زمان کلمات خام؛ زمان‌ها تخمینی هستند.","Show or hide approximate original word timestamps."))
                    .accessibilityLabel(t("زمان کلمات متن خام","Original word timing"))
                    .accessibilityValue(s.showOriginalWordTiming ? t("باز","Expanded"):t("جمع‌شده","Collapsed"))
                if s.showOriginalWordTiming{
                    ScrollViewReader{proxy in
                        ScrollView(.horizontal,showsIndicators:true){
                            HStack(spacing:5){
                                ForEach(words.indices,id:\.self){i in
                                    let w=words[i],active=activeIndex==i
                                    Button{s.selectTimedWord(seg,index:i)}label:{
                                        VStack(spacing:3){
                                            Text(w.text).font(uiFont(12,.medium)).lineLimit(1)
                                            Text(localizedDigits(TranscriptExport.stamp(w.start).replacingOccurrences(of:",",with:".")))
                                                .font(uiFont(10,.medium)).monospacedDigit().foregroundStyle(active ? accent:Color.secondary)
                                                .environment(\.layoutDirection,.leftToRight)
                                        }.padding(7).background(active ? accent.opacity(0.23):raised,in:RoundedRectangle(cornerRadius:7))
                                            .foregroundStyle(active ? accent:Color.primary)
                                            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(active ? accent.opacity(0.7):outline))
                                    }.buttonStyle(.plain)
                                        .help(localizedDigits(TranscriptExport.stamp(w.start))+" – "+localizedDigits(TranscriptExport.stamp(w.end)))
                                        .accessibilityAddTraits(active ? .isSelected:[])
                                        .id(i)
                                }
                            }.padding(.bottom,5)
                        }
                        // Follow only when the active word changes, not on
                        // every audio tick. During silence keep the last view.
                        .onChange(of:activeIndex,initial:true){_,index in
                            if let index=index{proxy.scrollTo(index,anchor:.center)}
                        }
                        .onChange(of:seg.id){_,_ in
                            proxy.scrollTo(activeIndex ?? 0,anchor:.center)
                        }
                        .accessibilityIdentifier("original-word-timing-scroll")
                    }
                    .id(seg.id)
                    if s.wordSelectionUnavailable{
                        Text(t("کلمه در متن ویرایش‌شده به‌طور یکتا پیدا نشد؛ موقعیت صوت تنظیم شد.","No unique match in the edited text; audio position updated.")).font(uiFont(10)).foregroundStyle(.secondary)
                    }
                }
            }
        }else{
            Text(t("زمان کلمات برای این قطعه موجود نیست؛ زمان‌بندی قطعه حفظ شده است.","Word timing unavailable for this segment; segment timestamps are preserved.")).font(uiFont(10)).foregroundStyle(.secondary)
        }
    }
    @State private var showAllEditorSuggestions=false
    @State private var editorSuggestionsExpanded=false
    @ViewBuilder func correctionSuggestions(_ seg:LiveSegment)->some View{
        let suggestions=s.suggestionsForEditor(seg)
        VStack(alignment:.leading,spacing:6){
            HStack(spacing:6){
                Image(systemName:"sparkles").foregroundStyle(accent)
                Text(t("پیشنهاد جایگزینی","Replacement suggestions")).font(uiFont(11,.semibold))
                if !suggestions.isEmpty{
                    Text(localizedDigits(String(suggestions.count))).font(uiFont(10,.semibold))
                        .padding(.horizontal,6).padding(.vertical,2).background(accent.opacity(0.13),in:Capsule()).foregroundStyle(accent)
                }
                Spacer(minLength:4)
                Button{s.correctionSuggestionsEnabled.toggle()}label:{
                    Image(systemName:s.correctionSuggestionsEnabled ? "checkmark.circle.fill":"circle")
                        .foregroundStyle(s.correctionSuggestionsEnabled ? accent:Color.secondary)
                }.buttonStyle(.plain).help(t("روشن یا خاموش کردن پیشنهادها","Toggle suggestions"))
                .accessibilityLabel(t("پیشنهادهای فرهنگ اصلاحات","Dictionary suggestions"))
                .accessibilityValue(s.correctionSuggestionsEnabled ? t("فعال","On"):t("غیرفعال","Off"))
            }
            if !s.correctionSuggestionsEnabled{
                Text(t("پیشنهادها خاموش هستند.","Suggestions are off.")).font(uiFont(10)).foregroundStyle(.secondary)
            }else if suggestions.isEmpty{
                Text(s.correctionMemory.rules.isEmpty ? t("فرهنگ اصلاحات خالی است؛ پس از ذخیره ویرایش‌ها از آن‌ها یاد می‌گیرد.","Dictionary is empty; it learns from saved edits."):t("در این قطعه جایگزین مطمئنی از فرهنگ پیدا نشد.","No matching, unambiguous dictionary replacement in this segment."))
                    .font(uiFont(10)).foregroundStyle(.secondary)
            }else{
                ForEach(Array(suggestions.prefix(showAllEditorSuggestions ? suggestions.count:3))){rule in
                    let count=CorrectionMemory.applicableRanges(rule,in:s.segmentText(seg)).count
                    HStack(spacing:7){
                        Text(rule.source).font(uiFont(12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        Image(systemName:s.fa ? "arrow.left":"arrow.right").font(.system(size:10)).foregroundStyle(accent)
                        Text(rule.replacement).font(uiFont(12,.semibold)).foregroundStyle(.green).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:2)
                        if count>1{Text(localizedDigits(String(count))+t(" مورد"," matches")).font(uiFont(10)).foregroundStyle(.secondary)}
                        if s.adaptiveSuggestionsEnabled{
                            let reviewed=AdaptiveV2.reviewed(rule,s.correctionMemory,domain:s.correctionDomain)
                            let original=s.correctionMemory.rules.first(where:{$0.id==rule.id})?.source ?? rule.source
                            VStack(alignment:.leading,spacing:2){
                                Text(original==rule.source ? t("تطبیق دقیق","Exact match"):t("مشابه نوشتاری/آوایی","Spelling/sound match"))
                                Text(localizedDigits(String(reviewed))+t(" تاییدشده"," reviewed"))
                            }.font(uiFont(10)).foregroundStyle(.secondary)
                        }
                        Button(t("رد","Dismiss")){s.rejectCorrection(rule,to:seg)}.buttonStyle(.bordered).disabled(!s.correctionLearning)
                        Button(t("جایگزین کن","Replace")){s.applyCorrection(rule,to:seg)}
                            .buttonStyle(.bordered).help(t("فقط اولین مورد باقی‌مانده را جایگزین می‌کند.","Replace only the first remaining occurrence."))
                            .accessibilityIdentifier("apply-correction-"+rule.id.uuidString)
                    }.padding(7).background(raised,in:RoundedRectangle(cornerRadius:7))
                }
                if suggestions.count>3{
                    Button(showAllEditorSuggestions ? t("نمایش کمتر","Show less"):t("نمایش همه پیشنهادها","Show all suggestions")){showAllEditorSuggestions.toggle()}
                        .buttonStyle(.plain).font(uiFont(11)).foregroundStyle(accent)
                }
            }
            if let feedback=s.correctionFeedback(seg){
                Label(feedback,systemImage:"book.closed").font(uiFont(10)).foregroundStyle(.secondary)
            }
        }.padding(8).background(base,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(outline))
            .onChange(of:seg.id){_,_ in showAllEditorSuggestions=false}
    }
    @State private var editorScrubValue:Double?
    @State private var editorScrubWasPlaying=false
    func editorPlaybackControls(_ seg:LiveSegment)->some View{
        let range=s.listeningRange(seg)
        let length=range.duration
        let position=min(length,max(0,editorScrubValue ?? s.miniPlayerPosition(seg)))
        return VStack(spacing:7){
            HStack(spacing:7){
                editorIcon("arrow.counterclockwise",t("۳ ثانیه عقب در همین قطعه","Back 3 seconds within segment"),seconds:true){s.skipSegment(seg,-3)}
                editorIcon(s.isPlayingSegment(seg) ? "pause.fill":"play.fill",t("پخش / مکث قطعه","Play / pause segment"),selected:true){s.playSegment(seg)}
                    .accessibilityIdentifier("editor-play-toggle").accessibilityValue(s.isPlayingSegment(seg) ? "playing":"paused").playbackClickProbe("editor-play-toggle")
                editorIcon("arrow.clockwise",t("۳ ثانیه جلو در همین قطعه","Forward 3 seconds within segment"),seconds:true){s.skipSegment(seg,3)}
                Text(reviewClock((position*1000).rounded()/1000)).font(uiFont(11,.medium)).monospacedDigit().foregroundStyle(accent)
                Slider(value:Binding(get:{position},set:{value in
                    if editorScrubValue != nil{editorScrubValue=value}
                    else{s.scrubEditor(seg,relative:value,resume:s.playing)}
                }),in:0...max(0.04,length),onEditingChanged:{dragging in
                    if dragging{
                        s.cancelEditorAutoResume();editorScrubWasPlaying=s.playing
                        editorScrubValue=s.miniPlayerPosition(seg)
                        if editorScrubWasPlaying{s.pausePlayback()}
                    }else if let value=editorScrubValue{
                        editorScrubValue=nil;s.scrubEditor(seg,relative:value,resume:editorScrubWasPlaying)
                    }
                }).accessibilityLabel(t("موقعیت پخش در قطعه","Segment playback position"))
                    .accessibilityValue(reviewClock((position*1000).rounded()/1000))
                Text(reviewClock((length*1000).rounded()/1000)).font(uiFont(11,.medium)).monospacedDigit().foregroundStyle(.secondary)
            }.environment(\.layoutDirection,.leftToRight)
            HStack(spacing:4){
                Text(range.estimated ? t("بازه پخش تخمینی","Estimated listening range"):t("میانبر پخش","Playback keys"))
                    .font(uiFont(10)).foregroundStyle(.secondary)
                    .help(range.estimated ? t("زمان خام قطعه مدت معتبر ندارد. بازه شنیدن از زمان‌های مجاور تخمین زده شده و زمان خام تغییر نمی‌کند.","The raw segment has no positive duration. Listening uses an estimated nearby range; original timestamps are unchanged."):"")
                Spacer(minLength:0)
                Text("⌥ ←     ⌥ Space     ⌥ →").font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(.secondary).environment(\.layoutDirection,.leftToRight)
            }
        }.padding(8).background(base,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(outline))
            .disabled(s.audio==nil || length<=0).opacity(s.audio==nil ? 0.6:1)
            .onChange(of:seg.id){_,_ in editorScrubValue=nil}
    }
    func editorOption(_ title:String,icon:String,active:Bool,enabled:Bool=true,help:String,action:@escaping()->Void)->some View{
        let highlighted=active && enabled
        return Button(action:action){
            HStack(spacing:6){
                Image(systemName:icon).font(.system(size:13,weight:.semibold))
                Text(title).font(uiFont(11,.medium)).lineLimit(1)
                Image(systemName:highlighted ? "checkmark.circle.fill":"circle").font(.system(size:12))
            }.foregroundStyle(highlighted ? accent:Color.secondary)
                .padding(.horizontal,9).frame(height:34)
                .background(highlighted ? accent.opacity(0.12):raised,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(highlighted ? accent.opacity(0.35):outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().disabled(!enabled).opacity(enabled ? 1:0.55)
            .accessibilityLabel(title).accessibilityValue(!enabled ? t("در دسترس نیست","Unavailable"):active ? t("فعال","On"):t("غیرفعال","Off"))
            .help(help)
    }
    var editorPauseToggle:some View{
        editorOption(t("مکث با کلیک","Pause on click"),icon:"pause.circle",active:s.pauseOnEditorClick,
            help:t("با کلیک در متن، صدا مکث می‌کند؛ با دکمه پخش از همان نقطه ادامه می‌یابد.","Click text to pause; press play to resume from the paused position.")){s.pauseOnEditorClick.toggle()}
    }
    var editorLoopToggle:some View{
        editorOption(t("تکرار تا پایان ویرایش","Loop while editing"),icon:"repeat",active:s.loopWhileEditing,
            help:t("روشن یا خاموش کردن تکرار همین قطعه","Toggle repetition of this segment")){s.loopWhileEditing.toggle()}
    }

    var playerBar:some View{
        VStack(spacing:7){
            HStack(spacing:12){
                ChoiceRow(title:t("سرعت پخش","Playback speed"),icon:"speedometer",value:Studio.rateLabel(s.playbackSpeed),
                    items:Studio.playbackRates.map{rate in ChoiceItem(id:String(rate),title:Studio.rateLabel(rate),subtitle:rate==1 ? t("سرعت عادی","Normal speed"):"")},
                    selection:String(s.playbackSpeed),fa:s.fa,enabled:s.audio != nil && s.duration>0,searchable:false,compact:true){id in
                        if let rate=Float(id){s.changeSpeed(rate)}
                    }.fixedSize()
                Button{s.seek(max(0,s.playbackTime-10))}label:{Image(systemName:"gobackward.10").font(.system(size:17))}.buttonStyle(.plain)
                Button{s.togglePlayback()}label:{
                    Image(systemName:s.playing ? "pause.fill":"play.fill").font(.system(size:18,weight:.semibold)).foregroundStyle(.white).frame(width:44,height:44).background(actionColor,in:Circle())
                }.buttonStyle(.plain).accessibilityLabel(s.playing ? t("توقف پخش","Pause playback"):t("پخش","Play"))
                    .accessibilityIdentifier("main-play-toggle").accessibilityValue(s.playing ? "playing":"paused").playbackClickProbe("main-play-toggle")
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
                            let x:CGFloat=size.width*CGFloat(progress)
                            ctx.fill(Path(ellipseIn:CGRect(x:x-CGFloat(4),y:size.height/CGFloat(2)-CGFloat(4),width:8,height:8)),with:.color(.white))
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
        ChoiceRow(title:t("مدل تشخیص گفتار","Recognition model"),icon:"cpu",value:s.names[s.model],items:s.catalog.indices.map{i in ChoiceItem(id:String(i),title:s.names[i],subtitle:prettyBytes(s.sizes[i])+" · "+s.modelAvailability(i),icon:i<3 ? ["bolt","gauge.with.dots.needle.67percent","waveform.path.ecg"][i]:"waveform")},selection:String(s.model),fa:s.fa,enabled:!s.busy && !s.autoStarting && !s.downloadBusy,searchable:false){if let i=Int($0){s.model=i}}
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
    @State private var correctionSearch=""
    @State private var correctionSource=""
    @State private var correctionReplacement=""
    @State private var correctionFilter="all"
    @State private var correctionSort="recent"
    @State private var correctionPageIndex=0
    @State private var correctionEditing:UUID?
    @State private var correctionEditOpen=false
    @State private var correctionEditSource=""
    @State private var correctionEditReplacement=""
    @State private var correctionDelete:CorrectionRule?
    func dictionaryField(_ title:String,_ hint:String,_ value:Binding<String>,icon:String?=nil)->some View{
        VStack(alignment:.leading,spacing:6){
            if !title.isEmpty{Text(title).font(uiFont(12,.medium))}
            HStack(spacing:8){
                if let icon=icon{Image(systemName:icon).foregroundStyle(.secondary)}
                DictionaryTextInput(value:value,placeholder:hint,rtl:s.fa).frame(height:24)
                if !value.wrappedValue.isEmpty{
                    Button{value.wrappedValue=""}label:{Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)}.buttonStyle(.plain)
                }
            }.padding(.horizontal,12).frame(height:42)
                .background(base,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(outline))
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    func dictionaryMetric(_ title:String,_ count:Int,_ icon:String,_ color:Color)->some View{
        HStack(spacing:10){
            Image(systemName:icon).font(.system(size:18)).foregroundStyle(color).frame(width:36,height:36).background(color.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:3){
                Text(title).font(uiFont(11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                Text(localizedDigits(String(count))).font(uiFont(20,.semibold)).monospacedDigit()
            }
            Spacer(minLength:0)
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(surface,in:RoundedRectangle(cornerRadius:12)).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(outline))
    }
    var filteredCorrections:[CorrectionRule]{
        let q=CorrectionMemory.matchKey(correctionSearch)
        let rows=s.correctionMemory.rules.filter{r in
            (q.isEmpty || CorrectionMemory.matchKey(r.source).contains(q) || CorrectionMemory.matchKey(r.replacement).contains(q)) &&
            (dictionaryDomainFilter=="all" || AdaptiveV2.scope(r,s.correctionMemory).contains(dictionaryDomainFilter)) &&
            (correctionFilter=="all" || (correctionFilter=="active" && r.enabled) || (correctionFilter=="inactive" && !r.enabled) || (correctionFilter=="learned" && !r.evidence.isEmpty) || (correctionFilter=="manual" && r.manual))
        }
        if correctionSort=="frequent"{return rows.sorted{$0.evidence.count>$1.evidence.count}}
        if correctionSort=="alphabet"{return rows.sorted{$0.source.localizedStandardCompare($1.source) == .orderedAscending}}
        return Array(rows.reversed())
    }
    func clearCorrectionForm(){correctionSource="";correctionReplacement=""}
    func saveCorrectionForm(){
        let a=correctionSource.trimmingCharacters(in:.whitespacesAndNewlines),b=correctionReplacement.trimmingCharacters(in:.whitespacesAndNewlines)
        guard CorrectionMemory.valid(a,b) else{return}
        var m=s.correctionMemory;m.learn(a,b,evidence:"",manual:true)
        if let rule=m.rules.first(where:{$0.source==a && $0.replacement==b}){
            if m.manualDomains==nil{m.manualDomains=[:]}
            m.manualDomains?[rule.id.uuidString]=manualCorrectionInDomain ? s.correctionDomain:AdaptiveDomain.general
        }
        s.updateCorrections(m);if s.correctionError.isEmpty{clearCorrectionForm()}
    }
    func saveDictionaryEdit(){
        let a=correctionEditSource.trimmingCharacters(in:.whitespacesAndNewlines),b=correctionEditReplacement.trimmingCharacters(in:.whitespacesAndNewlines)
        guard CorrectionMemory.valid(a,b),let id=correctionEditing else{return}
        var m=s.correctionMemory
        guard let i=m.rules.firstIndex(where:{$0.id==id}) else{correctionEditOpen=false;return}
        if m.rules[i].source != a || m.rules[i].replacement != b{
            let enabled=m.rules[i].enabled
            let domain=m.manualDomains?[id.uuidString]
            m.manualDomains?.removeValue(forKey:id.uuidString)
            m.rules.remove(at:i)
            m.learn(a,b,evidence:"",manual:true)
            if let j=m.rules.firstIndex(where:{$0.source==a && $0.replacement==b}){
                m.rules[j].enabled=enabled
                if let domain=domain{if m.manualDomains==nil{m.manualDomains=[:]};m.manualDomains?[m.rules[j].id.uuidString]=domain}
            }
        }
        s.updateCorrections(m)
        if s.correctionError.isEmpty{correctionEditOpen=false}
    }
    // Use the available content width, not the physical screen width.
    // 18pt page inset and 18pt panel inset on each side.
    static func dictionaryColumns(_ detail:CGFloat)->Int{
        let available=max(0,detail-72)
        return max(1,min(4,Int((available+10)/330)))
    }
    func dictionaryRuleButton(_ icon:String,_ title:String,color:Color = .secondary,action:@escaping()->Void)->some View{
        Button(action:action){
            Image(systemName:icon).font(.system(size:12,weight:.medium))
                .foregroundStyle(color).frame(width:30,height:28)
                .background(base,in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
    func dictionaryRule(_ rule:CorrectionRule)->some View{
        VStack(alignment:.leading,spacing:9){
            HStack(alignment:.firstTextBaseline,spacing:8){
                Text(rule.source).font(uiFont(13,.medium)).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:s.fa ? "arrow.left":"arrow.right").font(.system(size:11,weight:.medium)).foregroundStyle(accent)
                Text(rule.replacement).font(uiFont(14,.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack(spacing:6){
                VStack(alignment:.leading,spacing:3){
                    Text(rule.manual && !rule.evidence.isEmpty ? t("دستی و آموخته‌شده","Manual & learned") : rule.manual ? t("دستی","Manual"):t("آموخته‌شده","Learned"))
                        .font(uiFont(10,.medium)).foregroundStyle(rule.manual ? accent:Color.green)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(AdaptiveV2.scope(rule,s.correctionMemory).sorted().map{$0==AdaptiveDomain.general ? t("عمومی","General"):$0}.joined(separator:" · ")).font(uiFont(10)).lineLimit(1).foregroundStyle(.secondary)
                    Text(t("نمونه‌ها: ","Examples: ")+localizedDigits(String(rule.evidence.count)))
                        .font(uiFont(10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:2)
                dictionaryRuleButton(rule.enabled ? "checkmark.circle.fill":"circle",rule.enabled ? t("فعال؛ کلیک برای غیرفعال کردن","Enabled; click to disable"):t("غیرفعال؛ کلیک برای فعال کردن","Disabled; click to enable"),color:rule.enabled ? .green:.secondary){
                    var m=s.correctionMemory
                    if let i=m.rules.firstIndex(where:{$0.id==rule.id}){m.rules[i].enabled.toggle();s.updateCorrections(m)}
                }.accessibilityValue(rule.enabled ? t("فعال","Enabled"):t("غیرفعال","Disabled"))
                dictionaryRuleButton("pencil",t("ویرایش عبارت","Edit phrase")){correctionEditing=rule.id;correctionEditSource=rule.source;correctionEditReplacement=rule.replacement;correctionEditOpen=true}
                dictionaryRuleButton("trash",t("حذف عبارت","Delete phrase"),color:.red){correctionDelete=rule}
            }
        }.padding(11).frame(maxWidth:.infinity,minHeight:86,alignment:.leading)
            .background(raised,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(outline))
            .opacity(rule.enabled ? 1:0.72)
            .help(rule.source+" / "+rule.replacement)
            .accessibilityIdentifier("dictionary-rule-"+rule.id.uuidString)
    }
    var dictionaryTotalMetric:some View{dictionaryMetric(t("کل عبارت‌ها","All phrases"),s.correctionMemory.rules.count,"book.closed",accent).frame(minWidth:140)}
    var dictionaryActiveMetric:some View{dictionaryMetric(t("فعال","Enabled"),s.correctionMemory.rules.filter{$0.enabled}.count,"checkmark.circle",.green).frame(minWidth:140)}
    var dictionaryLearnedMetric:some View{dictionaryMetric(t("آموخته‌شده","Learned"),s.correctionMemory.rules.filter{!$0.evidence.isEmpty}.count,"sparkles",.orange).frame(minWidth:140)}
    var dictionaryManualMetric:some View{dictionaryMetric(t("دستی","Manual"),s.correctionMemory.rules.filter{$0.manual}.count,"pencil.line",accent).frame(minWidth:140)}
    func dictionarySwitch(_ title:String,_ subtitle:String,_ value:Binding<Bool>)->some View{
        HStack(spacing:12){
            VStack(alignment:.leading,spacing:4){
                Text(title).font(uiFont(13,.medium))
                Text(subtitle).font(uiFont(11)).foregroundStyle(.secondary)
            }
            Spacer(minLength:4)
            Text(value.wrappedValue ? t("فعال","On"):t("غیرفعال","Off")).font(uiFont(11,.medium)).foregroundStyle(value.wrappedValue ? Color.green:Color.secondary)
            Toggle(title,isOn:value).labelsHidden().toggleStyle(.switch).accessibilityLabel(title)
        }.padding(10).background(raised,in:RoundedRectangle(cornerRadius:9))
    }
    @State private var dictionaryLearningExpanded=false
    @State private var dictionaryAddExpanded=CommandLine.arguments.contains("--test-dictionary-ui")
    func dictionaryDisclosure(_ title:String,_ icon:String,expanded:Binding<Bool>)->some View{
        Button{
            withAnimation(.easeInOut(duration:0.16)){expanded.wrappedValue.toggle()}
        }label:{
            HStack(spacing:8){
                Image(systemName:icon).foregroundStyle(accent)
                Text(title).font(uiFont(12,.medium)).lineLimit(1)
                Spacer(minLength:0)
                Image(systemName:expanded.wrappedValue ? "chevron.up":"chevron.down").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
            }.padding(.horizontal,12).frame(height:40)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(surface,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(outline))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityValue(expanded.wrappedValue ? t("باز","Expanded"):t("جمع‌شده","Collapsed"))
    }
    func dictionaryPager(page:Int,pageCount:Int,total:Int,shown:Int)->some View{
        HStack(spacing:7){
            Text(localizedDigits(String(page*CorrectionPage.size+1))+"–"+localizedDigits(String(page*CorrectionPage.size+shown))+" / "+localizedDigits(String(total))).font(uiFont(11)).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength:0)
            Button{correctionPageIndex=max(0,page-1)}label:{Image(systemName:s.fa ? "chevron.right":"chevron.left").frame(width:24,height:22)}.buttonStyle(.bordered).disabled(page==0).help(t("صفحه قبل","Previous page"))
            Text(localizedDigits(String(page+1))+" / "+localizedDigits(String(pageCount))).font(uiFont(11,.medium)).monospacedDigit()
            Button{correctionPageIndex=min(pageCount-1,page+1)}label:{Image(systemName:s.fa ? "chevron.left":"chevron.right").frame(width:24,height:22)}.buttonStyle(.bordered).disabled(page>=pageCount-1).help(t("صفحه بعد","Next page"))
        }.padding(.vertical,3)
    }
    @State private var adaptiveDashboardExpanded=CommandLine.arguments.contains("--test-adaptive-v2-ui")
    @State private var dictionaryDomainFilter="all"
    var dictionaryDomains:[String]{
        let observed=(s.correctionMemory.trainingMetadata ?? [:]).values.map(\.domain)
        let manual=Array((s.correctionMemory.manualDomains ?? [:]).values)
        return Array(Set(observed+manual+[AdaptiveDomain.general])).sorted()
    }
    var dictionaryDomainPicker:some View{
        let items=[ChoiceItem(id:"all",title:t("تمام حوزه‌ها","All domains"))]+dictionaryDomains.map{ChoiceItem(id:$0,title:$0==AdaptiveDomain.general ? t("عمومی","General"):$0)}
        return ChoiceRow(title:t("حوزه تخصصی","Domain"),icon:"folder",value:items.first(where:{$0.id==dictionaryDomainFilter})?.title ?? items[0].title,items:items,selection:dictionaryDomainFilter,fa:s.fa,enabled:true,searchable:true,matchTriggerWidth:true){dictionaryDomainFilter=$0}.frame(minWidth:160)
    }
    @State private var manualCorrectionInDomain=false
    @State private var domainDraft=""
    func adaptivePercent(_ numerator:Int,_ denominator:Int)->String{
        denominator>0 ? localizedDigits(String(format:"%.1f",100*Double(numerator)/Double(denominator)))+"%":"—"
    }
    var adaptiveDashboard:some View{
        let decisions=Array((s.correctionMemory.decisions ?? [:]).values)
        let accepted=decisions.filter{$0.outcome=="accepted"}.count
        let negative=decisions.count-accepted
        let reviewed=(s.correctionMemory.trainingMetadata ?? [:]).values.filter{$0.reviewed}.count
        let domains=Set((s.correctionMemory.trainingMetadata ?? [:]).values.map(\.domain)).union((s.correctionMemory.manualDomains ?? [:]).values)
        return Panel{
            VStack(alignment:.leading,spacing:10){
                groupTitle(t("موتور تطبیقی V2","Adaptive Engine V2"),"brain.head.profile")
                Text(t("یادگیری محلی؛ امتیاز مبتنی بر شواهد است، نه احتمال کالیبره‌شده.","Local learning; scores are evidence-based, not calibrated probabilities.")).font(uiFont(11)).foregroundStyle(.secondary)
                ViewThatFits(in:.horizontal){
                    HStack(spacing:8){
                        dictionaryMetric(t("نمونه زمینه‌ای","Context examples"),s.correctionMemory.adaptiveObservationCount,"sparkles",accent).frame(minWidth:130)
                        dictionaryMetric(t("بازبینی‌شده","Reviewed observations"),reviewed,"checkmark.seal",.green).frame(minWidth:130)
                        dictionaryMetric(t("پذیرفته‌شده","Accepted"),accepted,"checkmark.circle",.green).frame(minWidth:130)
                        dictionaryMetric(t("رد / بازگردانی","Rejected / reversed"),negative,"arrow.uturn.backward",.orange).frame(minWidth:130)
                    }
                    VStack(spacing:8){
                        HStack(spacing:8){
                            dictionaryMetric(t("نمونه زمینه‌ای","Context examples"),s.correctionMemory.adaptiveObservationCount,"sparkles",accent)
                            dictionaryMetric(t("بازبینی‌شده","Reviewed observations"),reviewed,"checkmark.seal",.green)
                        }
                        HStack(spacing:8){
                            dictionaryMetric(t("پذیرفته‌شده","Accepted"),accepted,"checkmark.circle",.green)
                            dictionaryMetric(t("رد / بازگردانی","Rejected / reversed"),negative,"arrow.uturn.backward",.orange)
                        }
                    }
                }
                HStack{Text(t("نرخ پذیرش ثبت‌شده","Recorded acceptance rate")).font(uiFont(12));Spacer();Text(adaptivePercent(accepted,decisions.count)).font(uiFont(14,.semibold)).foregroundStyle(accent)}
                Text(t("این نرخ دقت مدل نیست؛ فقط تصمیم‌های ثبت‌شده کاربر را نشان می‌دهد.","This is not model accuracy; it reflects recorded user decisions only.")).font(uiFont(10)).foregroundStyle(.secondary)
                Divider()
                groupTitle(t("حوزه تخصصی پروژه جاری","Active project domain"),"folder")
                HStack{
                    Text(s.correctionDomain==AdaptiveDomain.general ? t("عمومی","General"):s.correctionDomain).font(uiFont(13,.medium))
                    Spacer()
                    Text(localizedDigits(String(domains.count))+t(" حوزه آموخته‌شده"," learned domains")).font(uiFont(11)).foregroundStyle(.secondary)
                }
                ViewThatFits(in:.horizontal){
                    HStack{dictionaryField("",t("مثلا مدار منطقی","e.g. digital logic"),$domainDraft);Button(t("ذخیره حوزه","Save domain")){s.setCorrectionDomain(domainDraft)}.buttonStyle(.bordered)}
                    VStack{dictionaryField("",t("مثلا مدار منطقی","e.g. digital logic"),$domainDraft);Button(t("ذخیره حوزه","Save domain")){s.setCorrectionDomain(domainDraft)}.buttonStyle(.bordered)}
                }.disabled(s.audio==nil)
                if !domains.isEmpty{
                    Menu(t("حوزه‌های آموخته‌شده","Learned domains")){
                        Button(t("عمومی","General")){s.setCorrectionDomain(AdaptiveDomain.general)}
                        ForEach(domains.sorted().filter{$0 != AdaptiveDomain.general},id:\.self){domain in Button(domain){s.setCorrectionDomain(domain)}}
                    }.disabled(s.audio==nil)
                }
                Divider()
                HStack{
                    groupTitle(t("ارزیابی مستقل","Held-out evaluation"),"chart.bar.xaxis")
                    Spacer()
                    Button(t("انتخاب پروژه آزمون","Choose test project")){s.evaluateAdaptiveProject()}.buttonStyle(.bordered).disabled(s.adaptiveEvaluating)
                }
                Text(t("فقط قطعه‌های تاییدشده‌ای که در داده آموزشی شناخته نشده‌اند بررسی می‌شوند؛ فایل آزمون وارد آموزش نمی‌شود.","Only approved segments not known to training are evaluated; the test file is never imported into training.")).font(uiFont(11)).foregroundStyle(.secondary)
                if s.adaptiveEvaluating{ProgressView().controlSize(.small)}
                if !s.adaptiveEvaluationError.isEmpty{Text(s.adaptiveEvaluationError).font(uiFont(11)).foregroundStyle(.red)}
                if let r=s.adaptiveEvaluation{
                    Text(localizedDigits(String(r.segments))+t(" قطعه آزمون، "," test segments, ")+localizedDigits(String(r.skipped))+t(" همپوشان حذف‌شده"," overlapping skipped")).font(uiFont(11))
                    if r.segments>0{
                        HStack{Text(t("Precision V1 / V2","Precision V1 / V2"));Spacer();Text(adaptivePercent(r.baselineCorrect,r.baselineProposed)+" / "+adaptivePercent(r.correct,r.proposed))}
                        HStack{Text(t("Recall V1 / V2","Recall V1 / V2"));Spacer();Text(adaptivePercent(r.baselineCorrect,r.expected)+" / "+adaptivePercent(r.correct,r.expected))}
                        HStack{Text(t("WER خام / V1 / V2","Raw / V1 / V2 WER"));Spacer();Text(adaptivePercent(r.rawErrors,r.referenceWords)+" / "+adaptivePercent(r.baselineErrors,r.referenceWords)+" / "+adaptivePercent(r.simulatedErrors,r.referenceWords))}
                        HStack{Text(t("CER خام / V2","Raw / V2 CER"));Spacer();Text(adaptivePercent(r.rawCharacterErrors,r.referenceCharacters)+" / "+adaptivePercent(r.simulatedCharacterErrors,r.referenceCharacters))}
                        Text(t("WER شبیه‌سازی با اعمال فرضی پیشنهادهاست؛ متن واقعی تغییر نمی‌کند.","Simulated WER assumes suggested replacements; actual text remains unchanged.")).font(uiFont(10)).foregroundStyle(.secondary)
                    }else{Text(t("نمونه مستقل تاییدشده موجود نیست.","No independent approved test segments.")).foregroundStyle(.secondary)}
                }
            }.font(uiFont(12))
        }
    }
    func dictionaryPage(_ detail:CGFloat)->some View{
        let filtered=filteredCorrections
        let pageCount=CorrectionPage.count(filtered.count)
        let page=min(correctionPageIndex,pageCount-1)
        let visible=CorrectionPage.slice(filtered,page)
        return ScrollView{
            VStack(alignment:.leading,spacing:14){
                pageHeader(t("فرهنگ اصلاحات","Correction dictionary"),t("حافظه محلی اصلاحات؛ یادگیری پس از ذخیره و پیشنهاد بدون تغییر خودکار متن.","Local correction memory; learns after saving and suggests without changing text automatically."),"book.closed")
                ViewThatFits(in:.horizontal){
                    HStack(spacing:10){dictionaryTotalMetric;dictionaryActiveMetric;dictionaryLearnedMetric;dictionaryManualMetric}
                    VStack(spacing:10){
                        HStack(spacing:10){dictionaryTotalMetric;dictionaryActiveMetric}
                        HStack(spacing:10){dictionaryLearnedMetric;dictionaryManualMetric}
                    }
                }
                dictionaryDisclosure(t("موتور تطبیقی و ارزیابی","Adaptive engine & evaluation"),"brain.head.profile",expanded:$adaptiveDashboardExpanded)
                if adaptiveDashboardExpanded{adaptiveDashboard}
                HStack(spacing:10){
                    dictionaryDisclosure(t("یادگیری و پیشنهاد","Learning & suggestions"),"sparkles",expanded:$dictionaryLearningExpanded)
                    dictionaryDisclosure(t("افزودن عبارت","Add phrase"),"plus.circle",expanded:$dictionaryAddExpanded)
                }
                if dictionaryLearningExpanded{
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("یادگیری و پیشنهاد","Learning & suggestions"),"sparkles")
                        dictionarySwitch(t("یادگیری خودکار","Automatic learning"),t("اصلاحات پس از ذخیره موفق پروژه ثبت می‌شوند.","Learn replacements after a successful project save."),$s.correctionLearning)
                        dictionarySwitch(t("پیشنهاد اصلاح در ویرایشگر","Editor suggestions"),t("اعمال پیشنهاد فقط با انتخاب شما انجام می‌شود.","Apply a suggestion only when you choose it."),$s.correctionSuggestionsEnabled)
                        dictionarySwitch(t("موتور تطبیقی محلی","Local adaptive engine"),t("رتبه‌بندی پیشنهادها بر اساس زمینه آموخته‌شده؛ بدون تغییر خودکار متن.","Rank suggestions using learned context; never change text automatically."),$s.adaptiveSuggestionsEnabled)
                        HStack{
                            Label(t("نمونه‌های زمینه‌ای آموزش","Context training examples"),systemImage:"brain.head.profile").font(uiFont(11,.medium)).foregroundStyle(accent)
                            Spacer()
                            Text(localizedDigits(String(s.correctionMemory.adaptiveObservationCount))).font(uiFont(14,.semibold)).monospacedDigit()
                        }.padding(9).background(raised,in:RoundedRectangle(cornerRadius:7))
                        Divider()
                        ViewThatFits(in:.horizontal){
                            HStack{Text(t("اصلاحات قبلی پروژه باز را هم بررسی کنید.","Recover earlier edits in the open project.")).font(uiFont(12)).foregroundStyle(.secondary);Spacer();Button(t("یادگیری از پروژه جاری","Learn from current project")){s.importCurrentCorrections()}.buttonStyle(.bordered)}
                            VStack(alignment:.leading){Text(t("اصلاحات قبلی پروژه باز را هم بررسی کنید.","Recover earlier edits in the open project.")).font(uiFont(12)).foregroundStyle(.secondary);Button(t("یادگیری از پروژه جاری","Learn from current project")){s.importCurrentCorrections()}.buttonStyle(.bordered)}
                        }.disabled(!s.correctionLearning || s.edits.isEmpty || !s.correctionError.isEmpty)
                        Text(t("عبارت‌ها تنها روی همین مک ذخیره می‌شوند. پیشنهادها با انتخاب شما اعمال می‌شوند.","Phrases stay on this Mac. Suggestions are applied only on request.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                }
                }
                if !s.correctionError.isEmpty{Label(s.correctionError,systemImage:"exclamationmark.triangle").foregroundStyle(.red).font(uiFont(12))}
                if dictionaryAddExpanded{
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        groupTitle(t("افزودن عبارت","Add phrase"),"plus.circle")
                        ViewThatFits(in:.horizontal){
                            HStack(spacing:12){dictionaryField(t("عبارت اصلی","Original phrase"),t("عبارت اشتباه","Original phrase"),$correctionSource).frame(minWidth:180);dictionaryField(t("عبارت اصلاح‌شده","Replacement"),t("اصلاح پیشنهادی","Replacement"),$correctionReplacement).frame(minWidth:180)}
                            VStack(spacing:10){dictionaryField(t("عبارت اصلی","Original phrase"),t("عبارت اشتباه","Original phrase"),$correctionSource);dictionaryField(t("عبارت اصلاح‌شده","Replacement"),t("اصلاح پیشنهادی","Replacement"),$correctionReplacement)}
                        }
                        Toggle(t("اختصاص به حوزه پروژه جاری","Scope to active project domain"),isOn:$manualCorrectionInDomain).disabled(s.audio==nil || s.correctionDomain==AdaptiveDomain.general)
                        HStack{
                            Text(t("حداکثر چهار کلمه برای هر عبارت","Up to four words per phrase")).font(uiFont(11)).foregroundStyle(.secondary)
                            Spacer()
                            Button(t("پاک کردن","Clear")){clearCorrectionForm()}.buttonStyle(.bordered)
                            Button(t("افزودن به فرهنگ","Add to dictionary")){saveCorrectionForm()}.buttonStyle(.borderedProminent)
                                .disabled(!CorrectionMemory.valid(correctionSource.trimmingCharacters(in:.whitespacesAndNewlines),correctionReplacement.trimmingCharacters(in:.whitespacesAndNewlines)) || !s.correctionError.isEmpty)
                        }
                    }
                }
                }
                Panel{
                    VStack(alignment:.leading,spacing:12){
                        HStack{groupTitle(t("عبارت‌های ثبت‌شده","Saved phrases"),"list.bullet");Spacer();Text(localizedDigits(String(filtered.count))).foregroundStyle(.secondary)}
                        dictionaryField("",t("جستجوی عبارت‌ها","Search phrases"),$correctionSearch,icon:"magnifyingglass")
                        ViewThatFits(in:.horizontal){
                            HStack(spacing:12){dictionaryFilterPicker;dictionarySortPicker;dictionaryDomainPicker}
                            VStack(alignment:.leading,spacing:8){dictionaryFilterPicker;dictionarySortPicker;dictionaryDomainPicker}
                        }
                        if filtered.isEmpty{
                            VStack(spacing:8){
                                Image(systemName:"book.closed").font(.system(size:29)).foregroundStyle(.secondary)
                                Text(s.correctionMemory.rules.isEmpty ? t("هنوز عبارتی ثبت نشده است","No phrases yet"):t("نتیجه‌ای پیدا نشد","No matching phrases")).font(uiFont(15,.semibold))
                                Text(s.correctionMemory.rules.isEmpty ? t("متن را ویرایش و ذخیره کنید یا یک عبارت در فرم بالا اضافه کنید.","Edit and save a transcript or add a phrase above."):t("جستجو یا فیلتر را تغییر دهید.","Change the search or filter.")).font(uiFont(12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }.frame(maxWidth:.infinity).padding(.vertical,24)
                        }else{
                            if pageCount>1{dictionaryPager(page:page,pageCount:pageCount,total:filtered.count,shown:visible.count)}
                            LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:0),spacing:10,alignment:.top),count:Self.dictionaryColumns(detail)),alignment:.leading,spacing:10){
                                ForEach(visible){dictionaryRule($0)}
                            }
                            if pageCount>1{dictionaryPager(page:page,pageCount:pageCount,total:filtered.count,shown:visible.count)}
                        }
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(pageInset)
        }.background(base)
        .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        .onChange(of:correctionSearch){_,_ in correctionPageIndex=0}
        .onChange(of:correctionFilter){_,_ in correctionPageIndex=0}
        .onChange(of:dictionaryDomainFilter){_,_ in correctionPageIndex=0}
        .onChange(of:correctionSort){_,_ in correctionPageIndex=0}
        .onChange(of:filtered.count){_,count in correctionPageIndex=min(correctionPageIndex,CorrectionPage.count(count)-1)}
        .sheet(isPresented:$correctionEditOpen,onDismiss:{correctionEditing=nil;correctionEditSource="";correctionEditReplacement=""}){
            VStack(alignment:.leading,spacing:16){
                pageHeader(t("ویرایش عبارت","Edit phrase"),t("اصلاح پیشنهادی را به‌روزرسانی کنید.","Update the suggested replacement."),"pencil")
                dictionaryField(t("عبارت اصلی","Original phrase"),t("عبارت اشتباه","Original phrase"),$correctionEditSource)
                dictionaryField(t("عبارت اصلاح‌شده","Replacement"),t("اصلاح پیشنهادی","Replacement"),$correctionEditReplacement)
                if !s.correctionError.isEmpty{Text(s.correctionError).foregroundStyle(.red).font(uiFont(12))}
                HStack{
                    Spacer()
                    Button(t("انصراف","Cancel")){correctionEditOpen=false}.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                    Button(t("ذخیره تغییر","Save changes")){saveDictionaryEdit()}.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!CorrectionMemory.valid(correctionEditSource.trimmingCharacters(in:.whitespacesAndNewlines),correctionEditReplacement.trimmingCharacters(in:.whitespacesAndNewlines)) || !s.correctionError.isEmpty)
                }
            }.padding(22).frame(width:460).background(surface)
                .environment(\.layoutDirection,s.fa ? .rightToLeft:.leftToRight)
        }
        .alert(t("حذف عبارت؟","Delete phrase?"),isPresented:Binding(get:{correctionDelete != nil},set:{if !$0{correctionDelete=nil}}),presenting:correctionDelete){rule in
            Button(t("حذف","Delete"),role:.destructive){var m=s.correctionMemory;m.rules.removeAll{$0.id==rule.id};s.updateCorrections(m);correctionDelete=nil}
            Button(t("انصراف","Cancel"),role:.cancel){correctionDelete=nil}
        }message:{rule in Text(rule.source+" / "+rule.replacement)}
    }
    var dictionaryFilterPicker:some View{
        let items=[ChoiceItem(id:"all",title:t("همه","All")),ChoiceItem(id:"active",title:t("فعال","Enabled")),ChoiceItem(id:"inactive",title:t("غیرفعال","Disabled")),ChoiceItem(id:"learned",title:t("آموخته‌شده","Learned")),ChoiceItem(id:"manual",title:t("دستی","Manual"))]
        return ChoiceRow(title:t("وضعیت","Filter"),icon:"line.3.horizontal.decrease.circle",value:items.first(where:{$0.id==correctionFilter})?.title ?? items[0].title,items:items,selection:correctionFilter,fa:s.fa,enabled:true,searchable:false,matchTriggerWidth:true){correctionFilter=$0}.frame(minWidth:170)
    }
    var dictionarySortPicker:some View{
        let items=[ChoiceItem(id:"recent",title:t("ترتیب ثبت","Insertion order")),ChoiceItem(id:"frequent",title:t("پرتکرارترین","Most examples")),ChoiceItem(id:"alphabet",title:t("الفبا","Alphabetical"))]
        return ChoiceRow(title:t("ترتیب","Sort"),icon:"arrow.up.arrow.down",value:items.first(where:{$0.id==correctionSort})?.title ?? items[0].title,items:items,selection:correctionSort,fa:s.fa,enabled:true,searchable:false,matchTriggerWidth:true){correctionSort=$0}.frame(minWidth:170)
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
    var enhancementItems:[ChoiceItem]{
        [
            ChoiceItem(id:"native-dsp-v1",title:"Native DSP",subtitle:t("فیلترهای صوتی سنتی","Classical audio filters"),icon:"waveform.path"),
            ChoiceItem(id:"deepfilter-v3-v1",title:"DeepFilterNet 3",subtitle:t("حذف نویز هوشمند · ۴۸ کیلوهرتز","Neural denoising · 48 kHz"),icon:"brain.head.profile"),
            ChoiceItem(id:"hybrid-df3-v1",title:"Hybrid",subtitle:t("ترکیب دو موتور · آزمایشی","Both engines · experimental"),icon:"square.3.layers.3d")
        ]
    }
    func enhancementOption(_ title:String,_ value:Binding<Bool>)->some View{
        Toggle(isOn:value){Text(title).font(uiFont(12))}
            .toggleStyle(.checkbox).frame(maxWidth:.infinity,alignment:.leading)
            .padding(.vertical,4)
    }
    var enhancementPanel:some View{
        VStack(alignment:.leading,spacing:12){
            HStack(spacing:9){
                Image(systemName:"waveform.path").font(.system(size:16,weight:.medium))
                    .foregroundStyle(s.enhancement.enabled ? accent:Color.secondary).frame(width:30,height:30)
                    .background((s.enhancement.enabled ? accent:Color.secondary).opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading,spacing:3){
                    Text(t("بهبود صدا","Audio enhancement")).font(uiFont(13,.semibold))
                    Text(s.enhancement.enabled ? t("فعال · ","On · ")+s.enhancement.engineDisplayName+" · "+s.enhancementProfileName(s.enhancement.profile):t("خاموش · صدای اصلی","Off · Original audio")).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:0)
                Toggle("",isOn:$s.enhancement.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityLabel(t("بهبود پیش از رونویسی","Enhance before transcription"))
            }
            if s.enhancement.enabled{
                Divider()
                ChoiceRow(title:t("موتور بهبود صدا","Enhancement engine"),icon:enhancementItems.first(where:{$0.id==s.enhancement.engine})?.icon ?? "waveform.path",value:s.enhancement.engineDisplayName,items:enhancementItems,selection:s.enhancement.engine,fa:s.fa,enabled:!s.enhancementLocked,searchable:false,matchTriggerWidth:true){s.enhancement.engine=$0}
                    .background(surface,in:RoundedRectangle(cornerRadius:11))
                    .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(outline).allowsHitTesting(false))
                if s.enhancement.engine != "native-dsp-v1"{
                    if !s.enhancement.denoise{Label(t("برای استفاده از موتور هوشمند، کاهش نویز را فعال کنید.","Enable Reduce noise to use the neural engine."),systemImage:"info.circle").font(uiFont(11)).foregroundStyle(.orange)}
                    if !Studio.deepFilterReady{Label(t("موتور DeepFilterNet در این نسخه موجود نیست.","DeepFilterNet is unavailable in this build."),systemImage:"exclamationmark.triangle").font(uiFont(11)).foregroundStyle(.orange)}
                }
                VStack(alignment:.leading,spacing:6){
                    Text(t("شدت نویزگیری","Noise reduction strength")).font(uiFont(11,.medium)).foregroundStyle(.secondary)
                    FullWidthSegments(values:s.fa ? Array(EnhancementProfile.allCases.reversed()):EnhancementProfile.allCases,selection:$s.enhancement.profile,label:{s.enhancementProfileName($0)},font:uiFont(12,.medium),accessibilityTitle:t("شدت نویزگیری","Noise reduction strength"))
                        .disabled(!s.enhancement.denoise)
                }.frame(maxWidth:.infinity,alignment:.leading)
                VStack(alignment:.leading,spacing:0){
                    Button{withAnimation(.easeInOut(duration:0.15)){enhancementExpanded.toggle()}}label:{
                        HStack(spacing:8){
                            Image(systemName:"slider.horizontal.3")
                            Text(t("تنظیمات تکمیلی","More settings"))
                            Spacer(minLength:0)
                            Image(systemName:enhancementExpanded ? "chevron.up":"chevron.down").font(.system(size:10,weight:.semibold))
                        }.font(uiFont(12,.medium)).foregroundStyle(accent).padding(10)
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityValue(enhancementExpanded ? t("باز","Expanded"):t("بسته","Collapsed"))
                    if enhancementExpanded{
                        Divider().padding(.horizontal,10)
                        VStack(alignment:.leading,spacing:1){
                            enhancementOption(t("کاهش نویز","Reduce noise"),$s.enhancement.denoise)
                            enhancementOption(t("وضوح گفتار","Speech clarity"),$s.enhancement.clarity)
                            enhancementOption(t("تنظیم بلندی صدا","Normalize volume"),$s.enhancement.normalize)
                            enhancementOption(t("حذف کلیک و ضربه کوتاه","Remove clicks"),$s.enhancement.declick)
                        }.padding(.horizontal,10).padding(.vertical,6)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                    .background(surface,in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(outline))
                if !s.enhancement.valid{Text(t("حداقل یک گزینه انتخاب کنید.","Select at least one option.")).font(uiFont(11)).foregroundStyle(.orange)}
                Button{s.openEnhancementPreview()}label:{
                    Label(t("مقایسه نمونه صدا","Compare sample"),systemImage:"waveform.badge.magnifyingglass")
                        .font(uiFont(12,.semibold)).foregroundStyle(accent)
                        .frame(maxWidth:.infinity).padding(.vertical,10)
                        .background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
                        .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(accent.opacity(0.30)))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!s.canPreviewEnhancement).opacity(s.canPreviewEnhancement ? 1:0.45)
                if !s.selectedReady{Text(t("ابتدا مدل را در کتابخانه آماده کنید.","Prepare the model in the library first.")).font(uiFont(11)).foregroundStyle(.secondary)}
                Label(t("پردازش محلی · بهبود دقت تضمین‌شده نیست.","On-device · accuracy may vary."),systemImage:"lock.shield")
                    .font(uiFont(10)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(raised,in:RoundedRectangle(cornerRadius:11)).overlay(RoundedRectangle(cornerRadius:11).strokeBorder(outline))
            .disabled(s.enhancementLocked)
    }
    var enhancementStageView:some View{
        VStack(alignment:.leading,spacing:4){
            HStack{
                Label(t("بهبود صدا","Audio enhancement"),systemImage:"waveform.path").font(uiFont(11,.medium))
                Spacer()
                Text(localizedDigits(String(Int(s.enhancementFraction*100)))+"%").font(uiFont(11)).monospacedDigit()
            }.foregroundStyle(accent)
            ProgressView(value:s.enhancementFraction).tint(accent)
        }
    }
    func profileName(_ value:ProcessingProfile)->String{
        switch value{
        case .light:return t("کم‌فشار","Gentle")
        case .balanced:return t("متعادل","Balanced")
        case .fast:return t("سریع","Fast")
        }
    }
    var processingPowerPanel:some View{
        let storage=s.selectedModelStorage
        return VStack(alignment:.leading,spacing:12){
            VStack(alignment:.leading,spacing:8){
                Label(t("توان پردازش","Processing power"),systemImage:"gauge.with.dots.needle.67percent").font(uiFont(13,.semibold))
                FullWidthSegments(values:s.fa ? Array(ProcessingProfile.allCases.reversed()):ProcessingProfile.allCases,
                    selection:Binding(get:{s.processingProfile},set:{s.setProcessingProfile($0)}),
                    label:{profileName($0)},font:uiFont(12,.medium),accessibilityTitle:t("توان پردازش","Processing power"))
                let description=s.processingProfile == .light ? t("فشار کمتر روی CPU؛ مناسب کار همزمان با برنامه‌های دیگر.","Less CPU pressure; suited to working in other apps."):s.processingProfile == .balanced ? t("تعادل سرعت و مصرف منابع؛ پیشنهاد برای استفاده روزمره.","A balance of speed and resource use; recommended for everyday work."):t("اولویت با سرعت پردازش؛ مصرف منابع ممکن است بیشتر شود.","Prioritize processing speed; resource use may increase.")
                Text(description).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if s.busy,let active=s.appliedProcessingProfile,active != s.processingProfile{
                    Label(t("تغییر توان از قطعه بعدی","Applies from the next chunk"),systemImage:"clock").font(uiFont(11)).foregroundStyle(accent)
                }
                if s.heavyModelRisk{
                    Label(t("این مدل نسبت به حافظه دستگاه سنگین است. اگر سیستم کند شد، حالت کم‌فشار را امتحان کنید.","This model is large relative to available device memory. If the system feels slow, try Gentle."),systemImage:"info.circle").font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:8){
                Toggle(isOn:Binding(get:{storage.cacheApplicable && s.fastModelCache},set:{s.fastModelCache=$0})){
                    Text(t("شتاب‌دهی بارگذاری مدل","Model loading acceleration")).font(uiFont(12,.medium)).fixedSize(horizontal:false,vertical:true)
                }.toggleStyle(.switch).disabled(!storage.cacheApplicable || s.busy || s.autoStarting || s.cacheClearing || s.previewActive)
                switch storage{
                case .internalStorage:
                    Label(t("مدل روی حافظه داخلی است","Model is on internal storage"),systemImage:"internaldrive").font(uiFont(11,.medium)).foregroundStyle(accent)
                    Text(t("مدل مستقیما از محل فعلی بارگذاری می‌شود؛ نیازی به ساخت نسخه تکراری روی حافظه داخلی نیست. بهینه‌سازی شروع پردازش همچنان فعال است.","The model loads directly from its current location, without a duplicate on internal storage. Other startup optimizations remain active.")).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                case .externalStorage:
                    Label(t("مدل روی حافظه خارجی است","Model is on external storage"),systemImage:"externaldrive").font(uiFont(11,.medium)).foregroundStyle(accent)
                    Text(t("در صورت فعال بودن، یک نسخه تاییدشده از مدل موقتا روی حافظه داخلی نگه داشته می‌شود تا بارگذاری‌های بعدی سریع‌تر شوند.","When enabled, one verified model is temporarily cached on internal storage to speed up subsequent loads.")).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                case .unknown:
                    Text(t("اگر مدل روی حافظه خارجی یا کندتر باشد، برنامه می‌تواند یک نسخه تاییدشده از آن را موقتا روی حافظه داخلی نگه دارد. محل مدل هنگام آماده بودن آن بررسی می‌شود.","For models on external or slower storage, the app can cache a verified copy on internal storage. The location is checked when the model is ready.")).font(uiFont(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if storage.cacheApplicable{
                    Text(t("اختیاری · فایل اصلی بدون تغییر می‌ماند؛ حداقل ۱۰ گیبی‌بایت فضای آزاد برای سیستم حفظ می‌شود.","Optional · The original stays unchanged; at least 10 GiB of free space is reserved for the system.")).font(uiFont(10)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if s.cachedModelBytes>0 || s.cacheClearing{
                    HStack{
                        Text(t("فضای کش: ","Cache used: ")+prettyBytes(s.cachedModelBytes)).font(uiFont(11)).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                        Button(t("پاک کردن کش","Clear cache")){s.clearModelCache()}.buttonStyle(.borderless).font(uiFont(11))
                            .disabled(s.busy || s.autoStarting || s.cacheClearing || s.previewActive)
                    }
                }
                if s.cacheBypassed && s.busy{Text(t("کش در دسترس نبود؛ پردازش با مدل اصلی ادامه یافت.","Cache unavailable; using the original model.")).font(uiFont(11)).foregroundStyle(.orange)}
            }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(raised,in:RoundedRectangle(cornerRadius:11))
        .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(outline))
        .accessibilityIdentifier("processing-power-panel")
    }
    var inspector:some View{
        VStack(spacing:14){
            HStack{
                Text(t("تنظیمات پردازش","Transcription settings")).font(uiFont(16,.semibold))
                Spacer()
                Image(systemName:"slider.horizontal.3").foregroundStyle(.secondary)
            }
            ScrollViewReader{scroll in
            ScrollView{
                VStack(alignment:.leading,spacing:12){
                    importSection
                    speechChoice()
                    modelChoice()
                    Label(s.selectedReady ? t("مدل آماده پردازش است","Model ready"):s.modelAvailability(s.model),systemImage:s.selectedReady ? "checkmark.circle.fill":"arrow.down.circle")
                        .font(uiFont(11)).foregroundStyle(s.selectedReady ? Color.green:Color.orange)
                    Button{s.page = .models}label:{Label(t("مدیریت مدل‌ها","Manage models"),systemImage:"arrow.up.right")}.buttonStyle(.plain).foregroundStyle(accent).font(uiFont(12))
                    processingPowerPanel
                    enhancementPanel.id("enhancement-settings")
                    expandableCard(t("خروجی","Output"),"doc.text","TXT · SRT · LOG",expanded:$outputExpanded){
                        if !s.completed.isEmpty{
                            inspectorAction(t("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)"),"doc.text",enabled:!s.dialogOpen){s.exportEdited(false)}
                            inspectorAction(t("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)"),"captions.bubble",enabled:!s.dialogOpen){s.exportEdited(true)}
                            if !s.existingEditedExports.isEmpty{
                                ForEach(s.existingEditedExports,id:\.self){url in
                                    Text(url.path).font(.system(size:10)).foregroundStyle(.secondary).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                                }
                                inspectorAction(t("نمایش خروجی‌ها در Finder","Show exports in Finder"),"folder"){s.revealEditedExports()}
                            }
                        }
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
                            Text(s.jobEnhancement.enabled ? t("ادامه با بهبود صدا · ","Resume with enhancement · ")+s.jobEnhancement.engineDisplayName+" · "+s.enhancementProfileName(s.jobEnhancement.profile):t("ادامه با صدای اصلی","Resume with original audio")).font(uiFont(11)).foregroundStyle(.secondary)
                            if s.enhancement != s.jobEnhancement{Text(t("تنظیمات جدید فقط برای شروع جدید هستند.","New settings apply only to a new run.")).font(uiFont(11)).foregroundStyle(.orange)}
                        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(raised,in:RoundedRectangle(cornerRadius:10))
                    }
                    if !s.dependenciesReady || !s.volumeReady{
                        Label(t("موتور داخلی برنامه یا پوشه مدل در دسترس نیست.","Bundled runtime or model folder unavailable."),systemImage:"exclamationmark.triangle").font(uiFont(11)).foregroundStyle(.orange)
                        Link(t("راهنمای نصب","Installation guide"),destination:Studio.repository)
                    }
                    if s.autoStarting{Button(t("نمایش دانلود","Show download")){s.page = .models}}
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            .onChange(of:s.enhancement.enabled){_,enabled in
                if s.captureMode && enabled && CommandLine.arguments.contains("--test-enhancement-preview"){
                    DispatchQueue.main.async{scroll.scrollTo("enhancement-settings",anchor:.top)}
                }
            }
            }
            primaryAction.accessibilityIdentifier("inspector-primary-action")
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
    var compactMonitorWidget:some View{
        Button{s.page = .monitor}label:{
            HStack(spacing:6){
                Image(systemName:"chart.line.uptrend.xyaxis").foregroundStyle(accent)
                Text(percent(monitor.current.appCPU.map{$0/Double(monitor.cores)})).font(uiFont(11,.medium)).monospacedDigit()
                Spacer(minLength:0)
                Text(memoryLabel(monitor.current.appRAM)).font(uiFont(10,.medium)).lineLimit(1).minimumScaleFactor(0.65)
                Image(systemName:"chevron.forward").font(.system(size:9)).foregroundStyle(.secondary)
            }.padding(9).background(raised,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(outline))
        }.buttonStyle(.plain).help(t("مانیتورینگ سخت‌افزاری برنامه","App hardware monitoring"))
            .accessibilityLabel(t("مانیتورینگ سخت‌افزاری برنامه","App hardware monitoring"))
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
            }.frame(maxWidth:.infinity,alignment:.leading).padding(pageInset)
        }.background(base)
    }

    var management:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:22){
                pageHeader(t("کتابخانه مدل‌ها","Model library"),t("مدل را انتخاب کنید؛ دریافت، آماده‌سازی و بررسی صحت به‌صورت خودکار انجام می‌شوند.","Choose a model. Download, preparation and integrity checks are automatic."),"cpu")
                HStack(spacing:12){
                    Label(t("مدل‌های آماده: ","Installed: ")+localizedDigits(String(s.modelReady.filter{$0}.count))+" / "+localizedDigits(String(s.catalog.count)),systemImage:"checkmark.circle")
                    Spacer()
                    Text(t("پردازش محلی با Metal","Local Metal inference")).foregroundStyle(.secondary)
                }.font(uiFont(12)).foregroundStyle(scheme == .dark ? Color.white:Color.primary).padding(12).background(scheme == .dark ? Color(white:0.16):Color(white:0.94),in:RoundedRectangle(cornerRadius:10))
                modelFoldersPanel
                groupTitle(t("مدل‌های عمومی","General models"),"globe")
                ForEach(s.catalog.indices.filter{s.catalog[$0].group=="general"},id:\.self){i in modelRow(i)}
                if s.catalog.contains(where:{$0.group=="persian"}){
                    groupTitle(t("مدل‌های فارسی آزمایشی","Experimental Persian models"),"character.bubble")
                    ForEach(s.catalog.indices.filter{s.catalog[$0].group=="persian"},id:\.self){i in modelRow(i)}
                }
                if !s.downloadState.isEmpty{Text(s.downloadTitle).font(uiFont(13,.medium)).foregroundStyle(s.downloadState=="ERROR" ? Color.red:Color.secondary)}
                if s.downloadState=="ERROR"{Button{s.notify(.error,.download,t("دریافت مدل ناموفق بود","Model download failed"),s.downloadError)}label:{Label(t("مشاهده جزئیات خطا","View error details"),systemImage:"exclamationmark.circle")}.buttonStyle(.borderless).font(uiFont(12,.medium)).foregroundStyle(.red)}
            }.frame(maxWidth:.infinity,alignment:.leading).padding(pageInset)
        }.background(base)
    }
    var modelFoldersPanel:some View{
        Panel{
            VStack(alignment:.leading,spacing:12){
                groupTitle(t("پوشه‌های مدل‌ها","Model folders"),"externaldrive")
                Text(t("چند پوشه را همزمان ثبت کنید. برنامه فایل‌ها را در هر پوشه و زیرپوشه‌های مستقیم آن پیدا می‌کند. حذف یا جایگزینی فقط ارجاع کتابخانه را تغییر می‌دهد.","Register multiple folders. The app searches each folder and its direct subfolders. Removing or replacing folders changes references only.")).font(uiFont(12)).foregroundStyle(.secondary)
                ForEach(s.modelDirectories,id:\.self){path in
                    HStack(alignment:.center,spacing:10){
                        Image(systemName:ModelPaths.exists(path) ? "folder.fill":"exclamationmark.triangle").foregroundStyle(ModelPaths.exists(path) ? Color.secondary:Color.orange)
                        VStack(alignment:.leading,spacing:3){
                            Text(URL(fileURLWithPath:path).lastPathComponent).font(uiFont(13,.medium))
                            Text(s.captureMode ? "~/Models/"+URL(fileURLWithPath:path).lastPathComponent:path).font(.system(size:10)).foregroundStyle(.secondary).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                            if s.modelDirectory.path==path{Text(t("مسیر پیش‌فرض دانلود","Default download folder")).font(uiFont(11)).foregroundStyle(accent)}
                            else if !ModelPaths.exists(path){Text(t("در دسترس نیست","Unavailable")).font(uiFont(11)).foregroundStyle(.orange)}
                        }
                        Spacer()
                        if s.modelDirectory.path != path{Button(t("مسیر دانلود","Download here")){s.setDownloadFolder(path)}.disabled(s.modelFoldersLocked || !ModelPaths.exists(path))}
                        Button{NSWorkspace.shared.open(URL(fileURLWithPath:path,isDirectory:true))}label:{Image(systemName:"arrow.up.right.square")}.help(t("باز کردن پوشه","Open folder")).disabled(!ModelPaths.exists(path))
                        Button{s.removeModelFolder(path)}label:{Image(systemName:"minus.circle")}.help(t("حذف از کتابخانه، بدون حذف فایل","Remove reference, keep files")).disabled(s.modelFoldersLocked || s.modelDirectories.count<=1)
                    }.buttonStyle(.bordered)
                    Divider()
                }
                HStack{
                    Button{ s.pickModels() }label:{Label(t("افزودن پوشه","Add folder"),systemImage:"plus")}
                        .buttonStyle(.borderedProminent).disabled(s.modelFoldersLocked)
                    Button(t("جایگزینی همه پوشه‌ها","Replace all folders")){s.pickModels(replace:true)}.buttonStyle(.bordered).disabled(s.modelFoldersLocked)
                    Spacer()
                    Button{ s.refresh() }label:{Label(t("بررسی مجدد","Refresh"),systemImage:"arrow.clockwise")}.buttonStyle(.bordered)
                }
            }
        }
    }
    func modelRow(_ i:Int)->some View{
        let headlines=[t("سبک و سریع","Lightweight"),t("تعادل سرعت و دقت","Balanced"),t("بیشترین دقت","Highest accuracy")]
        let descriptions=[t("برای فایل‌های کوتاه و دستگاه‌های با حافظه محدود.","For short files and memory-constrained Macs."),t("پیشنهاد برای استفاده روزمره و جلسات طولانی.","Recommended for everyday use and longer recordings."),t("مدل کامل بدون فشرده‌سازی Q5؛ نیازمند حافظه بیشتر.","Full model without Q5 quantization; requires more memory.")]
        return Panel{
            VStack(alignment:.leading,spacing:14){
                HStack(alignment:.top,spacing:12){
                    Image(systemName:i<3 ? ["bolt.fill","gauge.with.dots.needle.67percent","waveform.path.ecg"][i]:"waveform").font(.system(size:22,weight:.medium)).foregroundStyle(accent).frame(width:46,height:46).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:11))
                    VStack(alignment:.leading,spacing:5){
                        HStack(spacing:7){
                            Text(s.names[i]).font(.system(size:17,weight:.semibold))
                            if i==1 || s.ids[i]=="persian-v4-q5"{Text(s.ids[i]=="persian-v4-q5" ? t("پیشنهادی برای آزمایش فارسی","Try first for Persian"):t("پیشنهادی","Recommended")).font(uiFont(11,.medium)).foregroundStyle(accent)}
                        }
                        Text((i<3 ? headlines[i]:t("مدل تخصصی فارسی · آزمایشی","Experimental Persian model"))+" · "+prettyBytes(s.sizes[i])).font(uiFont(12,.medium)).foregroundStyle(.secondary)
                        Text(i<3 ? descriptions[i]:s.catalog[i].source+" · "+s.catalog[i].license).font(uiFont(12)).foregroundStyle(.secondary)
                        if let location=s.modelLocations[i]{Text(s.captureMode ? "~/Models/"+location.lastPathComponent:location.path).font(.system(size:10)).foregroundStyle(.secondary).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)}
                    }
                    Spacer(minLength:0)
                    if s.modelReady[i]{Label(t("آماده","Installed"),systemImage:"checkmark.circle.fill").font(uiFont(12)).foregroundStyle(.green)}
                }
                if !s.modelReady[i]{
                    if s.catalog[i].downloadURL==nil,s.catalog[i].preparation != nil{
                        Text(t("دریافت اولیه حداکثر ","First download up to ")+prettyBytes(s.catalog[i].downloadSize)+t("؛ فایل‌های موجود دوباره دریافت نمی‌شوند. آماده‌سازی خودکار است.","; existing files are reused. Setup is automatic.")).font(uiFont(11)).foregroundStyle(.secondary)
                    }
                    if s.downloading==i && s.preparingModel{
                        if let progress=s.preparationFraction,s.downloadState=="PREPARING"{ProgressView(value:progress)}
                        else{ProgressView().controlSize(.small)}
                        Text(s.downloadTitle).font(uiFont(12)).foregroundStyle(.secondary)
                    }else if s.partialBytes[i]>0 || s.downloading==i{
                        let total=s.downloading==i ? max(1,s.transferTotal):s.catalog[i].downloadSize
                        let got=min(total,s.downloading==i ? s.transferReceived:s.partialBytes[i])
                        ProgressView(value:Double(got),total:Double(total))
                        HStack{
                            Text(prettyBytes(got)+" / "+prettyBytes(total));Spacer()
                            Text(localizedDigits(String(format:"%.1f%%",100*Double(got)/Double(total))))
                        }.font(uiFont(12)).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing:10){
                    if s.modelReady[i]{
                        Button{s.model=i}label:{Label(s.model==i ? t("مدل انتخاب‌شده","Selected model"):t("استفاده از مدل","Use model"),systemImage:s.model==i ? "checkmark":"arrow.right.circle")}
                            .buttonStyle(.bordered).disabled(s.busy || s.autoStarting || s.downloadBusy || s.model==i)
                    }else if s.externalPartial[i]{
                        Label(t("دانلود توسط ابزار دیگر؛ فایل ناقص محفوظ است","External download; partial file preserved"),systemImage:"arrow.down.circle").font(uiFont(12)).foregroundStyle(.secondary)
                    }else if s.downloading==i{
                        Button(t("توقف موقت","Pause")){s.pauseDownload()}.disabled(s.downloadState=="PAUSING").buttonStyle(.bordered)
                        Text(s.downloadTitle).font(uiFont(12)).foregroundStyle(.secondary)
                    }else if !s.catalog[i].obtainable{
                        Text(t("مدل در دسترس نیست","Model unavailable")).font(uiFont(11)).foregroundStyle(.secondary)
                    }else{
                        Button{s.model=i;s.beginDownload(i)}label:{Label(s.partialBytes[i]>0 ? t("ادامه دریافت","Resume setup"):s.catalog[i].downloadURL==nil ? t("دریافت مدل","Get model"):t("دانلود مدل","Download model"),systemImage:"arrow.down.circle")}
                            .buttonStyle(.borderedProminent).disabled(s.busy || s.downloadBusy || !Studio.runtimeReady || !s.canDownload(i))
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
                        groupTitle(t("پخش و ویرایش","Playback & editing"),"play.circle")
                        Toggle(t("مکث با کلیک داخل متن","Pause on editor click"),isOn:$s.pauseOnEditorClick).toggleStyle(.switch)
                        Toggle(t("ادامه خودکار پس از کلیک بیرون متن","Resume on outside click"),isOn:$s.autoResumeEditor).toggleStyle(.switch).disabled(!s.pauseOnEditorClick)
                        rewindDurationControl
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
                        Button{ s.page = .models }label:{Label(t("مدیریت پوشه‌های مدل‌ها","Manage model folders"),systemImage:"folder")}.buttonStyle(.bordered)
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
            }.frame(maxWidth:.infinity,alignment:.leading).padding(pageInset)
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
                        Text(t("موتورهای whisper.cpp و DeepFilterNet با مجوز MIT و فونت وزیرمتن با مجوز OFL منتشر شده‌اند. برنامه از طریق GitHub به صورت عمومی در دسترس است. فایل نصب هنوز تایید Notarization اپل ندارد.","whisper.cpp and DeepFilterNet are MIT-licensed; Vazirmatn is OFL-licensed. The app is publicly available on GitHub. The installer is not yet notarized by Apple.")).font(uiFont(12)).foregroundStyle(.secondary)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(pageInset)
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
    private var playbackKeyMonitor:Any?
    deinit{if let monitor=playbackKeyMonitor{NSEvent.removeMonitor(monitor)}}
    @objc func focusTranscriptSearch(){
        func find(_ v:NSView)->TranscriptSearchField?{
            if let f=v as? TranscriptSearchField,f.isEnabled{return f}
            for child in v.subviews{if let f=find(child){return f}}
            return nil
        }
        if let root=window.contentView,let field=find(root){window.makeFirstResponder(field);field.selectText(nil)}
    }
    @objc func checkForUpdates(){studio.page = .settings;studio.checkUpdates(manual:true)}
    var brandAccessory:NSTitlebarAccessoryViewController?
    @objc func toggleInspector(){studio.inspectorVisible.toggle()}
    @objc func showMonitoring(){studio.page = .monitor}
    @objc func openMedia(){studio.pickAudio()}
    @objc func openProject(){studio.openProject()}
    @objc func saveProject(){studio.saveProjectManually()}
    @objc func saveProjectAs(){studio.saveProjectManually(saveAs:true)}
    @objc func exportTXT(){studio.exportEdited(false)}
    @objc func exportSRT(){studio.exportEdited(true)}
    @objc func exportTXTAs(){studio.exportEdited(false,saveAs:true)}
    @objc func exportSRTAs(){studio.exportEdited(true,saveAs:true)}
    @objc func revealExports(){studio.revealEditedExports()}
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
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle:studio.tr("ذخیره متن یکپارچه (TXT)","Save clean text (TXT)"),action:#selector(exportTXT),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("ذخیره زیرنویس ویرایش‌شده (SRT)","Save edited subtitles (SRT)"),action:#selector(exportSRT),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("ذخیره متن با نام دیگر…","Save text as…"),action:#selector(exportTXTAs),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("ذخیره زیرنویس با نام دیگر…","Save subtitles as…"),action:#selector(exportSRTAs),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("نمایش خروجی‌ها در Finder","Show exports in Finder"),action:#selector(revealExports),keyEquivalent:"").target=self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle:studio.tr("شروع تبدیل از ابتدا","Transcribe from beginning"),action:#selector(restartTranscript),keyEquivalent:"").target=self
        fileMenu.addItem(withTitle:studio.tr("بستن پنجره","Close Window"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w");fileItem.submenu=fileMenu
        let editItem=NSMenuItem(title:studio.tr("ویرایش","Edit"),action:nil,keyEquivalent:"");main.addItem(editItem);let editMenu=NSMenu(title:studio.tr("ویرایش","Edit"))
        editMenu.addItem(withTitle:studio.tr("بازگردانی ویرایش","Undo edit"),action:#selector(SegmentNativeTextView.undoTranscriptEdit(_:)),keyEquivalent:"z")
        let redo=editMenu.addItem(withTitle:studio.tr("انجام دوباره ویرایش","Redo edit"),action:#selector(SegmentNativeTextView.redoTranscriptEdit(_:)),keyEquivalent:"Z")
        redo.keyEquivalentModifierMask=[.command,.shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle:studio.tr("جستجو در متن","Find in transcript"),action:#selector(focusTranscriptSearch),keyEquivalent:"f").target=self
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
        window.title="Whisper Local "+Studio.appVersion;window.minSize=NSSize(width:800,height:620)
        window.isReleasedWhenClosed=false;window.delegate=self
        let host=StudioHostingView(rootView:StudioView(s:studio))
        window.contentView=host
        window.initialFirstResponder=host
        window.makeFirstResponder(host)
        window.toolbar=nil;installMenu();installBrand()
        playbackKeyMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
            guard let self=self,event.window===self.window,self.window.attachedSheet==nil,
                  !self.studio.captureMode else{return event}
            let responder=self.window.firstResponder
            let editing=responder is NSTextView || responder is NSTextField
            if let text=responder as? NSTextView,text.hasMarkedText(){return event}
            // Plain shortcuts are restricted to the workspace itself, not
            // buttons, sliders or other interactive controls.
            if !event.modifierFlags.contains(.option),responder !== host{return event}
            if editing && !(responder is SegmentNativeTextView){return event}
            return self.studio.handlePlaybackShortcut(event,textEditing:editing) ? nil:event
        }
        toolbarObserver=studio.$fa.dropFirst().sink{[weak self] _ in DispatchQueue.main.async{self?.installMenu();self?.installBrand()}}
        window.center()
        if studio.captureMode && (CommandLine.arguments.contains("--test-contextual-navigation-ui") || CommandLine.arguments.contains("--test-continuous-reader") || CommandLine.arguments.contains("--test-review-progress-ui") || CommandLine.arguments.contains("--test-focus-workspace-ui") || CommandLine.arguments.contains("--test-editor-click-pause") || CommandLine.arguments.contains("--test-smart-review-ui") || CommandLine.arguments.contains("--test-dictionary-ui") || CommandLine.arguments.contains("--test-dictionary-grid-ui") || CommandLine.arguments.contains("--test-editor-history-ui") || CommandLine.arguments.contains("--test-editor-miniplayer-ui") || CommandLine.arguments.contains("--test-project-workspace-ui") || CommandLine.arguments.contains("--test-next-edit-ui") || CommandLine.arguments.contains("--test-word-timing-ui") || CommandLine.arguments.contains("--test-adaptive-v2-ui") || CommandLine.arguments.contains("--test-shared-player-ui") || CommandLine.arguments.contains("--test-loop-toggle") || CommandLine.arguments.contains("--test-notices-integration") || CommandLine.arguments.contains("--test-zero-length-player-ui")){
            window.orderBack(nil);window.contentView?.layoutSubtreeIfNeeded()
        }else{window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true);window.makeFirstResponder(host)}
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
            if CommandLine.arguments.contains("--test-enhancement-preview"){
                testEnhancementPreview(folder);return
            }
            if CommandLine.arguments.contains("--test-search-rtl"){
                testSearchRTL(folder);return
            }
            if CommandLine.arguments.contains("--test-review-toolbar-ui"){
                testReviewToolbar(folder);return
            }
            if CommandLine.arguments.contains("--test-model-setup-ui"){
                testModelSetup(folder);return
            }
            if CommandLine.arguments.contains("--test-lab-folders-ui"){
                testLabFolders(folder);return
            }
            if CommandLine.arguments.contains("--test-start-focus"){
                testStartupFocus(folder);return
            }
            if CommandLine.arguments.contains("--test-notices-integration"){
                testNotices(folder);return
            }
            if CommandLine.arguments.contains("--test-loop-toggle"){testLoopToggle(folder);return}
            if CommandLine.arguments.contains("--test-rtl-editor"){
                testRTLEditor(folder);return
            }
            if CommandLine.arguments.contains("--test-project-load"){
                testProjectLoad(folder);return
            }
            if CommandLine.arguments.contains("--test-workflow-integration"){
                testWorkflow(folder);return
            }
            if CommandLine.arguments.contains("--test-adaptive-v2-ui"){testAdaptiveV2UI(folder);return}
            if CommandLine.arguments.contains("--test-word-timing-ui"){testWordTimingUI(folder);return}
            if CommandLine.arguments.contains("--test-next-edit-ui"){testNextEditUI(folder);return}
            if CommandLine.arguments.contains("--test-project-workspace-ui"){testProjectWorkspaceUI(folder);return}
            if CommandLine.arguments.contains("--test-zero-length-player-ui"){testZeroLengthPlayerUI(folder);return}
            if CommandLine.arguments.contains("--test-shared-player-ui"){testSharedPlayerUI(folder);return}
            if CommandLine.arguments.contains("--test-editor-miniplayer-ui"){testEditorMiniplayerUI(folder);return}
            if CommandLine.arguments.contains("--test-editor-history-ui"){testEditorHistoryUI(folder);return}
            if CommandLine.arguments.contains("--test-dictionary-grid-ui"){testDictionaryGridUI(folder);return}
            if CommandLine.arguments.contains("--test-dictionary-ui"){testDictionaryUI(folder);return}
            if CommandLine.arguments.contains("--test-smart-review-ui"){testSmartReview(folder);return}
            if CommandLine.arguments.contains("--test-editor-click-pause"){testEditorClickPause(folder);return}
            if CommandLine.arguments.contains("--test-stability-ui"){testStabilityUI(folder);return}
            if CommandLine.arguments.contains("--test-focus-workspace-ui"){testFocusWorkspace(folder);return}
            if CommandLine.arguments.contains("--test-review-progress-ui"){testReviewProgressUI(folder);return}
            if CommandLine.arguments.contains("--test-contextual-navigation-ui"){testContextualNavigation(folder);return}
            if CommandLine.arguments.contains("--test-continuous-reader"){testContinuousReader(folder);return}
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
                    if CommandLine.arguments.contains("--test-enhanced-resume"){studio.enhancement.enabled=true}
                    studio.run();testResume(folder,phase:0,remaining:180,old:nil,first:[],editedID:nil)
                }else{studio.run();waitToCapture(folder,remaining:90)}
            }else{
                waitToCapture(folder,remaining:0)
            }
        }
    }
    func testModelSetup(_ folder:URL){
        let args=CommandLine.arguments
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("model-setup-ui.txt"),atomically:true,encoding:.utf8);NSApp.terminate(nil)}
        guard let i=args.firstIndex(of:"--test-model-setup-ui"),args.count>i+2,
              let model=studio.ids.firstIndex(of:"taraneh-wbase-fp16") else{report("FAIL fixture");return}
        let source=URL(fileURLWithPath:args[i+1],isDirectory:true)
        let media=URL(fileURLWithPath:args[i+2])
        let target=folder.appendingPathComponent("models",isDirectory:true)
        try? FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
        studio.replaceModelFolders(target,confirmed:true)
        studio.addModelFolder(source)
        studio.destination=folder.appendingPathComponent("outputs",isDirectory:true)
        studio.model=model;studio.speechLanguage="en";studio.setAudio(media)
        guard !studio.selectedReady,studio.canDownload(model),studio.catalog[model].preparation != nil else{report("FAIL setup eligibility");return}
        studio.page = .models
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
            self.capture(folder.appendingPathComponent("before-setup-fa.png"))
            self.studio.page = .transcript
            guard self.studio.requestStart(),self.studio.autoStarting else{report("FAIL one-click request");return}
            self.watchModelSetup(folder,remaining:180,seen:false)
        }
    }
    func watchModelSetup(_ folder:URL,remaining:Int,seen:Bool){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("model-setup-ui.txt"),atomically:true,encoding:.utf8);NSApp.terminate(nil)}
        let active=seen || studio.autoStarting || studio.downloadBusy
        if studio.downloadState=="ERROR" || studio.state == .failed{
            report("FAIL "+studio.downloadError+" "+studio.error);return
        }
        if studio.state == .done && studio.selectedReady && !studio.completed.isEmpty && studio.projectURL != nil{
            capture(folder.appendingPathComponent("after-setup-fa.png"))
            report("PASS: missing model prepared by app, SHA-256 verified, automatically transcribed and saved; no manual dependencies");return
        }
        if remaining<=0{if studio.downloadBusy{studio.pauseDownload()};if studio.busy{studio.stop()};report("FAIL timeout");return}
        if studio.autoStarting && !FileManager.default.fileExists(atPath:folder.appendingPathComponent("during-setup-fa.png").path){
            capture(folder.appendingPathComponent("during-setup-fa.png"))
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){self.watchModelSetup(folder,remaining:remaining-1,seen:active)}
    }
    func testLabFolders(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("lab-folders-test.txt"),atomically:true,encoding:.utf8);NSApp.terminate(nil)}
        let original=studio.modelDirectories
        let paths=original.filter(ModelPaths.exists)
        guard paths.count>=2,studio.catalog.count>=9,studio.modelReady.allSatisfy({$0}) else{report("FAIL initial catalog or folders");return}
        let a=URL(fileURLWithPath:paths[0],isDirectory:true)
        let b=URL(fileURLWithPath:paths[1],isDirectory:true)
        studio.replaceModelFolders(a,confirmed:false)
        guard studio.modelDirectories==original else{report("FAIL canceled replace");return}
        studio.replaceModelFolders(a,confirmed:true)
        guard studio.modelDirectories.count==1,studio.modelReady.filter({$0}).count<studio.catalog.count else{report("FAIL explicit replace");return}
        studio.addModelFolder(b)
        for path in paths.dropFirst(2){studio.addModelFolder(URL(fileURLWithPath:path,isDirectory:true))}
        guard studio.modelReady.allSatisfy({$0}) else{report("FAIL append folders");return}
        let ready=studio.modelReady
        studio.addModelFolder(b)
        guard studio.modelDirectories.count==paths.count,studio.modelReady==ready else{report("FAIL duplicate folder");return}
        studio.setDownloadFolder(b.path)
        guard studio.modelDirectory.path==b.path,studio.modelReady==ready else{report("FAIL independent default folder");return}
        studio.removeModelFolder(b.path)
        guard !studio.modelDirectories.contains(b.path),ModelPaths.exists(b.path) else{report("FAIL remove reference");return}
        studio.addModelFolder(b)
        guard studio.modelReady.allSatisfy({$0}) else{report("FAIL re-add");return}
        studio.setDownloadFolder(a.path)
        studio.page = .models
        DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
            self.capture(folder.appendingPathComponent("lab-models-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
                self.capture(folder.appendingPathComponent("lab-models-en.png"))
                report("PASS: nine registered models, cancel/replace/add/deduplicate/default/remove/re-add; original files retained")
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
            try? message.write(to:folder.appendingPathComponent("notices-test.txt"),atomically:true,encoding:.utf8);print(message);exit(message.hasPrefix("PASS") ? 0:1)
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
            print(message);exit(message.hasPrefix("PASS") ? 0:1)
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
            let a=LiveSegment(id:"rtl",start:0.2,end:2,text:String(repeating:"فصل یک درباره مبناهای عددی، سیستم دودویی و Verilog HDL است. این عبارت فارسی باید بدون بریدگی در کادر ویرایش نمایش داده شود. ",count:8),language:"fa")
            let b=LiveSegment(id:"ltr",start:2,end:3,text:"This is a test of English editing.",language:"en")
            self.studio.stem=folder.appendingPathComponent("rtl-test")
            self.studio.completed=[a,b];self.studio.jobLanguage="fa";self.studio.playbackCaptionVisible=false
            self.studio.loopWhileEditing=true
            self.studio.editingID=a.id;self.studio.playSegment(a)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                guard let root=self.window.contentView,let editor=find(root),
                      editor.defaultParagraphStyle?.alignment == .right,editor.defaultParagraphStyle?.baseWritingDirection == .rightToLeft,
                      let style=editor.textStorage?.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                      style.alignment == .right,style.baseWritingDirection == .rightToLeft,
                      self.window.firstResponder === editor else{report("FAIL Persian direction/focus");return}
                func fits(_ e:SegmentNativeTextView)->Bool{
                    guard let sc=e.enclosingScrollView as? SegmentEditorScrollView,let tc=e.textContainer,let lm=e.layoutManager else{return false}
                    sc.layoutSubtreeIfNeeded();sc.synchronizeDocument()
                    lm.ensureLayout(for:tc)
                    let used=lm.usedRect(for:tc)
                    let range=lm.glyphRange(for:tc)
                    var lines=0
                    var inside=true
                    lm.enumerateLineFragments(forGlyphRange:range){_,rect,_,_,_ in
                        lines+=1
                        if rect.minX < -0.5 || rect.maxX > tc.containerSize.width+0.5 {inside=false}
                    }
                    let good=abs(e.frame.width-sc.contentView.bounds.width)<1 && abs(tc.containerSize.width-(e.frame.width-2*e.textContainerInset.width))<1 && used.maxX+e.textContainerInset.width<=e.frame.width+0.5 && inside && lines>2
                    print("EDITOR GEOMETRY view=\(e.frame.width) clip=\(sc.contentView.bounds.width) container=\(tc.containerSize.width) glyphMax=\(used.maxX) lines=\(lines) valid=\(good)")
                    return good
                }
                guard fits(editor) else{report("FAIL long Persian glyph clipping");return}
                self.capture(folder.appendingPathComponent("editor-rtl-fa.png"))
                self.window.setContentSize(NSSize(width:800,height:620))
                self.window.contentView?.layoutSubtreeIfNeeded()
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    guard let narrow=find(self.window.contentView!),fits(narrow) else{report("FAIL narrow Persian glyph clipping");return}
                    self.capture(folder.appendingPathComponent("editor-rtl-narrow.png"))
                    self.window.setContentSize(NSSize(width:1380,height:860))
                    self.window.contentView?.layoutSubtreeIfNeeded()
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                    guard let editor=find(self.window.contentView!),fits(editor) else{report("FAIL resized Persian glyph clipping");return}
                editor.insertText(" آزمون",replacementRange:NSRange(location:(editor.string as NSString).length,length:0))
                let edited=editor.string
                guard self.studio.edits[a.id]==edited else{report("FAIL binding");return}
                guard let delegate=editor.delegate,delegate.textView?(editor,doCommandBy:#selector(NSResponder.cancelOperation(_:))) == true,
                      self.studio.editingID==nil,!self.studio.playing,self.studio.activeSegmentID==nil,
                      let project=self.studio.projectURL,
                      let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:project)),
                      saved.edits[a.id]==edited else{report("FAIL Escape/deselect/save");return}
                self.studio.fa=false;self.studio.editingID=b.id;self.studio.playSegment(b)
                DispatchQueue.main.asyncAfter(deadline:.now()+1.3){
                    if let root=self.window.contentView,let e=find(root){
                        print("ENGLISH EDITOR text=\(e.string.prefix(60)) alignment=\(String(describing:e.defaultParagraphStyle?.alignment.rawValue)) direction=\(String(describing:e.defaultParagraphStyle?.baseWritingDirection.rawValue))")
                    }else{print("ENGLISH EDITOR not mounted")}
                    guard let root=self.window.contentView,let english=find(root),english.string==b.text,
                          english.defaultParagraphStyle?.alignment == .left,english.defaultParagraphStyle?.baseWritingDirection == .leftToRight,
                          let style=english.textStorage?.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                          style.alignment == .left,style.baseWritingDirection == .leftToRight else{report("FAIL English direction");return}
                    self.capture(folder.appendingPathComponent("editor-ltr-en.png"))
                    guard self.studio.finishEditing(),!self.studio.playing else{report("FAIL finish");return}
                    report("PASS: long mixed RTL glyph layout at wide/narrow/wide sizes, native RTL/LTR direction, focus, typed edit binding, Escape deselect, saved edit, loop stop")
                }
                    }
                }
            }
        }
    }
    func testEditorClickPause(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("editor-click-pause-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let text=v as? SegmentNativeTextView,text.isEditable{return text}
            for child in v.subviews{if let text=find(child){return text}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.changeVolume(0)
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        let seg=LiveSegment(id:"click-pause",start:0.2,end:4.8,text:"این یک متن فارسی برای آزمایش مکث هنگام اصلاح کلمه و عبارت است. Verilog HDL",language:"fa")
        func waitForMedia(_ attempts:Int){
            guard self.studio.duration>5 else{
                guard attempts>0 else{report("FAIL duration: \(self.studio.duration), media loaded=\(self.studio.audio != nil), player status=\(String(describing:self.studio.player.currentItem?.status.rawValue)), error=\(String(describing:self.studio.player.currentItem?.error))");return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.3){waitForMedia(attempts-1)};return
            }
            self.studio.fa=true;self.studio.jobLanguage="fa";self.studio.completed=[seg];self.studio.editingID=seg.id
            self.studio.pauseOnEditorClick=true;self.studio.loopWhileEditing=true;self.studio.playbackCaptionVisible=false
            self.studio.playSegment(seg)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
                guard let root=self.window.contentView,let editor=find(root),editor.onPointerInteraction != nil,self.studio.playing else{report("FAIL initial play/editor");return}
                let selection=NSRange(location:3,length:5);editor.setSelectedRange(selection)
                let before=self.studio.player.currentTime().seconds
                editor.notifyPointerInteraction()
                let paused=self.studio.playbackTime
                guard !self.studio.playing,self.studio.activeSegmentID==seg.id,abs(paused-before)<0.2,editor.selectedRange()==selection else{report("FAIL pause position/selection");return}
                editor.notifyPointerInteraction()
                guard !self.studio.playing else{report("FAIL repeated click resumed");return}
                self.capture(folder.appendingPathComponent("editor-click-paused.png"))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    guard abs(self.studio.player.currentTime().seconds-paused)<0.15,!self.studio.playing else{report("FAIL playback moved while paused");return}
                    self.studio.playSegment(seg)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                        guard self.studio.playing,self.studio.player.currentTime().seconds>paused+0.15 else{report("FAIL resume from pause");return}
                        self.studio.pauseOnEditorClick=false
                        editor.notifyPointerInteraction()
                        guard self.studio.playing else{report("FAIL disabled preference");return}
                        self.studio.pauseOnEditorClick=true
                        self.studio.playSegment(seg)
                        self.studio.seekSegment(seg,to:1.6,resume:true)
                        editor.notifyPointerInteraction()
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                            guard !self.studio.playing,self.studio.activeSegmentID==seg.id,abs(self.studio.player.currentTime().seconds-1.6)<0.15 else{report("FAIL pending seek resumed");return}
                            self.studio.clearSegmentPlayback();self.studio.seek(2.2);self.studio.togglePlayback()
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                                editor.notifyPointerInteraction()
                                guard !self.studio.playing,self.studio.activeSegmentID==seg.id,self.studio.playbackTime>=2.1 else{report("FAIL global playback pause");return}
                                guard self.studio.editingID==seg.id,self.studio.completed==[seg],self.studio.edits.isEmpty else{report("FAIL data changed");return}
                                report("PASS: native editor pointer callback, exact pause and resume, repeated click, opt-out, in-flight seek, global playback attachment, preserved selection/text")
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){waitForMedia(30)}
    }
    func testAdaptiveV2UI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("adaptive-v2-ui-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        let media=URL(fileURLWithPath:CommandLine.arguments[i+1])
        studio.setAudio(media);studio.changeVolume(0);studio.stem=folder.appendingPathComponent("adaptive-demo")
        let a=LiveSegment(id:"train-a",start:0.5,end:2,text:"مدار منطقی فیلی فلاپ ورودی خروجی",language:"fa")
        let b=LiveSegment(id:"train-b",start:2,end:4,text:"مدار منطقی فیلی فلاپ ورودی خروجی",language:"fa")
        let c=LiveSegment(id:"query",start:4,end:10,text:"امروز مدار منطقی فیلی فلاپپ ورودی خروجی",language:"fa")
        func ready(_ attempts:Int){
            guard self.studio.duration>10 else{if attempts>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){ready(attempts-1)}}else{report("FAIL duration")};return}
            self.studio.fa=true;self.studio.page = .transcript;self.studio.jobLanguage="fa"
            self.studio.completed=[a,b,c];self.studio.processed=10;self.studio.correctionMemory=CorrectionMemory()
            self.studio.correctionLearning=true;self.studio.correctionSuggestionsEnabled=true;self.studio.adaptiveSuggestionsEnabled=true
            self.studio.setCorrectionDomain("مدار منطقی")
            let replacement="مدار منطقی Flip-Flop ورودی خروجی"
            self.studio.edit(a,replacement);self.studio.edit(b,replacement)
            guard self.studio.saveProject(),self.studio.suggestionsForEditor(c).isEmpty else{report("FAIL unreviewed safety");return}
            self.studio.toggleApproval(a);self.studio.toggleApproval(b)
            guard let rule=self.studio.suggestionsForEditor(c).first,rule.source=="فیلی فلاپپ",
                  rule.replacement=="Flip-Flop" else{report("FAIL learned fuzzy suggestion");return}
            self.studio.editingID=c.id;self.studio.applyCorrection(rule,to:c)
            guard self.studio.saveProject(),self.studio.segmentText(c).contains("Flip-Flop"),
                  self.studio.correctionMemory.decisions?.values.first?.outcome=="accepted" else{report("FAIL acceptance");return}
            self.studio.undoEditor()
            guard self.studio.saveProject(),self.studio.segmentText(c)==c.text,
                  self.studio.correctionMemory.decisions?.values.first?.outcome=="reversed",self.studio.suggestionsForEditor(c).isEmpty else{report("FAIL reversal");return}
            self.studio.redoEditor()
            guard self.studio.saveProject(),self.studio.correctionMemory.decisions?.values.first?.outcome=="accepted" else{report("FAIL redo feedback");return}
            guard self.studio.finishEditing(),let path=self.studio.projectURL,
                  let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:path)),
                  saved.correctionDomain=="مدار منطقی",saved.segments==[a,b,c] else{report("FAIL project domain/raw preservation");return}
            self.studio.page = .dictionary
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                self.capture(folder.appendingPathComponent("adaptive-dashboard-fa.png"))
                self.studio.fa=false
                DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                    self.capture(folder.appendingPathComponent("adaptive-dashboard-en.png"))
                    self.window.setContentSize(NSSize(width:800,height:620))
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                        self.capture(folder.appendingPathComponent("adaptive-dashboard-narrow.png"))
                        report("PASS: actual saved edits, review promotion, learned fuzzy candidate, accept/undo/redo feedback, project domain persistence, raw preservation and bilingual dashboard")
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){ready(30)}
    }
    func testWordTimingUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("word-timing-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func scroll(_ v:NSView)->NSScrollView?{
            if let sc=v as? NSScrollView,let doc=sc.documentView,doc.frame.width>sc.contentSize.width+150,sc.contentSize.width>100{return sc}
            for child in v.subviews{if let sc=scroll(child){return sc}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]));studio.changeVolume(0)
        studio.stem=folder.appendingPathComponent("timing-demo")
        var words:[TimedWord]=[]
        for i in 0..<48{
            let start:Double=0.5+Double(i)*0.19
            let end:Double=0.5+Double(i+1)*0.19
            let label="کلمه "+String(i+1)
            words.append(TimedWord(text:label,start:start,end:end))
        }
        let seg=LiveSegment(id:"timing-demo",start:0.5,end:10,text:words.map(\.text).joined(separator:" "),language:"fa",words:words)
        func ready(_ attempts:Int){
            guard self.studio.duration>10 else{if attempts>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){ready(attempts-1)}}else{report("FAIL duration")};return}
            self.studio.fa=true;self.studio.page = .transcript;self.studio.jobLanguage="fa";self.studio.completed=[seg];self.studio.processed=10
            self.studio.inspectorVisible=false;self.studio.reviewToolsVisible=false;self.studio.playbackCaptionVisible=false
            self.studio.showOriginalWordTiming=true;self.studio.editingID=seg.id
            self.studio.seekSegment(seg,to:words[0].start+0.02,resume:false)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
                guard let root=self.window.contentView,let sc=scroll(root) else{report("FAIL no horizontal native scroll");return}
                let first=sc.documentVisibleRect.midX
                self.capture(folder.appendingPathComponent("word-timing-start-fa.png"))
                self.studio.seekSegment(seg,to:words[40].start+0.02,resume:true)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                    guard let root=self.window.contentView,let sc=scroll(root),abs(sc.documentVisibleRect.midX-first)>150,
                          self.studio.playing,let active=WordTimingNavigation.activeIndex(words,at:self.studio.playbackTime),active>=40 else{report("FAIL follow scroll: "+String(describing:scroll(self.window.contentView!)?.documentVisibleRect));return}
                    print("FA scroll center: "+String(Double(first))+" -> "+String(Double(sc.documentVisibleRect.midX)))
                    self.studio.playSegment(seg)
                    self.capture(folder.appendingPathComponent("word-timing-late-fa.png"))
                    self.studio.showOriginalWordTiming=false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                        guard let root=self.window.contentView,scroll(root)==nil else{report("FAIL collapsed scroll still mounted");return}
                        self.capture(folder.appendingPathComponent("word-timing-collapsed-fa.png"))
                        self.studio.fa=false;self.studio.showOriginalWordTiming=true
                        self.studio.seekSegment(seg,to:words[0].start+0.02,resume:false)
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.55){
                            guard let root=self.window.contentView,let sc=scroll(root) else{report("FAIL EN scroll");return}
                            let enFirst=sc.documentVisibleRect.midX
                            self.studio.seekSegment(seg,to:words[40].start+0.02,resume:false)
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.55){
                                guard let root=self.window.contentView,let sc=scroll(root),abs(sc.documentVisibleRect.midX-enFirst)>150,
                                      self.studio.completed.first?.words==words else{report("FAIL EN follow or raw timing mutation");return}
                                print("EN scroll center: "+String(Double(enFirst))+" -> "+String(Double(sc.documentVisibleRect.midX)))
                                self.capture(folder.appendingPathComponent("word-timing-late-en.png"))
                                self.studio.selectTimedWord(seg,index:40)
                                DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                                    func editor(_ v:NSView)->SegmentNativeTextView?{
                                        if let t=v as? SegmentNativeTextView,t.isEditable{return t}
                                        for child in v.subviews{if let t=editor(child){return t}}
                                        return nil
                                    }
                                    guard let root=self.window.contentView,let t=editor(root),
                                          (t.string as NSString).substring(with:t.selectedRange())==words[40].text,
                                          !self.studio.playing else{report("FAIL actual native selection");return}
                                    report("PASS: actual horizontal scroll in RTL/LTR, collapsed view, raw timing preservation, native timed-word selection and paused audio")
                                }
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){ready(30)}
    }
    func testNextEditUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("next-edit-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        let media=URL(fileURLWithPath:CommandLine.arguments[i+1])
        let first=folder.appendingPathComponent("مدار منطقی جلسه اول.whisper.json")
        let second=folder.appendingPathComponent("Unused fixture "+UUID().uuidString+".whisper.json")
        let exported=folder.appendingPathComponent("protected-output.txt")
        let a=LiveSegment(id:"next-a",start:0.5,end:2,text:"جدول درستی",language:"fa")
        let b=LiveSegment(id:"next-b",start:2,end:4,text:"قطعه حذف شده",language:"fa")
        let c=LiveSegment(id:"next-c",start:4,end:10,text:"مدار منطقی و سیستم دودویی",language:"fa")
        let project=TranscriptProject(schema:1,mediaPath:media.path,duration:10.926,start:0,language:"fa",segments:[a,b,c],edits:[:],processed:10,finished:true,excludedIDs:[b.id])
        do{
            let bytes=try JSONEncoder().encode(project);try bytes.write(to:first);try bytes.write(to:second)
            try Data("protected".utf8).write(to:exported)
        }catch{report("FAIL fixture creation");return}
        let fm=FileManager.default
        studio.fa=true;studio.page = .transcript
        studio.rememberProject(first,finished:true,duration:project.duration);studio.rememberProject(second,finished:true,duration:project.duration)
        guard let unused=studio.recentProjects.first(where:{$0.path==RecentProject.canonical(second)}) else{report("FAIL missing index");return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
            self.capture(folder.appendingPathComponent("recent-paths-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                self.capture(folder.appendingPathComponent("recent-paths-en.png"))
                guard !self.studio.removeRecentProject(unused,confirmed:false),fm.fileExists(atPath:second.path) else{report("FAIL cancel changed file");return}
                guard self.studio.removeRecentProject(unused,confirmed:true),!fm.fileExists(atPath:second.path),
                      !self.studio.recentProjects.contains(where:{$0.path==unused.path}),fm.fileExists(atPath:media.path),
                      fm.fileExists(atPath:exported.path),fm.fileExists(atPath:first.path) else{report("FAIL Trash or protected file");return}
                self.studio.fa=true
                guard self.studio.loadProject(first) else{report("FAIL load");return}
                self.studio.changeVolume(0);self.studio.inspectorVisible=false;self.studio.reviewToolsVisible=false;self.studio.playbackCaptionVisible=false
                guard let active=self.studio.recentProjects.first(where:{$0.path==RecentProject.canonical(first)}),
                      !self.studio.removeRecentProject(active,confirmed:true),fm.fileExists(atPath:first.path) else{report("FAIL active deletion guard");return}
                self.studio.editingID=a.id;self.studio.reviewQuery="جدول"
                self.studio.edit(a,"جدول صحت")
                self.studio.projectLocation=folder.appendingPathComponent("nonexistent-directory/fail.whisper.json")
                guard !self.studio.saveAndEditNext(),self.studio.editingID==a.id else{report("FAIL save failure must not advance");return}
                self.studio.projectLocation=first
                guard self.studio.saveProject() else{report("FAIL recovery save");return}
                self.studio.clearNotice(.action)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                    self.capture(folder.appendingPathComponent("save-next-fa.png"))
                    guard self.studio.saveAndEditNext(),self.studio.editingID==c.id,self.studio.activeSegmentID==c.id,
                          self.studio.reviewQuery.isEmpty,self.studio.editorHistory.undo.isEmpty,
                          !self.studio.approvedIDs.contains(a.id),
                          let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:first)),
                          saved.edits[a.id]=="جدول صحت",saved.segments==[a,b,c] else{report("FAIL save and next");return}
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.55){
                        guard self.studio.playing,self.studio.nextEditableSegment(after:c.id)==nil,!self.studio.saveAndEditNext() else{report("FAIL next playback / end");return}
                        self.studio.fa=false;self.window.setContentSize(NSSize(width:800,height:620))
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                            self.capture(folder.appendingPathComponent("next-edit-en-narrow.png"))
                            report("PASS: real project save, failure keeps edit, chronological next skips excluded, playback, raw/approval preservation, canceled and confirmed Trash of isolated fixture, active project guard, FA/EN layouts")
                        }
                    }
                }
            }
        }
    }
    func testProjectWorkspaceUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("project-workspace-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func findSearch(_ v:NSView)->TranscriptSearchField?{
            if let f=v as? TranscriptSearchField{return f}
            for child in v.subviews{if let f=findSearch(child){return f}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        let media=URL(fileURLWithPath:CommandLine.arguments[i+1])
        let first=folder.appendingPathComponent("مدار منطقی جلسه اول.whisper.json")
        let second=folder.appendingPathComponent("Digital logic lecture.whisper.json")
        let a=LiveSegment(id:"workspace-a",start:0.5,end:2,text:"جدول درستی",language:"fa")
        let b=LiveSegment(id:"workspace-b",start:2,end:10,text:"مدار منطقی و سیستم دودویی",language:"fa")
        let project=TranscriptProject(schema:1,mediaPath:media.path,duration:10.926,start:0,language:"fa",segments:[a,b],edits:[:],processed:10,finished:true,approvedIDs:[a.id])
        do{
            let bytes=try JSONEncoder().encode(project);try bytes.write(to:first);try bytes.write(to:second)
        }catch{report("FAIL create project fixture");return}
        studio.fa=true;studio.page = .transcript
        studio.rememberProject(first,finished:true,duration:project.duration);studio.rememberProject(second,finished:false,duration:project.duration)
        guard studio.recentProjects.count==2,studio.recentProjects[0].path==RecentProject.canonical(second) else{report("FAIL recent index");return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
            self.capture(folder.appendingPathComponent("welcome-fa.png"))
            self.studio.fa=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                self.capture(folder.appendingPathComponent("welcome-en.png"))
                self.studio.fa=true
                self.studio.openRecentProject(self.studio.recentProjects.first(where:{$0.path==RecentProject.canonical(first)})!)
                guard self.studio.projectURL==first,self.studio.completed==[a,b],self.studio.recentProjects.first?.path==RecentProject.canonical(first),self.studio.recentProjects.first?.finished==true else{report("FAIL reopen recent");return}
                self.studio.changeVolume(0);self.studio.reviewToolsVisible=false;self.studio.inspectorVisible=false;self.studio.playbackCaptionVisible=false
                self.studio.reviewQuery="مدار";self.studio.page = .dictionary
                var memory=CorrectionMemory()
                for i in 0..<72{memory.learn("غلط"+String(i),"درست"+String(i),evidence:"sample"+String(i))}
                self.studio.correctionMemory=memory
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                    guard self.studio.reviewQuery=="مدار",self.studio.reviewTimeline.reviewedSeconds==1.5,
                          let root=self.window.contentView,let field=findSearch(root),field.alignment == .right,field.isEnabled else{report("FAIL persistent sidebar");return}
                    self.capture(folder.appendingPathComponent("dictionary-sidebar-fa.png"))
                    self.studio.page = .settings
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                        guard let root=self.window.contentView,findSearch(root) != nil,self.studio.reviewQuery=="مدار" else{report("FAIL settings sidebar");return}
                        self.studio.page = .transcript;self.studio.reviewQuery="";self.studio.editingID=b.id;self.studio.loopWhileEditing=false
                        self.studio.scrubEditor(b,relative:1,resume:false)
                        func key(_ code:UInt16,_ flags:NSEvent.ModifierFlags,textEditing:Bool)->Bool{
                            guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:self.window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code) else{return false}
                            return self.studio.handlePlaybackShortcut(event,textEditing:textEditing)
                        }
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                            guard !key(49,[],textEditing:true),!key(123,[],textEditing:true),key(124,.option,textEditing:true),abs(self.studio.miniPlayerPosition(b)-4)<0.2 else{report("FAIL keyboard seek / typing");return}
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                                guard key(49,.option,textEditing:true),self.studio.playing else{report("FAIL shortcut play");return}
                                DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                                    guard key(49,.option,textEditing:true),!self.studio.playing,key(123,.option,textEditing:true) else{report("FAIL shortcut pause/back");return}
                                    self.capture(folder.appendingPathComponent("workspace-player-fa.png"))
                                    self.studio.fa=false;self.window.setContentSize(NSSize(width:800,height:620))
                                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                                        self.capture(folder.appendingPathComponent("workspace-en-narrow.png"))
                                        report("PASS: recent project fixtures, save/open index, persistent sidebar across dictionary/settings, normalized search state, native field direction, actual playback shortcut actions and preserved plain typing")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    func testZeroLengthPlayerUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("zero-length-player-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        let st=studio
        st.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]));st.changeVolume(0);st.stem=folder.appendingPathComponent("zero-duration-demo")
        let a=LiveSegment(id:"zero-a",start:90,end:120.04,text:"نمونه قبلی با زمان‌بندی معتبر",language:"fa")
        let z=LiveSegment(id:"zero-record",start:120.04,end:120.04,text:"زمان شروع و پایان این قطعه برابر است.",language:"fa")
        let b=LiveSegment(id:"same-start",start:120.04,end:150.04,text:"قطعه بعدی با همان زمان شروع",language:"fa")
        let c=LiveSegment(id:"later",start:150.18,end:180,text:"بخش بعدی",language:"fa")
        func after(_ work:@escaping()->Void){DispatchQueue.main.asyncAfter(deadline:.now()+0.55,execute:work)}
        func check(_ condition:Bool,_ name:String)->Bool{if !condition{report("FAIL "+name+" time="+String(st.playbackTime)+" rate="+String(st.player.rate))};return condition}
        // Post down/up to this test application's window only. No global
        // cursor movement or click into the user's running application.
        func press(_ id:String)->Bool{
            self.window.contentView?.layoutSubtreeIfNeeded()
            guard let probe=PlaybackClickProbeView.targets[id],probe.window===self.window,probe.bounds.width>0,probe.bounds.height>0 else{report("FAIL missing UI button "+id);return false}
            let point=probe.convert(NSPoint(x:probe.bounds.midX,y:probe.bounds.midY),to:nil)
            guard self.window.contentView?.bounds.contains(self.window.contentView!.convert(point,from:nil))==true else{report("FAIL button outside window "+id);return false}
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp]{
                guard let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseDown ? 1:0) else{report("FAIL event "+id);return false}
                NSApp.postEvent(e,atStart:false)
            }
            return true
        }
        func ready(_ attempts:Int){
            guard st.duration>185,st.player.currentItem?.status == .readyToPlay else{if attempts>0{after{ready(attempts-1)}}else{report("FAIL media readiness")};return}
            st.fa=true;st.page = .transcript;st.completed=[a,z,b,c];st.processed=180;st.jobLanguage="fa"
            st.inspectorVisible=false;st.reviewToolsVisible=false;st.playbackCaptionVisible=false
            st.loopWhileEditing=true
            guard check(st.listeningRange(z).estimated && abs(st.listeningRange(z).duration-30)<0.001,"video-equivalent 30-second fallback") else{return}
            st.seek(100)
            after{
                guard press("main-play-toggle") else{return}
                after{
                    guard check(st.playing && st.player.rate>0,"actual main button starts playback"),press("segment-play-zero-record") else{return}
                    after{
                        guard check(st.playing && st.activeSegmentID==z.id && st.playbackTime>=120.03 && st.playbackTime<123,"zero-duration row starts from original time") else{return}
                        guard check(st.isPlayingSegment(z) && !st.isPlayingSegment(b),"overlap only one active row"),press("segment-play-same-start") else{return}
                        after{
                            guard check(st.playing && st.activeSegmentID==b.id && !st.isPlayingSegment(z),"same-start neighbor takes over") else{return}
                            guard press("main-play-toggle") else{return}
                            after{
                                guard check(!st.playing,"actual main button pauses row playback") else{return}
                                st.editingID=z.id
                                after{
                                    guard check(st.listeningRange(z).duration>0,"mini range enabled for zero duration") else{return}
                                    self.capture(folder.appendingPathComponent("zero-duration-editor-fa.png"))
                                    guard press("editor-play-toggle") else{return}
                                    after{
                                        guard check(st.playing && st.activeSegmentID==z.id && st.player.rate>0 && st.miniPlayerPosition(z)>0,"actual mini starts audio") else{return}
                                        guard press("main-play-toggle") else{return}
                                        after{
                                            guard check(!st.playing,"main pauses mini"),press("editor-play-toggle") else{return}
                                            after{
                                                guard check(st.playing && st.activeSegmentID==z.id,"mini resumes after main pause") else{return}
                                                st.scrubEditor(z,relative:12,resume:true)
                                                after{
                                                    guard check(st.miniPlayerPosition(z)>=11.9 && st.playing,"seek within estimated range") else{return}
                                                    st.loopWhileEditing=false;st.scrubEditor(z,relative:29.6,resume:true)
                                                    DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
                                                        guard check(!st.playing && abs(st.playbackTime-150.04)<0.2,"stops at inferred boundary"),check(st.completed==[a,z,b,c] && st.edits.isEmpty,"raw timestamps and text unchanged") else{return}
                                                        st.fa=false
                                                        after{
                                                            self.capture(folder.appendingPathComponent("zero-duration-editor-en.png"))
                                                            report("PASS: actual SwiftUI button actions, zero-duration row, overlapping same-start row, main and mini play/pause, estimated scrub and boundary, preserved raw data")
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        after{ready(60)}
    }
    func testSharedPlayerUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("shared-player-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        let media=URL(fileURLWithPath:CommandLine.arguments[i+1])
        studio.setAudio(media);studio.changeVolume(0);studio.stem=folder.appendingPathComponent("shared-demo")
        let a=LiveSegment(id:"shared-a",start:0,end:3,text:"این یک نمونه آموزشی است.",language:"fa")
        let b=LiveSegment(id:"shared-b",start:3,end:16,text:"در مدار منطقی، فلیپ فلاپ یک بیت اطلاعات را نگه می‌دارد.",language:"fa")
        let c=LiveSegment(id:"shared-c",start:16,end:25,text:"این قطعه بعدی است.",language:"fa")
        func after(_ work:@escaping()->Void){DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)}
        func check(_ condition:Bool,_ name:String)->Bool{if !condition{report("FAIL "+name+" time="+String(self.studio.playbackTime)+" rate="+String(self.studio.player.rate)+" playing="+String(self.studio.playing)+" actual="+String(self.studio.player.currentTime().seconds)+" item="+String(describing:self.studio.player.currentItem?.status.rawValue))};return condition}
        func ready(_ attempts:Int){
            guard self.studio.duration>30,self.studio.player.currentItem?.status == .readyToPlay else{if attempts>0{after{ready(attempts-1)}}else{report("FAIL media readiness: "+String(describing:self.studio.player.currentItem?.status.rawValue))};return}
            let st=self.studio
            st.fa=true;st.page = .transcript;st.completed=[a,b,c];st.processed=25;st.jobLanguage="fa"
            st.inspectorVisible=false;st.reviewToolsVisible=false;st.playbackCaptionVisible=false
            st.editingID=b.id;st.pauseOnEditorClick=true;st.autoResumeEditor=true;st.loopWhileEditing=true;st.editorRewindSeconds=2
            st.seek(6);st.togglePlayback()
            DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
                guard check(st.playing && st.isPlayingSegment(b) && st.activeSegmentID==nil && st.miniPlayerPosition(b)>2.8 && st.player.rate>0,"main plays within editor") else{return}
                self.capture(folder.appendingPathComponent("shared-main-playing-fa.png"))
                let before=st.playbackTime
                st.playSegment(b)
                after{
                    guard check(!st.playing && !st.isPlayingSegment(b) && st.player.rate==0 && abs(st.playbackTime-before)<0.6,"mini pauses main without jump") else{return}
                    let paused=st.playbackTime
                    st.playSegment(b)
                    after{
                        guard check(st.playing && st.activeSegmentID==b.id && st.playbackTime>=paused,"mini resumes current time") else{return}
                        st.togglePlayback()
                        guard check(!st.playing && st.player.rate==0,"main pauses mini") else{return}
                        st.togglePlayback()
                        after{
                            guard check(st.playing && st.isPlayingSegment(b),"main resumes mini") else{return}
                            st.seek(22)
                            after{
                                guard check(st.playing && st.activeSegmentID==nil && !st.isPlayingSegment(b) && st.playbackTime>=21.8,"main seek outside segment keeps playing") else{return}
                                st.playSegment(b)
                                after{
                                    guard check(st.playing && st.activeSegmentID==b.id && st.playbackTime>=b.start && st.playbackTime<b.start+1.5,"mini takes over from outside") else{return}
                                    st.seek(9)
                                    after{
                                        let beforeSkip=st.playbackTime
                                        st.skipSegment(b,3)
                                        after{
                                            guard check(st.playing && st.activeSegmentID==b.id && st.playbackTime>=beforeSkip+2.7,"mini skip from global time") else{return}
                                            st.pauseForEditorClick(b)
                                            let paused=st.playbackTime
                                            guard check(!st.playing,"editor click pauses shared session") else{return}
                                            st.resumeAfterEditorClick(b)
                                            after{
                                                guard check(st.playing && abs(st.playbackTime-max(b.start,paused-2))<1,"outside click rewind") else{return}
                                                // Rapid cross-player seeks must not let stale completions stop or restart playback.
                                                st.seek(24);st.scrubEditor(b,relative:5,resume:true);st.seek(18);st.togglePlayback()
                                                after{
                                                    guard check(!st.playing && st.activeSegmentID==nil && st.player.rate==0 && abs(st.playbackTime-18)<0.2,"latest pause wins pending seeks") else{return}
                                                    st.seek(b.end-0.8);st.togglePlayback()
                                                    DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
                                                        guard check(st.playing && st.playbackTime>b.end && !st.isPlayingSegment(b),"continuous crosses segment boundary") else{return}
                                                        st.togglePlayback();st.seek(b.start+2);st.togglePlayback()
                                                        after{
                                                            st.notify(.success,.action,"پروژه ذخیره شد","پیام آزمایشی برای بررسی جایگاه اعلان.")
                                                            after{
                                                                self.capture(folder.appendingPathComponent("shared-notice-fa.png"))
                                                                if let n=st.visibleNotice{st.dismissNotice(n.id)}
                                                                st.fa=false;st.notify(.error,.action,"Example notification","This is an isolated layout test. Playback controls must remain available.")
                                                                self.window.setContentSize(NSSize(width:800,height:620))
                                                                after{
                                                                    self.capture(folder.appendingPathComponent("shared-notice-en-narrow.png"))
                                                                    st.togglePlayback()
                                                                    guard check(!st.playing && st.player.rate==0 && st.completed==[a,b,c] && st.edits.isEmpty,"notice does not alter playback or transcript") else{return}
                                                                    if let n=st.visibleNotice{st.dismissNotice(n.id)}
                                                                    report("PASS: real AVPlayer main/mini pause-resume, whole-file seek, segment takeover, relative skip, outside rewind, rapid seek ordering, continuous boundary, FA/EN bottom notices and unchanged data")
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        after{ready(50)}
    }
    func testEditorMiniplayerUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("miniplayer-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func find(_ v:NSView)->TranscriptSearchField?{
            if let field=v as? TranscriptSearchField{return field}
            for child in v.subviews{if let f=find(child){return f}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        studio.changeVolume(0);studio.stem=folder.appendingPathComponent("mini-demo")
        let a=LiveSegment(id:"mini-a",start:0.5,end:2,text:"جدول درستی",language:"fa")
        let b=LiveSegment(id:"mini-b",start:2,end:10,text:"مدار منتقی و سیستم دودویی",language:"fa")
        func ready(_ attempts:Int){
            guard self.studio.duration>10 else{if attempts>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){ready(attempts-1)}}else{report("FAIL duration")};return}
            self.studio.fa=true;self.studio.page = .transcript;self.studio.jobLanguage="fa"
            self.studio.completed=[a,b];self.studio.processed=10;self.studio.approvedIDs=[a.id]
            self.studio.inspectorVisible=false;self.studio.reviewToolsVisible=false;self.studio.playbackCaptionVisible=false
            self.studio.pauseOnEditorClick=true;self.studio.autoResumeEditor=true;self.studio.editorRewindSeconds=2
            self.studio.editingID=b.id;self.studio.loopWhileEditing=true
            self.studio.edit(b,"مدار منطقی و سیستم دودویی")
            self.studio.performSegmentChange(b,restoreRaw:true,confirmed:false)
            self.studio.performSegmentChange(b,restoreRaw:false,confirmed:false)
            guard self.studio.segmentText(b) != b.text,!self.studio.excludedIDs.contains(b.id) else{report("FAIL unconfirmed mutation");return}
            self.studio.scrubEditor(b,relative:5,resume:true)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.9){
                let actual=self.studio.player.currentTime().seconds
                guard self.studio.playing,self.studio.activeSegmentID==b.id,actual>=b.start+5-0.1,actual<b.end,self.studio.miniPlayerPosition(b)>=4.9 else{report("FAIL mini play: playing=\(self.studio.playing) id=\(String(describing:self.studio.activeSegmentID)) actual=\(actual) position=\(self.studio.miniPlayerPosition(b)) rate=\(self.studio.player.rate)");return}
                self.studio.pauseForEditorClick(b)
                let paused=self.studio.playbackTime
                guard !self.studio.playing,abs(self.studio.editorResumeTarget(b)-max(b.start,paused-2))<0.001 else{report("FAIL configured rewind");return}
                self.studio.resumeAfterEditorClick(b)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                    guard self.studio.playing,abs(self.studio.player.currentTime().seconds-max(b.start,paused-2))<0.8 else{report("FAIL actual rewind");return}
                    self.studio.scrubEditor(b,relative:3,resume:false)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                        guard !self.studio.playing,abs(self.studio.miniPlayerPosition(b)-3)<0.15 else{report("FAIL paused scrub");return}
                        self.studio.editorRewindSeconds=99
                        guard self.studio.editorRewindSeconds==30,self.studio.editorResumeTarget(b)==b.start else{report("FAIL upper clamp");return}
                        self.studio.editorRewindSeconds = -1
                        guard self.studio.editorRewindSeconds==0,abs(self.studio.editorResumeTarget(b)-self.studio.playbackTime)<0.001 else{report("FAIL zero rewind");return}
                        self.studio.editorRewindSeconds=7
                        guard let root=self.window.contentView,let field=find(root),field.alignment == .right,field.baseWritingDirection == .rightToLeft else{report("FAIL sidebar Persian search");return}
                        self.capture(folder.appendingPathComponent("mini-player-sidebar-fa.png"))
                        self.studio.performSegmentChange(b,restoreRaw:true,confirmed:true)
                        guard self.studio.segmentText(b)==b.text else{report("FAIL confirmed restore");return}
                        self.studio.undoEditor()
                        guard self.studio.segmentText(b)=="مدار منطقی و سیستم دودویی" else{report("FAIL undo restore");return}
                        self.studio.performSegmentChange(b,restoreRaw:false,confirmed:true)
                        guard self.studio.excludedIDs.contains(b.id),self.studio.completed==[a,b],self.studio.audio != nil else{report("FAIL confirmed exclusion");return}
                        self.studio.toggleExclusion(b)
                        self.studio.reviewQuery="جدول"
                        guard self.studio.reviewMatchingSegments.map(\.id)==[a.id] else{report("FAIL sidebar search matching");return}
                        self.studio.fa=false;self.window.setContentSize(NSSize(width:800,height:620))
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                            guard let root=self.window.contentView,let f=find(root),f.alignment == .left else{report("FAIL sidebar English search");return}
                            self.capture(folder.appendingPathComponent("mini-sidebar-en-narrow.png"))
                            self.studio.reviewQuery="";self.studio.editingID=b.id
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                                self.capture(folder.appendingPathComponent("mini-player-en-narrow.png"))
                                report("PASS: actual AVPlayer scrub and configured rewind, zero/maximum clamp, unconfirmed no-op, confirmed restore/exclude and undo, raw preservation, sidebar search FA/EN and compact layout")
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){ready(30)}
    }
    func testEditorHistoryUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("editor-history-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let e=v as? SegmentNativeTextView,e.isEditable{return e}
            for child in v.subviews{if let e=find(child){return e}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]));studio.stem=folder.appendingPathComponent("history-demo")
        let a=LiveSegment(id:"history-a",start:0,end:2,text:"گیت منتقی و مدار",language:"fa")
        let b=LiveSegment(id:"history-b",start:2,end:4,text:"Logic circuit",language:"en")
        studio.completed=[a,b];studio.processed=4;studio.jobLanguage="fa";studio.fa=true;studio.page = .transcript;studio.reviewQuery="منتقي";studio.reviewFilterSelection = .unreviewed
        var memory=CorrectionMemory();memory.learn("منتقی","منطقی",evidence:"sample")
        studio.correctionMemory=memory;studio.correctionSuggestionsEnabled=true
        guard studio.reviewMatchingSegments.map(\.id)==[a.id] else{report("FAIL normalized search");return}
        studio.editingID=a.id
        func ready(_ attempts:Int){
            guard self.studio.duration>4 else{
                guard attempts>0 else{report("FAIL fixture duration: \(self.studio.duration)");return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.3){ready(attempts-1)};return
            }
            guard let root=self.window.contentView,let editor=find(root) else{report("FAIL native editor");return}
            let original=a.text
            editor.insertText("متن تغییر کرده",replacementRange:NSRange(location:0,length:(editor.string as NSString).length))
            guard self.studio.segmentText(a)=="متن تغییر کرده",self.studio.reviewMatchingSegments.map(\.id)==[a.id] else{report("FAIL native edit/filter pin");return}
            func key(_ code:UInt16,_ modifiers:NSEvent.ModifierFlags,_ chars:String){
                if let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:0,windowNumber:self.window.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code){editor.keyDown(with:event)}
            }
            key(6,.control,"z")
            guard self.studio.segmentText(a)==original else{report("FAIL Ctrl Z");return}
            key(16,.control,"y")
            guard self.studio.segmentText(a)=="متن تغییر کرده" else{report("FAIL Ctrl Y");return}
            key(6,.command,"z")
            guard self.studio.segmentText(a)==original else{report("FAIL Cmd Z");return}
            key(6,[.command,.shift],"Z")
            guard self.studio.segmentText(a)=="متن تغییر کرده" else{report("FAIL Cmd Shift Z");return}
            self.studio.undoEditor()
            guard let rule=self.studio.suggestionsForEditor(a).first else{report("FAIL suggestion");return}
            self.studio.applyCorrection(rule,to:a)
            guard self.studio.segmentText(a)=="گیت منطقی و مدار" else{report("FAIL replace");return}
            self.studio.undoEditor()
            guard self.studio.segmentText(a)==original else{report("FAIL undo replacement");return}
            self.studio.redoEditor()
            guard self.studio.segmentText(a)=="گیت منطقی و مدار" else{report("FAIL redo replacement");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                guard editor.string=="گیت منطقی و مدار",self.studio.reviewQuery=="منتقي" else{report("FAIL displayed edit");return}
                self.capture(folder.appendingPathComponent("editor-history-fa.png"))
                let saved=self.studio.finishEditing()
                guard saved,self.studio.reviewQuery=="منتقي",self.studio.reviewFilterSelection == .unreviewed,self.studio.finishedSearchEditID==a.id,self.studio.editorHistory.undo.isEmpty,self.studio.reviewVisibleSegments.count==2 else{report("FAIL preserve contextual search after editing: saved=\(saved) query=\(self.studio.reviewQuery) filter=\(self.studio.reviewFilterSelection) anchor=\(String(describing:self.studio.finishedSearchEditID)) history=\(self.studio.editorHistory.undo.count) matches=\(self.studio.reviewMatchingSegments.count) saveStatus=\(self.studio.saveStatus)");return}
                self.studio.fa=false;self.studio.reviewQuery="Logic"
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    self.capture(folder.appendingPathComponent("search-highlight-en.png"))
                    self.window.setContentSize(NSSize(width:800,height:620))
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                        self.capture(folder.appendingPathComponent("toolbar-narrow.png"))
                        report("PASS: native typing, Ctrl Z/Y and Cmd Z/Shift Z, undo/redo suggestion, editor sync, normalized search pin and preserved query after save, retained filter, FA/EN and compact layout")
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){ready(30)}
    }
    func testDictionaryGridUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("dictionary-grid-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        studio.fa=true;studio.page = .dictionary
        var memory=CorrectionMemory()
        let examples=[("ایمپلیمنتشن","implementation"),("منتقی","منطقی"),("سیسم","سیستم"),("وری لاگ","Verilog"),("گیت اند","گیت AND"),("عبارت اشتباه طولانی نمونه","عبارت صحیح طولانی آزمایشی"),("کاقذ","کاغذ"),("بستاریم","بحث داریم"),("۶۷۰","۶۰–۷۰"),("دوه.","دوعه."),("پروتکل","Protocol"),("دیجیتا","دیجیتال")]
        for (i,pair) in examples.enumerated(){memory.learn(pair.0,pair.1,evidence:"sample-\\(i)",manual:i==3)}
        memory.rules[2].enabled=false
        studio.correctionMemory=memory
        let expected=studio.correctionMemory.rules
        let sizes:[(CGFloat,CGFloat,Bool,String)]=[(1800,1000,true,"fa-wide"),(1250,950,true,"fa-medium"),(800,900,true,"fa-narrow"),(1800,1000,false,"en-wide"),(800,900,false,"en-narrow")]
        func step(_ i:Int){
            if i==sizes.count{
                guard self.studio.correctionMemory.rules==expected else{report("FAIL dictionary changed");return}
                report("PASS: responsive dictionary grid in five FA/EN layouts, long phrases, enabled/disabled and manual/learned fixtures; dictionary unchanged");return
            }
            let size=sizes[i]
            self.studio.fa=size.2;self.window.setContentSize(NSSize(width:size.0,height:size.1))
            DispatchQueue.main.asyncAfter(deadline:.now()+0.55){
                self.capture(folder.appendingPathComponent("dictionary-grid-"+size.3+".png"));step(i+1)
            }
        }
        guard StudioView.dictionaryColumns(1604)==4,StudioView.dictionaryColumns(1054)==3,StudioView.dictionaryColumns(604)==1 else{report("FAIL column breakpoints");return}
        step(0)
    }
    func testDictionaryUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("dictionary-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func fields(_ view:NSView)->[NSTextField]{
            let here=(view as? NSTextField).map{[$0]} ?? []
            return here+view.subviews.flatMap{fields($0)}
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        let a=LiveSegment(id:"learn-a",start:0.2,end:1.9,text:"گیت منتقی و سیسم دودویی",language:"fa")
        let b=LiveSegment(id:"learn-b",start:2,end:4,text:"گیت منتقی در مدار بررسی می‌شود.",language:"fa")
        func wait(_ attempts:Int){
            guard self.studio.duration>5 else{if attempts>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){wait(attempts-1)}}else{report("FAIL duration")};return}
            self.studio.fa=true;self.studio.jobLanguage="fa";self.studio.completed=[a,b];self.studio.processed=4
            self.studio.stem=folder.appendingPathComponent("dictionary-test-project")
            self.studio.correctionLearning=true;self.studio.correctionSuggestionsEnabled=true;self.studio.correctionMemory=CorrectionMemory()
            self.studio.edit(a,"گیت منطقی و سیستم دودویی")
            guard self.studio.correctionMemory.rules.isEmpty,self.studio.correctionFeedback(a) != nil else{report("FAIL draft");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.9){
                let memory=self.studio.correctionMemory
                guard memory.rules.count==2,self.studio.approvedIDs.isEmpty,memory.suggestions(b.text).count==1,self.studio.projectSaveState == .saved else{report("FAIL autosave learning");return}
                self.studio.edit(a,"گیت منطق و سیستم دودویی")
                guard self.studio.finishEditing(),self.studio.correctionMemory.rules.count==2,!self.studio.correctionMemory.rules.contains(where:{$0.replacement=="منطقی"}) else{report("FAIL replace old draft");return}
                self.studio.edit(a,"گیت منطقی و سیستم دودویی")
                guard self.studio.saveProject(),self.studio.correctionMemory.rules.allSatisfy({$0.evidence.count==1}) else{report("FAIL dedup");return}
                guard let url=self.studio.projectURL else{report("FAIL project URL");return}
                self.studio.correctionMemory=CorrectionMemory()
                guard self.studio.loadProject(url),self.studio.correctionMemory.rules.count==2 else{report("FAIL recovery from existing project");return}
                var m=self.studio.correctionMemory
                m.learn("وری لاگ","Verilog",evidence:"",manual:true)
                self.studio.updateCorrections(m)
                self.studio.page = .dictionary
                self.window.setContentSize(NSSize(width:1800,height:1000))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
                    guard let root=self.window.contentView else{report("FAIL root");return}
                    let input=fields(root).filter{$0.isEditable && $0.placeholderString != nil}
                    guard input.count>=3,input.allSatisfy({$0.alignment == .right && $0.cell?.baseWritingDirection == .rightToLeft}) else{report("FAIL RTL input: \(input.count)");return}
                    print("RTL native input count=\(input.count) widths=\(input.map{$0.frame.width})")
                    self.capture(folder.appendingPathComponent("dictionary-fa-wide.png"))
                    self.studio.fa=false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                        guard let root=self.window.contentView else{report("FAIL root");return}
                        let input=fields(root).filter{$0.isEditable && $0.placeholderString != nil}
                        guard input.count>=3,input.allSatisfy({$0.alignment == .left && $0.cell?.baseWritingDirection == .leftToRight}) else{report("FAIL LTR input");return}
                        self.capture(folder.appendingPathComponent("dictionary-en-wide.png"))
                        self.window.setContentSize(NSSize(width:800,height:620))
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                            self.capture(folder.appendingPathComponent("dictionary-en-narrow.png"))
                            self.studio.correctionSuggestionsEnabled=false
                            if let rule=self.studio.correctionMemory.rules.first(where:{$0.source=="منتقی"}){self.studio.applyCorrection(rule,to:b)}
                            guard self.studio.segmentText(b)==b.text else{report("FAIL opt-out suggestions");return}
                            self.studio.correctionLearning=false;self.studio.edit(b,"گیت منطقی در مدار بررسی می‌شود.")
                            guard self.studio.saveProject(),self.studio.correctionMemory.rules.first(where:{$0.source=="منتقی"})?.evidence.count==1 else{report("FAIL opt-out learning");return}
                            self.studio.correctionLearning=true;self.studio.importCurrentCorrections()
                            guard self.studio.correctionMemory.rules.first(where:{$0.source=="منتقی"})?.evidence.count==2 else{report("FAIL import");return}
                            self.studio.edit(b,b.text)
                            guard self.studio.saveProject(),self.studio.correctionMemory.rules.first(where:{$0.source=="منتقی"})?.evidence.count==1 else{report("FAIL revert");return}
                            self.window.setContentSize(NSSize(width:1800,height:1000))
                            let pages:[(WorkspacePage,String)]=[(.models,"models"),(.settings,"settings"),(.about,"about"),(.monitor,"monitor")]
                            func capturePages(_ i:Int){
                                if i==pages.count{
                                    report("PASS: actual autosave without approval, independent corrections, draft replacement, deduplication, historical project recovery, native RTL/LTR fields, compact/wide UI, independent opt-outs, revert and shared page layout");return
                                }
                                self.studio.fa=true;self.studio.page=pages[i].0
                                DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                                    self.capture(folder.appendingPathComponent("page-"+pages[i].1+"-fa.png"))
                                    capturePages(i+1)
                                }
                            }
                            capturePages(0)
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){wait(30)}
    }
    func testSmartReview(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("smart-review-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let text=v as? SegmentNativeTextView,text.isEditable{return text}
            for child in v.subviews{if let text=find(child){return text}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.changeVolume(0);studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        let a=LiveSegment(id:"learn-a",start:0.2,end:1.9,text:"گیت منتقی و مدار",language:"fa")
        let b=LiveSegment(id:"learn-b",start:2,end:10,text:"گیت منتقي در مدار بررسی می‌شود؛ منتقی.",language:"fa",words:[TimedWord(text:"گیت",start:2,end:3),TimedWord(text:"منتقی",start:3,end:4),TimedWord(text:"در",start:4,end:5),TimedWord(text:"مدار",start:5,end:6)])
        func wait(_ attempts:Int){
            guard self.studio.duration>10 else{if attempts>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){wait(attempts-1)}}else{report("FAIL media duration")};return}
            self.studio.fa=true;self.studio.jobLanguage="fa";self.studio.completed=[a,b];self.studio.processed=10
            self.studio.stem=folder.appendingPathComponent("smart-test")
            self.studio.correctionLearning=true;self.studio.correctionMemory=CorrectionMemory()
            self.studio.edit(a,"گیت منطقی و مدار");self.studio.toggleApproval(a)
            guard self.studio.approvedIDs.contains(a.id),self.studio.correctionMemory.rules.count==1,self.studio.correctionMemory.suggestions(b.text).count==1 else{report("FAIL approved learning");return}
            self.studio.toggleApproval(a);self.studio.toggleApproval(a)
            guard self.studio.correctionMemory.rules[0].evidence.count==1 else{report("FAIL duplicated evidence");return}
            self.studio.editingID=b.id;self.studio.autoResumeEditor=true;self.studio.editorRewindSeconds=5;self.studio.pauseOnEditorClick=true;self.studio.loopWhileEditing=true
            self.studio.playbackCaptionVisible=false;self.studio.seekSegment(b,to:8,resume:true)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                guard let root=self.window.contentView,let editor=find(root),let sc=editor.enclosingScrollView,self.studio.playing else{report("FAIL editor mounted");return}
                editor.notifyPointerInteraction();let paused=self.studio.playbackTime
                guard !self.studio.playing,paused>7.5 else{report("FAIL pause");return}
                let inside=sc.convert(NSPoint(x:5,y:5),to:nil)
                let outside=NSPoint(x:2,y:2)
                func click(_ pt:NSPoint){
                    for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp]{
                        if let e=NSEvent.mouseEvent(with:type,location:pt,modifierFlags:[],timestamp:0,windowNumber:self.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1){editor.observeEditorPointer(e)}
                    }
                }
                click(inside)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.2){
                    guard !self.studio.playing else{report("FAIL inside click resumed");return}
                    click(outside)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                        let now=self.studio.player.currentTime().seconds
                        guard self.studio.playing,self.studio.activeSegmentID==b.id,abs(now-max(b.start,paused-5))<0.7 else{report("FAIL outside rewind: \(paused) -> \(now)");return}
                        editor.notifyPointerInteraction()
                        self.studio.autoResumeEditor=false;click(outside)
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){
                            guard !self.studio.playing else{report("FAIL disabled resume");return}
                            self.studio.autoResumeEditor=true
                            self.studio.seekSegment(b,to:2.5,resume:true)
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.25){
                                editor.notifyPointerInteraction();click(outside)
                                DispatchQueue.main.asyncAfter(deadline:.now()+0.25){
                                    guard self.studio.playing,abs(self.studio.player.currentTime().seconds-b.start)<0.7 else{report("FAIL clamp");return}
                                    editor.notifyPointerInteraction()
                                    self.capture(folder.appendingPathComponent("smart-editor-fa.png"))
                                    guard let rule=self.studio.correctionMemory.suggestions(b.text).first else{report("FAIL suggestion");return}
                                    self.studio.applyCorrection(rule,to:b)
                                    guard self.studio.segmentText(b)=="گیت منطقی در مدار بررسی می‌شود؛ منتقی.",self.studio.suggestionsForEditor(b).count==1 else{report("FAIL first occurrence");return}
                                    self.studio.applyCorrection(rule,to:b)
                                    guard self.studio.segmentText(b)=="گیت منطقی در مدار بررسی می‌شود؛ منطقی.",self.studio.suggestionsForEditor(b).isEmpty,self.studio.completed[1].text==b.text,self.studio.completed[1].words==b.words else{report("FAIL applied edit/raw times");return}
                                    guard self.studio.saveProject() else{report("FAIL save");return}
                                    self.studio.page = .dictionary
                                    DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                                        self.capture(folder.appendingPathComponent("dictionary-fa.png"))
                                        self.studio.fa=false
                                        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                                            self.capture(folder.appendingPathComponent("dictionary-en.png"))
                                            report("PASS: approved learning, dedupe, suggestion/apply, unchanged raw words, project save, inside/outside event geometry, five-second rewind, clamp, opt-out and dictionary FA/EN")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){wait(30)}
    }
    func testLoopToggle(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("loop-toggle-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        let seg=LiveSegment(id:"loop-toggle",start:0.2,end:1.6,text:"این یک آزمایش تکرار صوت هنگام ویرایش است.",language:"fa")
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
            guard self.studio.duration>2 else{report("FAIL duration");return}
            self.studio.completed=[seg];self.studio.editingID=seg.id;self.studio.loopWhileEditing=true
            guard Studio.rateLabel(1.25)=="1.25×",Studio.playbackRates.count==6 else{report("FAIL speed labels");return}
            self.studio.changeSpeed(1.25);self.studio.playSegment(seg)
            DispatchQueue.main.asyncAfter(deadline:.now()+2.6){
                guard self.studio.playing,self.studio.activeSegmentID==seg.id,self.studio.playbackSpeed==1.25 else{report("FAIL loop on or speed");return}
                self.capture(folder.appendingPathComponent("loop-on.png"))
                self.studio.loopWhileEditing=false
                DispatchQueue.main.asyncAfter(deadline:.now()+2.0){
                    guard !self.studio.playing,self.studio.editingID==seg.id,self.studio.activeSegmentID==nil,abs(self.studio.playbackTime-seg.end)<0.2 else{report("FAIL loop off boundary");return}
                    self.capture(folder.appendingPathComponent("loop-off.png"))
                    self.studio.playSegment(seg)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
                        guard self.studio.playing,self.studio.activeSegmentID==seg.id else{report("FAIL replay");return}
                        self.studio.loopWhileEditing=true
                        self.studio.changeSpeed(2)
                        DispatchQueue.main.asyncAfter(deadline:.now()+1.8){
                            guard self.studio.playing,self.studio.activeSegmentID==seg.id,self.studio.playbackSpeed==2 else{report("FAIL loop reenabled");return}
                            report("PASS: repeated segment, disable during playback stops at boundary without closing editor, replay, reenable, exact speed labels and rate changes")
                        }
                    }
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
    func testEnhancementPreview(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("enhancement-preview-test.txt"),atomically:true,encoding:.utf8);studio.preview.dispose();studio.previewOpen=false;exit(value.hasPrefix("PASS") ? 0:1)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        studio.model=0;studio.speechLanguage="en";studio.enhancement.enabled=true
        if CommandLine.arguments.contains("--capture-english"){studio.fa=false}
        if CommandLine.arguments.contains("--test-deepfilter-preview"){studio.enhancement.engine="deepfilter-v3-v1"}
        studio.refresh()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
            guard self.studio.canPreviewEnhancement,let media=self.studio.audio,let modelFolder=self.studio.modelLocations[0] else{report("FAIL preview eligibility");return}
            self.capture(folder.appendingPathComponent("enhancement-settings.png"))
            self.studio.openEnhancementPreview()
            func captureSheet(_ name:String){
                if self.studio.publicationCapture && self.studio.visibleNotice != nil{report("FAIL publication capture: unresolved notice");return}
                if let view=self.window.attachedSheet?.contentView?.superview{
                    view.layoutSubtreeIfNeeded();view.displayIfNeeded()
                    if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds){
                        view.cacheDisplay(in:view.bounds,to:bitmap)
                        if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:folder.appendingPathComponent(name))}
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                captureSheet("enhancement-empty.png")
                self.studio.preview.start(media:media,start:2,length:5,model:self.studio.ids[0],modelFolder:modelFolder,language:"en",settings:self.studio.enhancement)
                poll(180)
            }
            func poll(_ remaining:Int){
                let p=self.studio.preview
                if p.busy && remaining>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.5){poll(remaining-1)};return}
                if p.busy{p.cancel();DispatchQueue.main.asyncAfter(deadline:.now()+0.5){poll(0)};return}
                guard let result=p.result,abs(result.start-2)<0.001,abs(result.length-5)<0.001,result.preparationSeconds>0,!result.originalText.isEmpty,!result.enhancedText.isEmpty,self.studio.completed.isEmpty,self.studio.projectURL==nil else{report("FAIL preview "+p.error);return}
                p.play("original");guard p.audition=="original" else{report("FAIL original playback");return}
                p.play("enhanced");guard p.audition=="enhanced" else{report("FAIL enhanced playback");return}
                p.stopAudio()
                if self.studio.publicationCapture && self.studio.visibleNotice != nil{report("FAIL publication capture: unresolved notice");return}
                if let view=self.window.attachedSheet?.contentView?.superview{
                    view.layoutSubtreeIfNeeded();view.displayIfNeeded()
                    if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds){
                        view.cacheDisplay(in:view.bounds,to:bitmap)
                        if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:folder.appendingPathComponent("enhancement-comparison.png"))}
                    }
                }
                p.start(media:media,start:2,length:30,model:self.studio.ids[0],modelFolder:modelFolder,language:"en",settings:self.studio.enhancement)
                p.cancel()
                func cancelled(_ n:Int){
                    if p.busy && n>0{DispatchQueue.main.asyncAfter(deadline:.now()+0.3){cancelled(n-1)};return}
                    guard !p.busy,p.result==nil,p.stage=="cancelled" else{report("FAIL preview cancellation");return}
                    report("PASS: real A/B preview with identical sample/model/language, both transcripts and audio playback, cancellation, no project created")
                }
                cancelled(60)
            }
        }
    }
    func testSearchRTL(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("search-rtl-test.txt"),atomically:true,encoding:.utf8);NSApp.terminate(nil)}
        func find(_ v:NSView)->TranscriptSearchField?{
            if let field=v as? TranscriptSearchField{return field}
            for child in v.subviews{if let f=find(child){return f}}
            return nil
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        studio.stem=folder.appendingPathComponent("search-test")
        studio.completed=[LiveSegment(id:"fa",start:0,end:2,text:"جدول درستی مدار 101",language:"fa"),LiveSegment(id:"en",start:2,end:4,text:"Logic table",language:"en")]
        studio.jobLanguage="fa";studio.fa=true;studio.page = .transcript
        DispatchQueue.main.asyncAfter(deadline:.now()+0.9){
            guard let root=self.window.contentView,let field=find(root),field.alignment == .right,field.baseWritingDirection == .rightToLeft,
                  let placeholder=field.placeholderAttributedString,let style=placeholder.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                  style.alignment == .right,style.baseWritingDirection == .rightToLeft else{report("FAIL Persian placeholder or alignment");return}
            self.capture(folder.appendingPathComponent("search-empty-fa.png"))
            guard self.window.makeFirstResponder(field),let editor=field.currentEditor() as? NSTextView else{report("FAIL focus");return}
            editor.insertText("101 جدول",replacementRange:NSRange(location:0,length:0))
            guard editor.baseWritingDirection == .rightToLeft,editor.alignment == .right else{report("FAIL Persian field editor direction");return}
            editor.insertText("جدول",replacementRange:NSRange(location:0,length:(editor.string as NSString).length))
            guard self.studio.reviewQuery=="جدول",self.studio.reviewMatchingSegments.map(\.id)==["fa"] else{report("FAIL Persian search binding");return}
            self.capture(folder.appendingPathComponent("search-typed-fa.png"))
            self.studio.reviewQuery=""
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
                guard editor.string.isEmpty else{report("FAIL external clear");return}
                self.window.makeFirstResponder(nil)
                self.studio.fa=false
                DispatchQueue.main.asyncAfter(deadline:.now()+0.55){
                    guard let root=self.window.contentView,let en=find(root),en.alignment == .left,en.baseWritingDirection == .leftToRight,
                          self.window.makeFirstResponder(en),let e=en.currentEditor() as? NSTextView else{report("FAIL English field");return}
                    e.insertText("Logic",replacementRange:NSRange(location:0,length:0))
                    guard e.alignment == .left,e.baseWritingDirection == .leftToRight,self.studio.reviewQuery=="Logic",self.studio.reviewMatchingSegments.map(\.id)==["en"] else{report("FAIL English search binding or direction");return}
                    self.capture(folder.appendingPathComponent("search-typed-en.png"))
                    report("PASS: RTL Persian placeholder, focused editor and query binding; external clear; LTR English editor and search")
                }
            }
        }
    }
    func testContextualNavigation(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("contextual-navigation-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func after(_ work:@escaping()->Void){DispatchQueue.main.asyncAfter(deadline:.now()+0.75,execute:work)}
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let text=v as? SegmentNativeTextView,text.accessibilityIdentifier()=="continuous-transcript-reader"{return text}
            for child in v.subviews{if let text=find(child){return text}}
            return nil
        }
        func reader()->SegmentNativeTextView?{window.contentView.flatMap(find)}
        func press(_ id:String)->Bool{
            self.window.contentView?.layoutSubtreeIfNeeded()
            guard let probe=PlaybackClickProbeView.targets[id],probe.window===self.window,probe.bounds.width>0,probe.bounds.height>0 else{report("FAIL missing "+id);return false}
            let point=probe.convert(NSPoint(x:probe.bounds.midX,y:probe.bounds.midY),to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp]{
                guard let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseDown ? 1:0) else{report("FAIL mouse event");return false}
                NSApp.postEvent(e,atStart:false)
            }
            return true
        }
        func visible(_ id:String)->Bool{
            guard let probe=PlaybackClickProbeView.targets["search-row-"+id],probe.window===window else{return false}
            return !probe.visibleRect.isEmpty
        }
        func alpha(_ index:Int)->CGFloat{
            guard let r=reader(),let storage=r.textStorage else{return -1}
            let hits=TranscriptSearchMatch.ranges("needle",in:r.string)
            guard hits.indices.contains(index) else{return -1}
            return (storage.attribute(.backgroundColor,at:NSRange(hits[index],in:r.string).location,effectiveRange:nil) as? NSColor)?.alphaComponent ?? -1
        }
        var rows:[LiveSegment]=[]
        for i in 0..<65{
            let start=Double(i)*2
            let value:String
            if i==0{value="needle needle first"}
            else if i==40{value="needle distant"}
            else{value="Context row \(i): background information that must remain visible."}
            rows.append(LiveSegment(id:"row-\(i)",start:start,end:start+2,text:value,language:"en"))
        }
        studio.fa=false;studio.jobLanguage="en";studio.page = .transcript;studio.inspectorVisible=false
        studio.reviewToolsVisible=false;studio.playbackCaptionVisible=false;studio.completed=rows
        studio.reviewQuery="needle"
        after{
            guard visible("row-0"),visible("row-1"),press("search-next") else{report("FAIL initial contextual segments");return}
            after{
                guard visible("row-0"),press("search-next") else{report("FAIL duplicate occurrence in first row");return}
                after{
                    guard visible("row-40"),press("search-prev") else{report("FAIL jump to distant segmented match");return}
                    after{
                        guard visible("row-0"),press("search-latest") else{report("FAIL previous segmented match or latest button");return}
                        after{
                            guard self.studio.reviewQuery.isEmpty,visible("row-64") else{report("FAIL segmented return to latest");return}
                            self.studio.reviewModeContinuous=true;self.studio.reviewQuery="needle"
                            after{
                                guard alpha(0)>alpha(1),alpha(1)>0,alpha(2)>0,press("search-next") else{report("FAIL first continuous highlight");return}
                                after{
                                    guard alpha(1)>alpha(0),press("search-next") else{report("FAIL next continuous occurrence");return}
                                    after{
                                        guard alpha(2)>alpha(1),let r=reader(),r.string.contains(rows[1].text),press("search-prev") else{report("FAIL distant continuous match");return}
                                        after{
                                            guard alpha(1)>alpha(2),press("search-latest") else{report("FAIL previous continuous match or latest button");return}
                                            after{
                                                guard self.studio.reviewQuery.isEmpty,let r=reader(),let sc=r.enclosingScrollView,sc.contentView.bounds.maxY>=r.frame.height-25 else{report("FAIL continuous return to latest");return}
                                                self.capture(folder.appendingPathComponent("contextual-latest.png"))
                                                report("PASS actual previous/next buttons, duplicate occurrences, distant row, surrounding records, continuous highlights and return to latest in both modes")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    func testContinuousReader(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("continuous-reader-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func find(_ v:NSView)->SegmentNativeTextView?{
            if let text=v as? SegmentNativeTextView,text.accessibilityIdentifier()=="continuous-transcript-reader"{return text}
            for child in v.subviews{if let text=find(child){return text}}
            return nil
        }
        func verify(_ expected:String,_ rtl:Bool)->SegmentNativeTextView?{
            self.window.contentView?.layoutSubtreeIfNeeded()
            guard let root=self.window.contentView,let text=find(root),let sc=text.enclosingScrollView as? SegmentEditorScrollView,
                  let tc=text.textContainer,let lm=text.layoutManager,
                  text.string==expected,!text.isEditable,text.isSelectable,
                  let style=text.textStorage?.attribute(.paragraphStyle,at:0,effectiveRange:nil) as? NSParagraphStyle,
                  style.alignment==(rtl ? .right:.left),style.baseWritingDirection==(rtl ? .rightToLeft:.leftToRight) else{return nil}
            sc.synchronizeDocument();lm.ensureLayout(for:tc)
            let used=lm.usedRect(for:tc);let range=lm.glyphRange(for:tc)
            var inside=true,lines=0
            lm.enumerateLineFragments(forGlyphRange:range){_,rect,_,_,_ in
                lines+=1
                if rect.minX < -0.5 || rect.maxX > tc.containerSize.width+0.5{inside=false}
            }
            guard abs(text.frame.width-sc.contentView.bounds.width)<1,inside,used.maxX+text.textContainerInset.width<=text.frame.width+0.5,lines>0 else{return nil}
            print("READER direction=\(rtl ? "RTL":"LTR") characters=\(expected.count) lines=\(lines) width=\(text.frame.width) glyphMax=\(used.maxX)")
            return text
        }
        studio.fa=true;studio.page = .transcript;studio.jobLanguage="fa";studio.playbackCaptionVisible=false
        let a=LiveSegment(id:"reader-a",start:0,end:2,text:"در مدار منطقی، جدول درستی را برای ۴ ورودی و Verilog HDL بررسی می‌کنیم.",language:"fa")
        let b=LiveSegment(id:"reader-b",start:2,end:4,text:"برای سیستم‌های دودویی، 1010 و JSON را با هم مقایسه می‌کنیم.",language:"fa")
        let c=LiveSegment(id:"reader-c",start:8,end:10,text:"این جمله ویرایش شده و نیم‌فاصله دارد.",language:"fa")
        var segments=[a,b,c]
        for i in 0..<180{
            let start=12.0+Double(i)*2.0
            let phrase="بخش \(i+1): استاد درباره مدارهای منطقی و گیت AND صحبت می‌کند؛ مقدار 0xFF برابر ۲۵۵ است."
            segments.append(LiveSegment(id:"reader-\(i)",start:start,end:start+2,text:phrase,language:"fa"))
        }
        studio.completed=segments
        studio.edits[c.id]="متن اصلاح‌شده: ترتیب فارسی و English 123 حفظ می‌شود."
        studio.excludedIDs=[b.id]
        let original=studio.completed,edits=studio.edits
        guard studio.selectReviewMode(true) else{report("FAIL continuous mode");return}
        let initial=TranscriptExport.clean(studio.reviewMatchingSegments,studio.edits)
        guard initial.contains("Verilog HDL"),initial.contains("\n\nمتن اصلاح‌شده"),!initial.contains(b.text) else{report("FAIL fixture");return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
            guard let text=verify(initial,true),let sc=text.enclosingScrollView else{report("FAIL wide RTL");return}
            let selection=NSRange(location:0,length:(a.text as NSString).length)
            text.setSelectedRange(selection)
            let pasteboard=NSPasteboard(name:NSPasteboard.Name("whisper-reader-qa-"+UUID().uuidString))
            pasteboard.declareTypes([.string],owner:nil)
            let wrote=text.writeSelection(to:pasteboard,types:[.string])
            let copied=pasteboard.string(forType:.string)
            guard wrote,copied==a.text else{
                report("FAIL logical copy: wrote=\(wrote) selected=\(text.selectedRange()) types=\(pasteboard.types ?? []) copied=\(String(describing:copied)) expected=\(a.text)");return
            }
            self.capture(folder.appendingPathComponent("continuous-fa-wide.png"))
            let position:CGFloat=120
            sc.contentView.scroll(to:NSPoint(x:0,y:position));sc.reflectScrolledClipView(sc.contentView)
            let added=LiveSegment(id:"reader-live",start:400,end:402,text:"این قطعه جدید بعد از پردازش اضافه شده است.",language:"fa")
            self.studio.completed.append(added)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                let updated=TranscriptExport.clean(self.studio.reviewMatchingSegments,self.studio.edits)
                guard let after=verify(updated,true),after.selectedRange()==selection,abs((after.enclosingScrollView?.contentView.bounds.origin.y ?? -1)-position)<2 else{report("FAIL live update/selection/scroll");return}
                self.window.setContentSize(NSSize(width:800,height:620))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                    guard verify(updated,true) != nil else{report("FAIL narrow RTL");return}
                    self.capture(folder.appendingPathComponent("continuous-fa-narrow.png"))
                    self.window.setContentSize(NSSize(width:1380,height:860));self.studio.fa=false
                    self.studio.reviewQuery="اصلاح‌شده"
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                        let full=TranscriptExport.clean(self.studio.reviewVisibleSegments,self.studio.edits)
                        guard let reader=verify(full,true),reader.textStorage?.attribute(.backgroundColor,at:(full as NSString).range(of:"اصلاح‌شده").location,effectiveRange:nil) != nil,self.studio.completed==original+[added],self.studio.edits==edits else{report("FAIL filter or source mutated");return}
                        self.capture(folder.appendingPathComponent("continuous-fa-english-ui.png"))
                        self.studio.reviewQuery="";self.studio.jobLanguage="en"
                        self.studio.completed=[LiveSegment(id:"english",start:0,end:3,text:"The logic circuit has 4 inputs. Verilog HDL preserves 1010 and JSON.",language:"en")]
                        self.studio.edits=[:];self.studio.excludedIDs=[]
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                            guard verify(TranscriptExport.clean(self.studio.reviewMatchingSegments,self.studio.edits),false) != nil else{report("FAIL English reader");return}
                            self.capture(folder.appendingPathComponent("continuous-en.png"))
                            self.studio.reviewQuery="no match"
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                                guard verify(TranscriptExport.clean(self.studio.reviewVisibleSegments,self.studio.edits),false) != nil else{report("FAIL no-match context");return}
                                report("PASS: long mixed RTL document, correct logical copy, live append preserves selection and scroll, narrow/wide, RTL independent of UI language, LTR, filters/exclusion/edits and no transcript mutation")
                            }
                        }
                    }
                }
            }
        }
    }
    func testStabilityUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("stability-ui-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        func after(_ work:@escaping()->Void){DispatchQueue.main.asyncAfter(deadline:.now()+0.65,execute:work)}
        func click(_ id:String)->Bool{
            window.contentView?.layoutSubtreeIfNeeded()
            guard let probe=PlaybackClickProbeView.targets[id],probe.window===window,let root=window.contentView,
                  probe.bounds.width>0,probe.bounds.height>0,probe.visibleRect.height>=probe.bounds.height-1,
                  root.bounds.insetBy(dx:-1,dy:-1).contains(probe.convert(probe.bounds,to:root)) else{report("FAIL clipped or missing "+id);return false}
            let point=probe.convert(NSPoint(x:probe.bounds.midX,y:probe.bounds.midY),to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp]{
                guard let e=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseDown ? 1:0) else{return false}
                NSApp.postEvent(e,atStart:false)
            }
            return true
        }
        func visible(_ id:String)->Bool{
            guard let probe=PlaybackClickProbeView.targets[id],probe.window===window,let root=window.contentView else{return false}
            return probe.bounds.height>0 && probe.visibleRect.height>=probe.bounds.height-1 && root.bounds.insetBy(dx:-1,dy:-1).contains(probe.convert(probe.bounds,to:root))
        }
        func waitExport(_ ext:String,_ name:String,_ done:@escaping()->Void){
            after{
                let target=ext=="txt" ? self.studio.editedTXT:self.studio.editedSRT
                guard !self.studio.dialogOpen,let target=target,target.pathExtension==ext,
                      FileManager.default.fileExists(atPath:target.path) else{report("FAIL actual "+name+" "+ext+" export");return}
                done()
            }
        }
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL media fixture");return}
        let media=URL(fileURLWithPath:CommandLine.arguments[i+1])
        let first=LiveSegment(id:"quality-a",start:0.25,end:2.5,text:"متن خام",language:"fa")
        let excluded=LiveSegment(id:"quality-b",start:2.5,end:3.75,text:"حذف آزمایشی",language:"fa")
        let duplicate=LiveSegment(id:"quality-c",start:3.75,end:3.76,text:"جمع کننده چهار بیتی",language:"fa")
        let real=LiveSegment(id:"quality-d",start:3.76,end:5,text:"جمع کننده چهار بیتی",language:"fa")
        let rows=[first,excluded,duplicate,real]
        let project=TranscriptProject(schema:1,mediaPath:media.path,duration:12,start:0,language:"fa",segments:rows,edits:[first.id:"متن اصلاح‌شده فارسی"],processed:12,finished:true,excludedIDs:[excluded.id])
        let url=folder.appendingPathComponent("saved-fixture.whisper.json")
        do{try JSONEncoder().encode(project).write(to:url)}catch{report("FAIL fixture");return}
        let collision=folder.appendingPathComponent("saved-fixture-edited.txt")
        do{try "UNRELATED".write(to:collision,atomically:true,encoding:.utf8)}catch{report("FAIL collision fixture");return}
        guard studio.loadProject(url),studio.completed==rows else{report("FAIL load fixture");return}
        studio.fa=true;studio.page = .transcript;studio.inspectorVisible=true;studio.reviewToolsVisible=false;studio.playbackCaptionVisible=false
        studio.setProcessingProfile(.fast);window.setContentSize(NSSize(width:800,height:620))
        window.makeKeyAndOrderFront(nil)
        studio.testPressurePulse+=1
        after{
            guard visible("pressure-banner"),visible("pressure-gentle"),visible("pressure-keep"),self.studio.processingProfile == .fast else{report("FAIL FA banner bounds/profile");return}
            self.capture(folder.appendingPathComponent("pressure-fa.png"))
            guard click("pressure-keep") else{return}
            after{
                guard self.studio.processingProfile == .fast,!visible("pressure-banner") else{report("FAIL keep changed profile");return}
                self.studio.fa=false;self.studio.testPressurePulse+=1
                after{
                    guard visible("pressure-banner"),visible("pressure-gentle"),visible("pressure-keep"),self.studio.processingProfile == .fast else{report("FAIL EN banner bounds/profile");return}
                    self.capture(folder.appendingPathComponent("pressure-en.png"))
                    guard click("pressure-gentle") else{return}
                    after{
                        guard self.studio.processingProfile == .light,!visible("pressure-banner") else{report("FAIL gentle not applied");return}
                        print("PASS compact pressure banner full bounds, both actual choices FA/EN, no implicit profile switch")
                        self.studio.fa=true;self.studio.inspectorVisible=false
                        self.window.setContentSize(NSSize(width:1000,height:720))
                        after{
                            guard click("export-txt") else{return}
                            waitExport("txt","saved-edited"){
                                guard click("export-srt") else{return}
                                waitExport("srt","saved-edited"){
                                    guard let txt=self.studio.editedTXT,let srt=self.studio.editedSRT,
                                          txt.deletingLastPathComponent().path==folder.path,srt.deletingLastPathComponent().path==folder.path,
                                          (try? String(contentsOf:collision,encoding:.utf8))=="UNRELATED",
 (try? String(contentsOf:txt,encoding:.utf8))==TranscriptExport.clean([first,duplicate,real],project.edits),
                                          (try? String(contentsOf:srt,encoding:.utf8))==TranscriptExport.subtitles([first,duplicate,real],project.edits),
                                          self.studio.completed==rows,self.studio.excludedIDs==[excluded.id],self.studio.edits==project.edits,
                                          self.studio.existingEditedExports.count==2,self.studio.loadProject(url),
                                          self.studio.editedTXT==txt,self.studio.editedSRT==srt else{report("FAIL saved project exports or persistence");return}
                                    self.capture(folder.appendingPathComponent("saved-export-fa.png"))
                                    print("PASS saved project actual TXT/SRT buttons, Persian UTF-8 edits, exclusion, short timestamps, collision protection, saved paths and reload")
                                    self.studio.setAudio(media);self.studio.model=0;self.studio.speechLanguage="en"
                                    self.studio.destination=folder.appendingPathComponent("fresh",isDirectory:true)
                                    try? FileManager.default.createDirectory(at:self.studio.destination,withIntermediateDirectories:true)
                                    self.studio.setProcessingProfile(.balanced);self.studio.fastModelCache=false
                                    func waitFresh(_ remaining:Int){
                                        guard remaining>0 else{report("FAIL fresh transcription timed out");return}
                                        if self.studio.busy{DispatchQueue.main.asyncAfter(deadline:.now()+0.5){waitFresh(remaining-1)};return}
                                        guard self.studio.state == .done,let seg=self.studio.completed.first else{report("FAIL fresh transcription "+self.studio.error);return}
                                        self.studio.edit(seg,"متن فارسی پس از پردازش تازه")
                                        self.studio.fa=false;self.studio.clearNotice(.transcription)
                                        after{
                                            guard click("export-txt") else{return}
                                            waitExport("txt","fresh-edited"){
                                                guard click("export-srt") else{return}
                                                waitExport("srt","fresh-edited"){
                                                    guard let txt=self.studio.editedTXT,let srt=self.studio.editedSRT,
                                                          txt.deletingLastPathComponent().path==self.studio.projectURL?.deletingLastPathComponent().path,
                                                          srt.deletingLastPathComponent().path==self.studio.projectURL?.deletingLastPathComponent().path,
 (try? String(contentsOf:txt,encoding:.utf8))==TranscriptExport.clean(self.studio.includedSegments,self.studio.edits),
                                                          (try? String(contentsOf:srt,encoding:.utf8))==TranscriptExport.subtitles(self.studio.includedSegments,self.studio.edits),
                                                          self.studio.existingEditedExports.count==2 else{report("FAIL fresh exported content");return}
                                                    self.capture(folder.appendingPathComponent("fresh-export-en.png"))
                                                    report("PASS actual compact pressure actions and direct TXT/SRT export buttons, saved project and fresh Metal transcription, Persian edits, exclusion, original timestamps, paths")
                                                }
                                            }
                                        }
                                    }
                                    after{self.studio.run();waitFresh(240)}
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    func testFocusWorkspace(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("focus-workspace-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        studio.fa=true;studio.page = .transcript;studio.jobLanguage="fa";studio.playbackCaptionVisible=false
        studio.inspectorVisible=false;studio.duration=600;studio.processed=600;studio.progress=100
        let a=LiveSegment(id:"focus-a",start:0,end:90,text:"این یک متن فارسی برای بررسی فضای ویرایش و تمرکز است.",language:"fa")
        let b=LiveSegment(id:"focus-b",start:90,end:180,text:"این بخش برای بازبینی آماده است.",language:"fa")
        studio.completed=[a,b];studio.approvedIDs=[a.id];studio.edits=[a.id:"متن اصلاح شده برای تست"];studio.state = .done
        studio.reviewQuery="";studio.reviewFilterSelection = .all;studio.editingID=b.id
        guard !studio.workspaceVisibility.showProcessingCard,!studio.workspaceVisibility.showMainAction,studio.workspaceVisibility.showCompletedToggle else{report("FAIL completed visibility");return}
        let original=studio.completed,edits=studio.edits
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
            self.capture(folder.appendingPathComponent("focus-completed-fa.png"))
            self.studio.reviewToolsVisible=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                self.capture(folder.appendingPathComponent("focus-hidden-fa.png"))
                guard self.studio.editingID==b.id,self.studio.completed==original,self.studio.edits==edits else{report("FAIL focus changed editor/data");return}
                self.studio.completedDetailsVisible=true;self.studio.reviewToolsVisible=true
                self.studio.reviewQuery="آماده";self.studio.reviewFilterSelection = .unreviewed
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    guard self.studio.workspaceVisibility.showProcessingCard else{report("FAIL details restore");return}
                    self.capture(folder.appendingPathComponent("focus-restored-fa.png"))
                    self.studio.reviewToolsVisible=false
                    guard self.studio.reviewQuery=="آماده",self.studio.reviewFilterSelection == .unreviewed,self.studio.editingID==b.id else{report("FAIL hidden filters changed");return}
                    self.studio.state = .running
                    guard self.studio.workspaceVisibility.showProcessingCard,!self.studio.workspaceVisibility.showCompletedToggle,!self.studio.completedDetailsVisible else{report("FAIL active status reset");return}
                    self.studio.state = .failed
                    guard self.studio.workspaceVisibility.showProcessingCard else{report("FAIL error hidden");return}
                    self.studio.state = .done;self.studio.fa=false;self.studio.inspectorVisible=true
                    self.window.setContentSize(NSSize(width:800,height:620))
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                        self.capture(folder.appendingPathComponent("focus-narrow-en.png"))
                        self.studio.reviewToolsVisible=true
                        guard self.studio.reviewQuery=="آماده",self.studio.reviewFilterSelection == .unreviewed,self.studio.edits==edits else{report("FAIL restored filter/data");return}
                        report("PASS: completion collapse and restore, hidden main start, focus visibility, preserved edit/filter/data, active/error status and compact FA/EN layout")
                    }
                }
            }
        }
    }
    func testReviewProgressUI(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("review-progress-test.txt"),atomically:true,encoding:.utf8);print(value);exit(value.hasPrefix("PASS") ? 0:1)}
        studio.fa=true;studio.page = .transcript;studio.jobLanguage="fa";studio.playbackCaptionVisible=false
        studio.duration=3600;studio.jobStart=60;studio.processed=1800
        let a=LiveSegment(id:"review-a",start:60,end:180,text:"این بخش بازبینی و تایید شده است.",language:"fa")
        let b=LiveSegment(id:"review-b",start:180,end:300,text:"این بخش ویرایش شده و هنوز تایید نشده است.",language:"fa")
        let c=LiveSegment(id:"review-c",start:360,end:480,text:"این بخش از متن نهایی حذف شده است.",language:"fa")
        let d=LiveSegment(id:"review-d",start:600,end:900,text:"این بخش نیازمند بازبینی است.",language:"fa")
        studio.completed=[a,b,c,d];studio.approvedIDs=[a.id];studio.edits=[b.id:"این متن اصلاح شده است."];studio.excludedIDs=[c.id]
        let t=studio.reviewTimeline
        guard t.readySeconds==660,t.reviewedSeconds==240,t.editedSeconds==120,t.remainingSeconds==420,t.firstPending?.id==b.id,t.nextPending(after:180)?.id==d.id,t.target(at:400)?.id==c.id else{report("FAIL progress metrics");return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
            self.capture(folder.appendingPathComponent("review-progress-fa.png"))
            self.studio.reviewQuery="ignored";self.studio.reviewModeContinuous=true
            guard self.studio.navigateReview(c),self.studio.reviewFilterSelection == .excluded,!self.studio.reviewModeContinuous,self.studio.reviewQuery.isEmpty,self.studio.reviewMatchingSegments.map(\.id)==[c.id] else{report("FAIL excluded navigation");return}
            guard self.studio.navigateReview(b),self.studio.reviewFilterSelection == .all else{report("FAIL pending navigation");return}
            self.studio.approvedIDs.insert(b.id)
            guard self.studio.reviewTimeline.reviewedSeconds==360,self.studio.reviewTimeline.remainingSeconds==300 else{report("FAIL live approval");return}
            self.studio.approvedIDs.remove(b.id)
            self.studio.excludedIDs.remove(c.id)
            guard self.studio.reviewTimeline.reviewedSeconds==120 else{report("FAIL restored review");return}
            self.studio.fa=false;self.window.setContentSize(NSSize(width:800,height:620))
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                self.capture(folder.appendingPathComponent("review-progress-en-narrow.png"))
                self.window.setContentSize(NSSize(width:1380,height:860))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                    self.capture(folder.appendingPathComponent("review-progress-en.png"))
                    report("PASS: review metrics, status changes, excluded/pending navigation, filter reset, FA/EN and compact UI")
                }
            }
        }
    }
    func testReviewToolbar(_ folder:URL){
        func report(_ value:String){try? value.write(to:folder.appendingPathComponent("review-toolbar-test.txt"),atomically:true,encoding:.utf8);NSApp.terminate(nil)}
        guard let i=CommandLine.arguments.firstIndex(of:"--capture-media"),CommandLine.arguments.count>i+1 else{report("FAIL fixture");return}
        studio.setAudio(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        studio.stem=folder.appendingPathComponent("toolbar-demo")
        studio.jobLanguage="fa"
        let a=LiveSegment(id:"toolbar-a",start:0,end:2,text:"در این جلسه با مفاهیم پایه مدارهای منطقی آشنا می‌شویم.",language:"fa")
        let b=LiveSegment(id:"toolbar-b",start:2,end:4,text:"گیت‌های منطقی ورودی‌های دودویی را پردازش می‌کنند.",language:"fa")
        let c=LiveSegment(id:"toolbar-c",start:4,end:6,text:"برای تحلیل مدار از جدول درستی استفاده می‌کنیم.",language:"fa")
        let d=LiveSegment(id:"toolbar-d",start:6,end:8,text:"این یک نمونه برای بررسی قابلیت بازگردانی است.",language:"fa")
        let e=LiveSegment(id:"toolbar-e",start:8,end:10,text:"در ادامه به سراغ طراحی مدار ترکیبی می‌رویم.",language:"fa")
        studio.completed=[a,b,c,d,e];studio.processed=10
        studio.toggleApproval(a);studio.edit(b,"گیت‌های منطقی ورودی‌ها را پردازش می‌کنند.");studio.toggleApproval(b)
        studio.edit(c,"برای تحلیل مدار از جدول درستی کمک می‌گیریم.");studio.toggleExclusion(d)
        let counts=studio.reviewStatusCounts
        guard counts[.all]==4,counts[.approved]==2,counts[.edited]==2,counts[.unreviewed]==2,counts[.excluded]==1 else{report("FAIL counts");return}
        guard studio.selectReviewStatus(.approved),studio.reviewMatchingSegments.map(\.id)==[a.id,b.id],
              studio.selectReviewStatus(.approved),studio.reviewFilterSelection == .all,
              studio.selectReviewStatus(.edited),studio.reviewMatchingSegments.map(\.id)==[b.id,c.id],
              studio.selectReviewMode(true),studio.reviewMatchingSegments.map(\.id)==[b.id,c.id] else{report("FAIL filter or continuous mode");return}
        studio.reviewQuery="جدول"
        guard studio.reviewMatchingSegments.map(\.id)==[c.id],
              studio.selectReviewStatus(.excluded),!studio.reviewModeContinuous,studio.reviewMatchingSegments.isEmpty else{report("FAIL search or exclusion mode");return}
        studio.reviewQuery=""
        guard studio.reviewMatchingSegments.map(\.id)==[d.id] else{report("FAIL excluded");return}
        studio.toggleExclusion(d)
        guard studio.reviewMatchingSegments.isEmpty,studio.reviewStatusCounts[.all]==5 else{report("FAIL restore");return}
        studio.toggleExclusion(d);_=studio.selectReviewStatus(.all)
        studio.playbackCaptionVisible=true;studio.page = .transcript;studio.fa=true
        DispatchQueue.main.asyncAfter(deadline:.now()+1.1){
            self.studio.seek(2.5)
            guard self.studio.readingSegmentID==b.id else{report("FAIL playback sync");return}
            self.capture(folder.appendingPathComponent("toolbar-expanded-fa.png"))
            self.studio.playbackCaptionVisible=false
            DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                guard self.studio.readingSegmentID==b.id else{report("FAIL hide changed playback");return}
                self.capture(folder.appendingPathComponent("toolbar-collapsed-fa.png"))
                self.studio.playbackCaptionVisible=true;_=self.studio.selectReviewStatus(.approved)
                self.window.setContentSize(NSSize(width:800,height:620))
                DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
                    self.capture(folder.appendingPathComponent("toolbar-narrow-fa.png"))
                    self.window.setContentSize(NSSize(width:1380,height:860));self.studio.fa=false
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.7){
                        self.capture(folder.appendingPathComponent("toolbar-expanded-en.png"))
                        self.studio.reviewQuery="not found"
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                            self.capture(folder.appendingPathComponent("toolbar-empty-en.png"))
                            report("PASS: counts, approved/edited/excluded filters, toggle, continuous search, reversible exclusion, synced caption, independent hide, FA/EN and compact captures")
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
            if CommandLine.arguments.contains("--test-enhanced-resume"){
                guard studio.jobEnhancement.enabled,studio.enhancement==studio.jobEnhancement,studio.enhancementSeconds>0 else{report("FAIL enhancement metadata");NSApp.terminate(nil);return}
                studio.enhancement = .simple
            }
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
            if CommandLine.arguments.contains("--test-enhanced-resume"){
                guard studio.jobEnhancement.enabled,studio.enhancement==studio.jobEnhancement,let old=old,
                      let saved=try? JSONDecoder().decode(TranscriptProject.self,from:Data(contentsOf:old)),saved.schema==2,saved.enhancement?.enabled==true,saved.enhancementSeconds ?? 0 > 0 else{report("FAIL enhanced resume pipeline");NSApp.terminate(nil);return}
                report("PASS: enhanced actual stop/reopen/resume, identical persisted pipeline, original edits and timestamps retained")
                capture(folder.appendingPathComponent("enhanced-resume-complete.png"));NSApp.terminate(nil);return
            }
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
        if studio.publicationCapture{
            guard studio.visibleNotice==nil else{fputs("Publication capture blocked: unresolved notice\n",stderr);exit(1)}
        }
        guard let view=window.contentView?.superview else{return}
        view.layoutSubtreeIfNeeded();view.displayIfNeeded()
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{return}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        if let data=bitmap.representation(using:.png,properties:[:]){try? data.write(to:url)}
    }
    func windowShouldClose(_ sender:NSWindow)->Bool{
        if studio.busy || studio.downloadBusy || studio.previewActive{let a=NSAlert();a.messageText=studio.tr("ابتدا پردازش یا دانلود را متوقف کنید.","Pause the download or stop transcription first.");a.runModal();return false};return studio.saveProject()
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        if studio.busy || studio.downloadBusy || studio.previewActive{return .terminateCancel};return studio.saveProject() ? .terminateNow:.terminateCancel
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

if CommandLine.arguments.contains("--test-model-folders"){
    let fm=FileManager.default
    let base=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    defer{try? fm.removeItem(at:base)}
    let a=base.appendingPathComponent("a"),b=base.appendingPathComponent("b"),nested=b.appendingPathComponent("child")
    try! fm.createDirectory(at:a,withIntermediateDirectories:true)
    try! fm.createDirectory(at:nested,withIntermediateDirectories:true)
    let e=CatalogEntry(id:"test",name:"model.bin",title:"test",size:4,sha:String(repeating:"0",count:64),downloadURL:nil,group:"persian",license:"test",source:"test")
    let e2=CatalogEntry(id:"test2",name:"model2.bin",title:"test2",size:5,sha:String(repeating:"0",count:64),downloadURL:nil,group:"persian",license:"test",source:"test")
    try! Data(repeating:1,count:4).write(to:a.appendingPathComponent(e.name))
    try! Data(repeating:1,count:5).write(to:nested.appendingPathComponent(e2.name))
    try! Data(repeating:1,count:2).write(to:b.appendingPathComponent(e.name))
    let roots=ModelPaths.added(b.path,to:[a.path])
    precondition(roots.count==2)
    precondition(ModelPaths.added(a.path,to:roots).count==2)
    precondition(ModelPaths.resolve(e,in:ModelPaths.candidates(roots))?.path==a.path)
    precondition(ModelPaths.resolve(e2,in:ModelPaths.candidates(roots))?.path==nested.path)
    precondition(ModelPaths.resolve(e,in:ModelPaths.candidates([b.path]))==nil)
    precondition(fm.fileExists(atPath:a.appendingPathComponent(e.name).path))
    precondition(ModelPaths.candidates([base.appendingPathComponent("offline").path]).isEmpty)
    try! Data(repeating:2,count:3).write(to:nested.appendingPathComponent(e.name+".download.part"))
    precondition(ModelPaths.partial(e,in:ModelPaths.candidates(roots),suffix:".download.part")?.1==3)
    print("PASS 8 multi-folder model tests; no files deleted")
    try? fm.removeItem(at:base)
    exit(0)
}
if CommandLine.arguments.contains("--test-dictionary-grid"){
    precondition(StudioView.dictionaryColumns(604)==1)
    precondition(StudioView.dictionaryColumns(800)==2)
    precondition(StudioView.dictionaryColumns(1054)==3)
    precondition(StudioView.dictionaryColumns(1604)==4)
    print("PASS dictionary grid: 1–4 columns at responsive breakpoints");exit(0)
}
if CommandLine.arguments.contains("--test-adaptive-v2"){
    let a="مدار منطقی فیلی فلاپ ورودی خروجی",target="مدار منطقی Flip-Flop ورودی خروجی"
    let domain="مدار منطقی"
    var m=CorrectionMemory()
    for i in 0..<2{
        let identity="fixture-"+String(i),key="v2:"+CorrectionMemory.digest(identity)
        m.observe(identity:identity,original:a,edited:target,legacyPrefix:identity)
        if m.trainingMetadata==nil{m.trainingMetadata=[:]}
        m.trainingMetadata?[key]=AdaptiveTrainingMetadata(domain:domain,reviewed:true,rawDigest:CorrectionMemory.digest(CorrectionMemory.matchKey(a)))
    }
    let variant="امروز مدار منطقی فیلی فلاپپ ورودی خروجی"
    let result=AdaptiveV2.suggestions(m,text:variant,domain:domain,segment:"heldout",adaptive:true)
    precondition(result.count==1 && result[0].source=="فیلی فلاپپ" && result[0].replacement=="Flip-Flop")
    precondition(m.suggestions(variant,adaptive:true).isEmpty)
    precondition(AdaptiveV2.suggestions(m,text:variant,domain:"عمومی",segment:"heldout",adaptive:true).isEmpty)
    precondition(AdaptiveV2.suggestions(m,text:"فیلی فلاپپ چیز دیگری است",domain:domain,segment:"heldout",adaptive:true).isEmpty)
    precondition(AdaptiveV2.suggestions(m,text:a,domain:"دیتابیس",segment:"heldout",adaptive:true).isEmpty)
    let rule=result[0],key=AdaptiveV2.decisionKey("heldout",rule)
    m.decisions=[key:AdaptiveDecision(segment:"heldout",ruleID:rule.id,source:rule.source,replacement:rule.replacement,domain:domain,outcome:"rejected")]
    precondition(AdaptiveV2.suggestions(m,text:variant,domain:domain,segment:"heldout",adaptive:true).isEmpty)
    m.decisions=nil
    let seg=LiveSegment(id:"hold",start:0,end:3,text:variant,language:"fa")
    var project=TranscriptProject(schema:1,mediaPath:"/fixture/test.wav",duration:3,start:0,language:"fa",segments:[seg],edits:[seg.id:"امروز مدار منطقی Flip-Flop ورودی خروجی"],approvedIDs:[seg.id])
    project.correctionDomain=domain
    let evaluation=AdaptiveEvaluation.evaluate(project,memory:m)
    precondition(evaluation.segments==1 && evaluation.correct==1 && evaluation.proposed==1 && evaluation.expected==1 && evaluation.baselineProposed==0 && evaluation.simulatedErrors==0 && evaluation.rawErrors>0)
    // Legacy migration, transaction persistence, delete, external-write guard.
    let fm=FileManager.default,dir=fm.temporaryDirectory.appendingPathComponent("adaptive-v2-"+UUID().uuidString)
    try! fm.createDirectory(at:dir,withIntermediateDirectories:true)
    let legacy=dir.appendingPathComponent("legacy.json"),db=dir.appendingPathComponent("adaptive.sqlite3")
    let bytes=try! JSONEncoder().encode(m);try! bytes.write(to:legacy)
    do{
        let store=try! AdaptiveSQLiteStore(db),loaded=try! store.load(legacy:legacy)
        precondition(loaded.rules==m.rules && loaded.trainingMetadata==m.trainingMetadata && loaded.adaptiveExamples==m.adaptiveExamples)
        precondition((try! Data(contentsOf:legacy))==bytes)
        let second=try! AdaptiveSQLiteStore(db);_ = try! second.load(legacy:nil)
        var expanded=loaded
        for i in 0..<5100{expanded.rules.append(CorrectionRule(source:"غلط"+String(i),replacement:"درست"+String(i),manual:true))}
        for i in 0..<10100{
            let key="scale-"+String(i),index=1+i%5100
            expanded.rules[index].evidence.append(key)
            expanded.adaptiveExamples?[key]=[AdaptiveCorrectionExample(ruleID:expanded.rules[index].id,features:["fixture-left","fixture-right"])]
        }
        expanded.learn("عبارت جدید","New phrase",evidence:"",manual:true)
        precondition(expanded.rules.count==5102)
        let extraIdentity="extra-observation"
        expanded.observe(identity:extraIdentity,original:a,edited:target,legacyPrefix:extraIdentity)
        precondition(expanded.adaptiveObservationCount==10103)
        expanded.rules[0].evidence += (0..<1001).map{"additional-"+String($0)}
        let previousCount=expanded.rules[0].evidence.count
        expanded.learn(expanded.rules[0].source,expanded.rules[0].replacement,evidence:"beyond-old-cap")
        precondition(expanded.rules[0].evidence.count==previousCount+1)
        try! store.save(expanded)
        do{try second.save(loaded);fatalError("stale writer succeeded")}catch{}
        let reopened=try! AdaptiveSQLiteStore(db)
        var roundtrip=try! reopened.load(legacy:nil)
        precondition(roundtrip.rules.count==5102 && roundtrip.adaptiveObservationCount==10103)
        roundtrip.rules.removeLast()
        try! reopened.save(roundtrip)
        let again=try! AdaptiveSQLiteStore(db);let saved=try! again.load(legacy:nil)
        precondition(saved.rules==roundtrip.rules)
    }
    try! fm.removeItem(at:dir)
    print("PASS V2 fuzzy/context/domain guards, rejection, held-out evaluation, SQLite migration, 5102 rules and 10103 populated observations, transaction roundtrip, stale-writer protection");exit(0)
}
if CommandLine.arguments.contains("--test-adaptive-engine"){
    let a="مدار منطقی لش ورودی خروجی",b="گفتگوی عمومی لش برای نمونه"
    var m=CorrectionMemory()
    for i in 0..<2{m.observe(identity:"a"+String(i),original:a,edited:"مدار منطقی Latch ورودی خروجی",legacyPrefix:"a"+String(i))}
    for i in 0..<2{m.observe(identity:"b"+String(i),original:b,edited:"گفتگوی عمومی لشکر برای نمونه",legacyPrefix:"b"+String(i))}
    precondition(m.adaptiveObservationCount==4)
    precondition(m.suggestions(a).isEmpty)
    precondition(m.suggestions(a,adaptive:true).first?.replacement=="Latch")
    precondition(m.suggestions(b,adaptive:true).first?.replacement=="لشکر")
    precondition(m.suggestions("لش اینجا است",adaptive:true).isEmpty)
    m.observe(identity:"a0",original:a,edited:a,legacyPrefix:"a0")
    precondition(m.suggestions(a,adaptive:true).isEmpty)
    let restored=try! JSONDecoder().decode(CorrectionMemory.self,from:JSONEncoder().encode(m))
    precondition(restored.adaptiveExamples==m.adaptiveExamples)
    var legacy=m;legacy.adaptiveExamples=nil
    legacy.observe(identity:"b0",original:b,edited:"گفتگوی عمومی لشکر برای نمونه",legacyPrefix:"b0")
    precondition(legacy.adaptiveObservationCount==1 && legacy.rules==m.rules)
    m.rules.removeAll{$0.replacement=="Latch"}
    precondition(m.suggestions(b,adaptive:true).first?.replacement=="لشکر")
    print("PASS adaptive context training, conservative conflict resolution, revision rollback, serialization and legacy recovery");exit(0)
}
if CommandLine.arguments.contains("--test-word-selection"){
    let raw="گیت منتقی و گیت منتقی."
    let edited="گیت منطقی و گیت منتقی."
    let labels=["گیت","منتقی","و","گیت","منتقی"]
    var words:[TimedWord]=[]
    for i in labels.indices{words.append(TimedWord(text:labels[i],start:Double(i),end:Double(i+1)))}
    let first=TimedTextAlignment.selection(words:words,index:1,original:raw,edited:edited)
    let last=TimedTextAlignment.selection(words:words,index:4,original:raw,edited:edited)
    precondition(first.map{(edited as NSString).substring(with:$0)}=="منطقی")
    precondition(last.map{(edited as NSString).substring(with:$0)}=="منتقی")
    precondition(first != last)
    let repeated=[TimedWord(text:"test",start:0,end:1),TimedWord(text:"test",start:1,end:2)]
    precondition(TimedTextAlignment.selection(words:repeated,index:0,original:"test test",edited:"test")==nil)
    precondition(TimedTextAlignment.selection(words:words,index:1,original:raw,edited:"")==nil)
    let emoji=[TimedWord(text:"hello",start:0,end:1)]
    let target="🙂 hello!"
    let range=TimedTextAlignment.selection(words:emoji,index:0,original:target,edited:target)
    precondition(range.map{(target as NSString).substring(with:$0)}=="hello")
    print("PASS unique raw/edited alignment, duplicate occurrence, ambiguity, punctuation and UTF16 selection");exit(0)
}
if CommandLine.arguments.contains("--test-word-timing"){
    let words=[TimedWord(text:"one",start:1,end:2),TimedWord(text:"two",start:2,end:3),TimedWord(text:"three",start:4,end:5)]
    precondition(WordTimingNavigation.activeIndex(words,at:0.9)==nil)
    precondition(WordTimingNavigation.activeIndex(words,at:1)==0)
    precondition(WordTimingNavigation.activeIndex(words,at:2)==1)
    precondition(WordTimingNavigation.activeIndex(words,at:3.5)==nil)
    precondition(WordTimingNavigation.activeIndex(words,at:4.9)==2)
    precondition(WordTimingNavigation.activeIndex(words,at:5)==nil)
    precondition(WordTimingNavigation.activeIndex(words,at:.nan)==nil)
    precondition(WordTimingNavigation.activeIndex([],at:1)==nil)
    print("PASS word timing boundaries, silence, invalid time and empty list");exit(0)
}
if CommandLine.arguments.contains("--test-next-edit"){
    let a=LiveSegment(id:"a",start:0,end:1,text:"a",language:"en")
    let b=LiveSegment(id:"b",start:1,end:2,text:"b",language:"en")
    let c=LiveSegment(id:"c",start:2,end:3,text:"c",language:"en")
    precondition(NextEditSegment.find(after:"a",in:[c,a,b],excluded:[])==b)
    precondition(NextEditSegment.find(after:"a",in:[c,a,b],excluded:["b"])==c)
    precondition(NextEditSegment.find(after:"c",in:[a,b,c],excluded:[])==nil)
    precondition(NextEditSegment.find(after:"unknown",in:[a,b,c],excluded:[])==nil)
    print("PASS chronological next-edit selection, excluded skip, end and missing ID");exit(0)
}
if CommandLine.arguments.contains("--test-project-workspace"){
    let data=Array(0..<5000)
    precondition(CorrectionPage.count(data.count)==209)
    precondition(CorrectionPage.slice(data,0)==Array(0..<24))
    precondition(CorrectionPage.slice(data,208)==Array(4992..<5000))
    precondition(CorrectionPage.slice(data,900)==Array(4992..<5000))
    precondition(CorrectionPage.slice([Int](),2).isEmpty)
    precondition(PlaybackShortcut.action(key:49,flags:[],textEditing:true)==nil)
    precondition(PlaybackShortcut.action(key:123,flags:[],textEditing:true)==nil)
    precondition(PlaybackShortcut.action(key:49,flags:.option,textEditing:true) != nil)
    precondition(PlaybackShortcut.action(key:124,flags:.option,textEditing:true) != nil)
    precondition(PlaybackShortcut.action(key:49,flags:.command,textEditing:false)==nil)
    precondition(PlaybackShortcut.action(key:49,flags:[],textEditing:false) != nil)
    let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("recent-project-test-"+UUID().uuidString)
    try! fm.createDirectory(at:root,withIntermediateDirectories:true)
    let file=root.appendingPathComponent("one.whisper.json")
    let other=root.appendingPathComponent("ignored.json")
    try! Data("fixture".utf8).write(to:file);try! Data("ignored".utf8).write(to:other)
    let discovered=RecentProject.discover([root,root])
    precondition(discovered.count==1 && discovered.first?.path==RecentProject.canonical(file))
    let newest=RecentProject(path:RecentProject.canonical(file),date:Date(),finished:true,duration:10)
    let merged=RecentProject.merged(discovered+[newest])
    precondition(merged.count==1 && merged[0].finished==true && merged[0].duration==10)
    let roundtrip=try! JSONDecoder().decode([RecentProject].self,from:JSONEncoder().encode(merged))
    precondition(roundtrip==merged)
    precondition(RecentProject.merged((0..<120).map{RecentProject(path:"/fixture/"+String($0)+".whisper.json",date:Date(timeIntervalSince1970:Double($0)))}).count==100)
    try! fm.removeItem(at:root)
    print("PASS 5000-rule pagination, shortcut guards, bounded project discovery, deduplication and index roundtrip");exit(0)
}
if CommandLine.arguments.contains("--test-segment-listening-range"){
    func seg(_ id:String,_ start:Double,_ end:Double)->LiveSegment{LiveSegment(id:id,start:start,end:end,text:"sample",language:"fa")}
    let zero=seg("zero",120.04,120.04),same=seg("same",120.04,150.04),later=seg("later",150.18,180)
    let r=SegmentListeningRange.resolve(zero,neighbors:[zero,same,later],mediaDuration:1987)
    precondition(r.estimated && r.start==120.04 && r.end==150.04 && r.contains(121) && !r.contains(150.04))
    precondition(SegmentListeningRange.resolve(same,neighbors:[zero,later],mediaDuration:1987)==SegmentListeningRange(start:120.04,end:150.04,estimated:false))
    let duplicate=seg("duplicate",120.04,120.04),close=seg("close",124,128)
    precondition(SegmentListeningRange.resolve(zero,neighbors:[duplicate,same,close],mediaDuration:1987).end==124)
    precondition(SegmentListeningRange.resolve(zero,neighbors:[],mediaDuration:1987).end==125.04)
    precondition(abs(SegmentListeningRange.resolve(zero,neighbors:[seg("far",500,600)],mediaDuration:1987).end-150.04)<0.000001)
    precondition(SegmentListeningRange.resolve(zero,neighbors:[],mediaDuration:122).end==122)
    precondition(SegmentListeningRange.resolve(seg("end",122,122),neighbors:[],mediaDuration:122)==SegmentListeningRange(start:117,end:122,estimated:true))
    precondition(SegmentListeningRange.resolve(seg("invalid",12,11),neighbors:[],mediaDuration:122).duration==0)
    precondition(SegmentListeningRange.resolve(seg("clip",120,124),neighbors:[],mediaDuration:122)==SegmentListeningRange(start:120,end:122,estimated:false))
    precondition(zero.start==zero.end && zero.validWords.isEmpty)
    print("PASS listening range: equal timestamps, same-start positive neighbor, duplicate zeros, nearest boundary, bounded fallback, EOF, invalid range, unchanged raw timestamps")
    exit(0)
}
if CommandLine.arguments.contains("--test-editor-rewind"){
    precondition(Studio.clampedEditorRewind(-1)==0)
    precondition(Studio.clampedEditorRewind(5)==5)
    precondition(Studio.clampedEditorRewind(31)==30)
    print("PASS rewind range and defaults");exit(0)
}
if CommandLine.arguments.contains("--test-contextual-search"){
    let text="گِيت، گیت و نیم‌فاصله؛ Logic logic"
    precondition(TranscriptSearchMatch.ranges("گیت",in:text).count==2)
    precondition(TranscriptSearchMatch.ranges("نیم فاصله",in:text).count==1)
    precondition(TranscriptSearchMatch.ranges("نیمفاصله",in:text).count==1)
    precondition(TranscriptSearchMatch.ranges("LOGIC",in:text).count==2)
    precondition(TranscriptSearchMatch.ranges("not found",in:text).isEmpty)
    precondition(TranscriptSearchMatch.ranges(" ",in:text).isEmpty)
    precondition(TranscriptSearchMatch.ranges(".",in:"a.b").count==1)
    let a=LiveSegment(id:"a",start:0,end:1,text:"مدار مدار",language:"fa")
    let b=LiveSegment(id:"b",start:1,end:2,text:"متن اطراف",language:"fa")
    let c=LiveSegment(id:"c",start:2,end:3,text:"مدار",language:"fa")
    let full=TranscriptExport.clean([a,b,c],[:])
    precondition(full.contains(b.text) && TranscriptSearchMatch.ranges("مدار",in:full).count==3)
    print("PASS contextual search: original ranges, Persian diacritics and joiners, case, repeated occurrences, literal regex punctuation, surrounding text")
    exit(0)
}
if CommandLine.arguments.contains("--test-editor-history"){
    var h=EditorHistory();h.record("a");h.record("b")
    precondition(h.backward("c")=="b" && h.backward("b")=="a" && h.backward("a")==nil)
    precondition(h.forward("a")=="b");h.record("b");precondition(h.redo.isEmpty)
    for i in 0..<250{h.record(String(i))}
    precondition(h.undo.count==200)
    let text="گيت منتقي، گیت منتقی Logic"
    precondition(TranscriptSearchMatch.ranges("منتقی",in:text).count==2 && TranscriptSearchMatch.matches("logic",in:text))
    precondition(!TranscriptSearchMatch.matches("absent",in:text))
    print("PASS editor history, redo invalidation, history limit, normalized Persian/English search");exit(0)
}
if CommandLine.arguments.contains("--test-correction-suggestions"){
    var m=CorrectionMemory()
    m.learn("گیت منتقی","گیت منطقی",evidence:"one")
    let text="گيت  منتقي، گیت منتقی و نامنتقی"
    guard let rule=m.suggestions(text).first else{fatalError("Missing normalized suggestion")}
    var edited=text
    let matches=CorrectionMemory.applicableRanges(rule,in:edited)
    precondition(matches.count==2)
    edited.replaceSubrange(matches[0],with:rule.replacement)
    precondition(edited=="گیت منطقی، گیت منتقی و نامنتقی")
    edited.replaceSubrange(CorrectionMemory.applicableRanges(rule,in:edited)[0],with:rule.replacement)
    precondition(m.suggestions(edited).isEmpty)
    m.learn("گيت منتقي","گیت منطق",evidence:"two")
    precondition(m.suggestions(text).isEmpty)
    m.rules[1].enabled=false
    precondition(m.suggestions(text).count==1)
    m.learn("وريلگ","Verilog",evidence:"three")
    precondition(m.suggestions("وریلگ").count==1)
    m.learn("verilog","Verilog",evidence:"four")
    precondition(m.suggestions("Verilog").isEmpty && m.suggestions("verilog").count==1)
    print("PASS normalized Persian matching, multiple occurrences, whole-word boundaries, conflict suppression, disabled rules and no-op prevention");exit(0)
}
if CommandLine.arguments.contains("--test-correction-learning"){
    let old="گیت منتقی و سیسم دودویی",edited="گیت منطقی و سیستم دودویی"
    let changes=CorrectionMemory.changes(old,edited)
    precondition(changes.count==2 && changes.contains{$0.0=="منتقی" && $0.1=="منطقی"} && changes.contains{$0.0=="سیسم" && $0.1=="سیستم"})
    precondition(CorrectionMemory.changes("سلام دنیا","سلام به دنیا").isEmpty)
    var m=CorrectionMemory()
    m.observe(identity:"a",original:old,edited:edited,legacyPrefix:"a")
    m.observe(identity:"a",original:old,edited:edited,legacyPrefix:"a")
    precondition(m.rules.count==2 && m.rules.allSatisfy{$0.evidence.count==1})
    m.observe(identity:"b",original:old,edited:edited,legacyPrefix:"b")
    precondition(m.rules.allSatisfy{$0.evidence.count==2})
    m.observe(identity:"a",original:old,edited:old,legacyPrefix:"a")
    precondition(m.rules.allSatisfy{$0.evidence.count==1})
    m.rules.removeAll{$0.source=="منتقی"}
    m.observe(identity:"b",original:old,edited:edited,legacyPrefix:"b")
    precondition(m.rules.count==1)
    let migrated=try! JSONDecoder().decode(CorrectionMemory.self,from:Data(#"{"rules":[]}"#.utf8))
    precondition(migrated.observations==nil)
    let restored=try! JSONDecoder().decode(CorrectionMemory.self,from:JSONEncoder().encode(m))
    precondition(restored.rules==m.rules && restored.observations==m.observations)
    print("PASS multi-change learning, unique evidence, revision rollback, deleted rule not reimported, v1 compatibility and persisted observations");exit(0)
}
if CommandLine.arguments.contains("--test-correction-memory"){
    var m=CorrectionMemory()
    let c=CorrectionMemory.change("گیت منتقی و مدار","گیت منطقی و مدار")!
    precondition(c.0=="منتقی" && c.1=="منطقی")
    m.learn(c.0,c.1,evidence:"one");m.learn(c.0,c.1,evidence:"one")
    precondition(m.rules.count==1 && m.rules[0].evidence.count==1)
    precondition(m.suggestions("گیت منتقی است").count==1 && m.suggestions("نامنتقی").isEmpty)
    precondition(m.suggestions("منتقی منتقی").count==1)
    m.learn("منتقی","منطق",evidence:"two");precondition(m.suggestions("گیت منتقی").isEmpty)
    m.rules[1].enabled=false;precondition(m.suggestions("گیت منتقی").count==1)
    let data=try! JSONEncoder().encode(m);precondition(try! JSONDecoder().decode(CorrectionMemory.self,from:data).rules==m.rules)
    let legacy=Data(#"{"id":"a","start":0,"end":3,"text":"سلام","language":"fa"}"#.utf8)
    let old=try! JSONDecoder().decode(LiveSegment.self,from:legacy)
    precondition(old.words==nil && old.validWords.isEmpty)
    let newer=LiveSegment(id:"b",start:0,end:3,text:"سلام",language:"fa",words:[TimedWord(text:"سلام",start:1,end:2),TimedWord(text:"bad",start:4,end:5)])
    precondition(newer.validWords.count==1)
    precondition(try! JSONDecoder().decode(LiveSegment.self,from:JSONEncoder().encode(newer))==newer)
    print("PASS local correction learner, deduplication, conflict suppression, word boundaries, persistence, legacy and timed segments");exit(0)
}
if CommandLine.arguments.contains("--test-transcript-quality"){
    func segment(_ id:String,_ start:Double,_ end:Double,_ text:String)->LiveSegment{
        LiveSegment(id:id,start:start,end:end,text:text,language:"fa")
    }
    let a=segment("class",30,60,"اینجا هم کتیبه های محلی بوده و اینجا هم کتیبه های محلی بوده")
    let b=segment("song",60,70,"1 2 3 4 5 6 7 8 ای دلم کو")
    let c=segment("short",70,70.01,"جمع کننده چهار بیتی")
    let d=segment("actual",70.01,75,"جمع کننده چهار بیتی")
    let e=segment("intentional",80,90,"یک دو سه چهار پنج شش هفت")
    let f=segment("silence",90,91,"")
    let g=segment("normal",91,100,"مدار منطقی با جمع کننده چهار بیتی ساخته شد")
    let h=segment("repeat",100,110,"بله بله بله بله")
    let i=segment("real-repeat",111,120,"ای دلم کو ای دلم کو")
    let all=[a,b,c,d,e,f,g,h,i]
    let raw=try! JSONEncoder().encode(all)
    let hints=TranscriptQuality.flags(all)
    precondition(hints["class"]?.contains(.repetition)==true && hints["song"]?.contains(.counting)==true)
    precondition(hints["short"]?.contains(.nearDuplicate)==true && hints["actual"]?.contains(.nearDuplicate)==true)
    precondition(hints["intentional"]?.contains(.counting)==true && hints["real-repeat"]?.contains(.repetition)==true)
    precondition(hints["repeat"]?.contains(.repetition)==true && hints["silence"]==nil && hints["normal"]==nil)
    precondition((try! JSONDecoder().decode([LiveSegment].self,from:raw))==all)
    precondition(TranscriptExport.clean(all,[:]).contains(e.text) && TranscriptExport.clean(all,[:]).contains(i.text))
    precondition(TranscriptExport.subtitles(all,[:]).contains("00:01:10,000 --> 00:01:10,010"))
    print("PASS diagnostic-only repetition/counting/near-duplicate hints, real counting, intentional repetition, silence, short timestamps, no removal")
    exit(0)
}
if CommandLine.arguments.contains("--test-model-storage-ui"){
    precondition(ModelStorageLocation(true) == .internalStorage)
    precondition(ModelStorageLocation(false) == .externalStorage)
    precondition(ModelStorageLocation(nil) == .unknown)
    precondition(!ModelStorageLocation(true).cacheApplicable)
    precondition(ModelStorageLocation(false).cacheApplicable && ModelStorageLocation(nil).cacheApplicable)
    precondition(ModelStorageLocation.locate(nil) == .unknown)
    precondition(ModelStorageLocation.locate(URL(fileURLWithPath:"/nonexistent-whisper-"+UUID().uuidString)) == .unknown)
    precondition(ProcessingProfile.allCases == [.light,.balanced,.fast])
    print("PASS model storage classification, cache applicability, missing model, profile order")
    exit(0)
}
if CommandLine.arguments.contains("--test-workspace-visibility"){
    var count=0
    for done in [false,true]{for busy in [false,true]{for setup in [false,true]{for inspector in [false,true]{for expanded in [false,true]{
        let v=WorkspaceVisibility(completed:done,busy:busy,autoStarting:setup,inspector:inspector,completedDetails:expanded)
        precondition(v.showCompletedToggle == (done && !busy && !setup))
        precondition(v.showProcessingCard == (!done || busy || setup || expanded))
        precondition(!v.showMainAction)
        count+=1
    }}}}}
    print("\(count) workspace visibility tests passed");exit(0)
}
if CommandLine.arguments.contains("--test-review-progress"){
    func segment(_ id:String,_ a:Double,_ b:Double)->LiveSegment{LiveSegment(id:id,start:a,end:b,text:id,language:"fa")}
    let a=segment("a",10,30),b=segment("b",20,40),c=segment("c",50,60),d=segment("d",60,70)
    let t=ReviewTimeline([d,b,a,c,segment("bad",.nan,4)],edited:["a","b","c"],approved:["a"],excluded:["c"],duration:100,start:10)
    precondition(t.readySeconds==50 && t.reviewedSeconds==20 && t.remainingSeconds==30 && t.editedSeconds==30)
    precondition(t.firstPending?.id=="b" && t.nextPending(after:20)?.id=="d" && t.nextPending(after:70)?.id=="b")
    precondition(t.target(at:55)?.id=="c" && t.target(at:99)?.id=="d" && t.target(at:0)?.id=="a")
    precondition(t.time(at:0.5)==50 && t.time(at:2)==100 && t.time(at:-1)==0)
    precondition(t.spans.map(\.state)==[.approved,.edited,.excluded,.pending])
    let all=ReviewTimeline([a,b,c,d],edited:[],approved:["a","b","d"],excluded:["c"],duration:100,start:10)
    precondition(all.fraction==1 && all.remainingSeconds==0 && all.firstPending==nil)
    let empty=ReviewTimeline([],edited:[],approved:[],excluded:[],duration:100,start:0)
    precondition(empty.fraction==0 && empty.target(at:50)==nil)
    print("PASS review timeline: union, overlapping pending priority, excluded, edited, gaps, full/empty, clamping, first/next navigation");exit(0)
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
    let legacy=project(1)
    let decoded=try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(legacy))
    precondition(decoded.enhancement==nil)
    var enhanced=project(1,nil,2)
    var config=AudioEnhancement();config.enabled=true;config.profile = .gentle
    enhanced.enhancement=config
    precondition((try? ProjectValidation.canonicalDuration(enhanced)) != nil)
    precondition((try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(enhanced))).enhancement==config)
    for engine in ["deepfilter-v3-v1","hybrid-df3-v1"]{
        config.engine=engine;enhanced.enhancement=config
        precondition((try? ProjectValidation.canonicalDuration(enhanced)) != nil)
        precondition((try! JSONDecoder().decode(TranscriptProject.self,from:JSONEncoder().encode(enhanced))).enhancement==config)
    }
    config.engine="unknown";enhanced.enhancement=config
    precondition((try? ProjectValidation.canonicalDuration(enhanced))==nil)
    config.engine="native-dsp-v1";config.denoise=false;config.clarity=false;config.normalize=false;config.declick=false;enhanced.enhancement=config
    precondition((try? ProjectValidation.canonicalDuration(enhanced))==nil)
    precondition((try? ProjectValidation.canonicalDuration(project(1,nil,3)))==nil)
    print("20 project compatibility and invalid-data tests passed");exit(0)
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
app.setActivationPolicy(CommandLine.arguments.contains("--capture-ui") && (CommandLine.arguments.contains("--test-contextual-navigation-ui") || CommandLine.arguments.contains("--test-continuous-reader") || CommandLine.arguments.contains("--test-review-progress-ui") || CommandLine.arguments.contains("--test-focus-workspace-ui") || CommandLine.arguments.contains("--test-editor-click-pause") || CommandLine.arguments.contains("--test-smart-review-ui") || CommandLine.arguments.contains("--test-dictionary-ui") || CommandLine.arguments.contains("--test-dictionary-grid-ui") || CommandLine.arguments.contains("--test-editor-history-ui") || CommandLine.arguments.contains("--test-editor-miniplayer-ui") || CommandLine.arguments.contains("--test-project-workspace-ui") || CommandLine.arguments.contains("--test-next-edit-ui") || CommandLine.arguments.contains("--test-word-timing-ui") || CommandLine.arguments.contains("--test-adaptive-v2-ui") || CommandLine.arguments.contains("--test-shared-player-ui") || CommandLine.arguments.contains("--test-loop-toggle") || CommandLine.arguments.contains("--test-notices-integration") || CommandLine.arguments.contains("--test-zero-length-player-ui")) ? .accessory:.regular)
app.run()
