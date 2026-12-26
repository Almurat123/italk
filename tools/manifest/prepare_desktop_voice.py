"""Prepare the existing pinned default voice for the Mac app bundle.
Only the model cache is written; no changes to the mobile manifest.
"""
import concurrent.futures, hashlib, json, os, pathlib, subprocess, sys
root=pathlib.Path(__file__).resolve().parents[2]
manifest=json.loads((root/"Packages/AgentRuntime/Sources/AgentRuntime/Resources/model-manifest.json").read_text())
a=next(x for x in manifest["artifacts"] if x["id"]=="vits-melo-tts-zh-en")
dest=pathlib.Path.home()/"Library/Caches/iTalkDesktop/voice-bundle"/a["version"]/a["id"]
def valid(p,f):
    if not p.is_file() or p.stat().st_size!=f["bytes"]: return False
    h=hashlib.sha256()
    with p.open("rb") as stream:
        for b in iter(lambda:stream.read(2**20),b""):h.update(b)
    return h.hexdigest()==f["sha256"]
def fetch(f):
    p=dest/f["name"]
    if valid(p,f): return
    p.parent.mkdir(parents=True,exist_ok=True)
    part=p.with_suffix(p.suffix+".part")
    for source in a["sources"]:
        cfg=source["layout"]["huggingFace"]
        url="https://"+cfg["host"]+"/"+cfg["repo"]+"/resolve/"+cfg["revision"]+"/"+f.get("remote",f["name"])
        if part.exists() and part.stat().st_size>=f["bytes"]:
            if valid(part,f): os.replace(part,p);return
            part.unlink()
        cmd=["curl","-fL","--connect-timeout","10","--max-time","90","--speed-time","20","--speed-limit","1024","--retry","1","-sS","-C","-","-o",str(part),url]
        subprocess.run(cmd,check=False)
        if valid(part,f):os.replace(part,p);print("Verified",f["name"],flush=True);return
        if part.exists() and part.stat().st_size>=f["bytes"]:part.unlink()
    raise RuntimeError("Could not verify "+f["name"])
if "--check" not in sys.argv:
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as ex:
        list(ex.map(fetch,a["files"]))
if not all(valid(dest/f["name"],f) for f in a["files"]):
    raise SystemExit("Default voice is not fully present and verified")
print(dest)
