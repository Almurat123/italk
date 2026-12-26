"""Build a desktop-only pinned MLX manifest; no weight downloads."""
import concurrent.futures, hashlib, json, pathlib, urllib.request, re, datetime, sys
ROOT=pathlib.Path(__file__).resolve().parents[2]
MODELS=[
("barozp/Nanbeige4.3-3B-MLX-4bit","e6193fbd567ea24853065f9ff554557051cf2472"),
("mlx-community/DeepSeek-V4-Pro-Qwen3.5-9B-4bit","b33c18127e3b26815f099fd6968c5cb603baf9df"),
("nativ-community/MiMo-V2.6-Distill-Qwen-9B-MLX-4bit","3ea706a5e7b8aefb85bf37e72fe610613a50ca27"),
("Xylolabs/Qwen3.8-27B-MLX-4bit","5e8d470f88a945b7c61183ab8a168bb43f0721e4"),
]
def read(path,limit=50_000_000):
    for host in ["hf-mirror.com","huggingface.co"]:
        try:
            with urllib.request.urlopen(urllib.request.Request("https://"+host+path,headers={"User-Agent":"iTalk-desktop-catalog/1"}),timeout=20) as f:
                b=f.read(limit+1)
                if len(b)>limit: raise ValueError("oversized metadata")
                return b
        except Exception as e: err=e
    raise err
def one(pair):
    repo,rev=pair; name=repo.split("/")[-1]
    tree=json.loads(read(f"/api/models/{repo}/tree/{rev}?recursive=true"))
    meta=json.loads(read(f"/api/models/{repo}/revision/{rev}"))
    files=[]; config=None
    for f in tree:
        p=f["path"]
        if f["type"]!="file" or "/" in p or not (p.endswith((".json",".jinja",".safetensors",".model",".tiktoken")) or p in ["merges.txt","vocab.txt"]): continue
        if f.get("lfs") and p!="config.json":
            sha=f["lfs"]["oid"]; size=f["lfs"]["size"]
        else:
            b=read(f"/{repo}/resolve/{rev}/{p}"); sha=hashlib.sha256(b).hexdigest(); size=len(b)
            if p=="config.json": config=json.loads(b)
        assert re.fullmatch("[0-9a-f]{64}",sha) and size==f["size"],p
        files.append(dict(name=p,bytes=size,sha256=sha))
    assert config and any(f["name"].endswith(".safetensors") for f in files)
    assert any(f["name"] in ["tokenizer.json","tokenizer.model","vocab.json"] for f in files)
    typ=config.get("model_type"); assert typ in {"qwen3_5","qwen3_5_text","qwen3","qwen2","glm4","qwen3_5_moe","mimo","nanbeige"},typ
    total=sum(f["bytes"] for f in files)
    sources=[]
    for id,host,region in [("hf-mirror","hf-mirror.com","mainlandChina"),("huggingface","huggingface.co","global")]:
        sources.append(dict(id=id,displayName=host,region=region,trust="candidate",layout={"huggingFace":dict(host=host,repo=repo,revision=rev)},verifiedNote="Pinned metadata and SHA-256; full weights not yet downloaded or tested."))
    sources.append(dict(id="modelscope",displayName="ModelScope 魔搭",region="mainlandChina",trust="candidate",layout={"modelScope":dict(repo=repo,revision="master")},verifiedNote="Candidate mirror; only exact pinned bytes accepted."))
    license=meta.get("cardData",{}).get("license") or "not declared in repository metadata"
    # Conservative desktop budget, not a measured speed/memory claim.
    return dict(id=name.lower(),displayName=name.replace("-4bit","（4-bit）"),version=rev[:12],role="languageModel",license=license,baseModelLicense="See upstream model card",residentBytes=int(total*1.25+500_000_000),kvBytesPerToken=131072,contextTokens=8192,maxAutonomy=0,autonomySource="Desktop candidate; memory estimate, chat-only until real tool benchmarks.",sources=sources,files=sorted(files,key=lambda f:f["name"]),modelType=typ)
def main():
    results=[]; failed=[]
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        futures={ex.submit(one,p):p[0] for p in MODELS if not sys.argv[1:] or p[0] in sys.argv[1:]}
        for f in concurrent.futures.as_completed(futures):
            try:
                a=f.result(); results.append(a); print(a["id"],sum(x["bytes"] for x in a["files"]),a["modelType"],flush=True)
            except Exception as e:
                failed.append(futures[f]); print("FAILED",futures[f],str(e),flush=True)
    if not results: raise SystemExit("No verified metadata")
    dst=ROOT/"apps/MacDesktop/Resources/desktop-model-manifest.json"
    if failed: raise SystemExit("Incomplete catalog: "+str(failed))
    dst.write_text(json.dumps(dict(schemaVersion=1,manifestVersion="desktop-2",generatedAt=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),artifacts=sorted(results,key=lambda a:a["id"])),ensure_ascii=False,indent=2)+"\n")
    print("Saved",len(results),"artifacts; failed",failed,flush=True)
if __name__=="__main__": main()
