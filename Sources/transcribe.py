#!/usr/bin/env python3
import argparse, datetime, json, math, os, pathlib, signal, subprocess, tempfile, time
ROOT=pathlib.Path(__file__).resolve().parent
p=argparse.ArgumentParser()
p.add_argument("audio"); p.add_argument("--start",type=float,default=0)
p.add_argument("--output",default=str(pathlib.Path.home()/"Documents/Whisper Local"))
p.add_argument("--model",choices=["small","turbo","large"],default="small")
p.add_argument("--models",required=True)
p.add_argument("--engine",required=True)
p.add_argument("--ffmpeg",required=True)
p.add_argument("--language",default="fa")
a=p.parse_args()
audio=pathlib.Path(a.audio).resolve()
models=pathlib.Path(a.models)
names={"small":("ggml-small-q5_1.bin",190085487),"turbo":("ggml-large-v3-turbo-q5_0.bin",574041195),"large":("ggml-large-v3.bin",3095033483)}
name, size=names[a.model]
model=models/name
if not model.is_file() or (size and model.stat().st_size != size):
    raise RuntimeError("Selected model is not ready")
outdir=pathlib.Path(a.output)
outdir.mkdir(parents=True,exist_ok=True)
stem=outdir/(audio.stem+"-"+datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
ff=a.ffmpeg; probe=str(pathlib.Path(ff).with_name("ffprobe"))
duration=float(subprocess.check_output([probe,"-v","error","-show_entries","format=duration","-of","default=nw=1:nk=1",str(audio)]))
if not math.isfinite(a.start) or not 0<=a.start<duration: raise ValueError("Invalid start time")
def stamp(t):
    ms=round(max(0,t)*1000); h,ms=divmod(ms,3600000); m,ms=divmod(ms,60000); s,ms=divmod(ms,1000)
    return f"{h:02}:{m:02}:{s:02},{ms:03}"
def event(kind, value):
    print(kind+" "+json.dumps(value,ensure_ascii=False,separators=(",",":")),flush=True)
event("MEDIA",{"duration":duration,"start":a.start,"requested":a.language})
worker=None
extractor=None
stopping=False
def stop(*args):
    # Never wait for children from inside a signal handler: Popen.wait may
    # already hold its internal wait lock when the signal is delivered.
    global stopping
    stopping=True
    raise SystemExit(130)
signal.signal(signal.SIGTERM,stop); signal.signal(signal.SIGINT,stop)
print("OUTPUT "+str(stem),flush=True)
try:
    with tempfile.TemporaryDirectory(prefix="whisper-local-") as td, open(str(stem)+".txt","w",encoding="utf-8") as txt, open(str(stem)+".srt","w",encoding="utf-8") as srt, open(str(stem)+".log","w",encoding="utf-8") as log:
        worker=subprocess.Popen([a.engine,str(model),"2","metal",a.language],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=log,text=True,bufsize=1)
        if worker.stdout.readline().strip()!="READY": raise RuntimeError("Engine initialization failed; see log")
        print("PROGRESS 0",flush=True)
        event("READY",{})
        i=0; pos=a.start; chunk=0; processing_start=time.monotonic()
        while pos<duration:
            length=min(60,duration-pos)
            wav=pathlib.Path(td)/"audio.wav"; result=pathlib.Path(td)/"result.json"
            if result.exists(): result.unlink()
            extractor=subprocess.Popen([ff,"-nostdin","-v","error","-y","-ss",str(pos),"-i",str(audio),"-t",str(length),"-vn","-ac","1","-ar","16000","-c:a","pcm_s16le",str(wav)])
            if extractor.wait()!=0: raise RuntimeError("Audio extraction failed")
            extractor=None
            def absolute(seg):
                return {"id":f"{chunk}-{seg.get('index',0)}","start":pos+min(length,max(0,seg["start"])),"end":pos+min(length,max(0,seg["end"])),"text":seg["text"].strip(),"language":seg.get("language","")}
            event("CHUNK",{"start":pos,"length":length})
            worker.stdin.write(str(wav)+"\t"+str(result)+"\n"); worker.stdin.flush()
            for line in worker.stdout:
                line=line.strip()
                if line=="DONE": break
                if line=="ERROR": raise RuntimeError("Transcription failed; partial outputs retained")
                if line.startswith("SEGMENT "):
                    seg=absolute(json.loads(line[8:]))
                    if seg["text"]:event("LIVE",seg)
                if line.startswith("PROGRESS "):
                    pct=(pos-a.start+length*int(line.split()[1])/100)/(duration-a.start)*100
                    print(f"PROGRESS {min(99,int(pct))}",flush=True)
            else: raise RuntimeError("Engine stopped unexpectedly")
            data=json.loads(result.read_text(encoding="utf-8"))
            committed=[]
            for j,seg in enumerate(data["segments"]):
                seg["index"]=j;seg["language"]=data.get("language","")
                committed.append(absolute(seg))
                msg=seg["text"].strip()
                if not msg: continue
                i+=1; t0=stamp(pos+min(length,max(0,seg["start"]))); t1=stamp(pos+min(length,max(0,seg["end"])))
                txt.write(f"[{t0[:-4]}] {msg}\n"); srt.write(f"{i}\n{t0} --> {t1}\n{msg}\n\n")
            txt.flush(); srt.flush()
            pos=min(duration,pos+length)
            event("COMMIT",{"segments":[seg for seg in committed if seg["text"]],"processed":pos-a.start,"language":data.get("language",""),"seconds":time.monotonic()-processing_start})
            chunk+=1
        print("PROGRESS 100",flush=True); print("DONE "+str(stem)+".txt",flush=True)
finally:
    if stopping:
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        signal.signal(signal.SIGINT,signal.SIG_IGN)
        for child in (extractor,worker):
            if child and child.poll() is None:
                child.terminate()
                try: child.wait(timeout=2)
                except subprocess.TimeoutExpired: child.kill();child.wait()
    elif worker and worker.poll() is None:
        worker.stdin.close()
        try: worker.wait(timeout=3)
        except subprocess.TimeoutExpired:
            worker.terminate()
            try: worker.wait(timeout=2)
            except subprocess.TimeoutExpired: worker.kill();worker.wait()
