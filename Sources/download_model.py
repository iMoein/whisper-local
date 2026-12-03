#!/usr/bin/env python3
"""Download official Whisper GGML models with resumable transfers and SHA-256 verification."""
import argparse, fcntl, hashlib, os, pathlib, shutil, signal, subprocess, sys, time
MODELS={
    "small":("ggml-small-q5_1.bin",190085487,"ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"),
    "turbo":("ggml-large-v3-turbo-q5_0.bin",574041195,"394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
    "large":("ggml-large-v3.bin",3095033483,"64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),
}
def say(message): print(message,flush=True)
def digest(path):
    h=hashlib.sha256()
    with path.open("rb") as f:
        for b in iter(lambda:f.read(8*1024*1024),b""): h.update(b)
    return h.hexdigest()
def download(model, directory):
    name,size,sha=MODELS[model]
    directory.mkdir(parents=True,exist_ok=True)
    target=directory/name
    partial=directory/(name+".download.part")
    legacy=directory/(name+".part")
    child=None
    def pause(*_):
        if child is not None and child.poll() is None:
            child.terminate()
            try: child.wait(timeout=3)
            except subprocess.TimeoutExpired: child.kill();child.wait()
        say("PAUSED");raise SystemExit(130)
    signal.signal(signal.SIGTERM,pause);signal.signal(signal.SIGINT,pause)
    with (directory/(name+".download.lock")).open("a") as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:raise RuntimeError("Another download is using this model.")
        if target.exists():
            say("VERIFYING")
            if target.stat().st_size==size and digest(target)==sha:
                say("DONE");return
            raise RuntimeError("An existing model is invalid; move it to a backup location before downloading.")
        if legacy.exists():
            raise RuntimeError("An external partial download exists. Finish or stop the other downloader first.")
        url="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/"+name
        for attempt in range(12):
            n=partial.stat().st_size if partial.exists() else 0
            if n>size:raise RuntimeError("Partial file exceeds expected size; move it aside before retrying.")
            if n==size:break
            if shutil.disk_usage(directory).free<size-n+32*1024*1024:
                raise RuntimeError("Not enough free disk space.")
            say(f"DOWNLOADING {attempt+1}")
            child=subprocess.Popen(["/usr/bin/curl","--location","--fail","--continue-at","-","--connect-timeout","30","--speed-limit","1024","--speed-time","90","--silent","--show-error","--output",str(partial),url])
            rc=child.wait();child=None
            if partial.exists() and partial.stat().st_size==size:break
            if rc==33:raise RuntimeError("Server refused resume; preserve the partial file and retry later.")
            if attempt<11:
                say("RETRYING");time.sleep(min(20,2+attempt*2))
        if not partial.exists() or partial.stat().st_size!=size:
            raise RuntimeError("Transfer incomplete. Resume later without losing downloaded bytes.")
        say("VERIFYING")
        if digest(partial)!=sha:
            bad=partial.with_name(partial.name+".corrupt-"+str(int(time.time())))
            partial.rename(bad)
            raise RuntimeError("Checksum mismatch. Corrupt file retained separately; retry download.")
        # Never overwrite a file supplied by the user or another process.
        try:os.link(partial,target)
        except FileExistsError:raise RuntimeError("A model appeared during download; both files retained.")
        partial.unlink()
        say("DONE")
if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("model",choices=MODELS)
    p.add_argument("directory",type=pathlib.Path)
    a=p.parse_args()
    try:download(a.model,a.directory)
    except Exception as e:say("ERROR "+str(e));sys.exit(1)
