"""Pinned desktop-only quantized assets. Generative/audio packages are download-only
until their actual execution engines are implemented. No mobile manifest changes."""
import concurrent.futures as cf, hashlib, json, pathlib, datetime, urllib.request, re, sys
from build_desktop_catalog import read
ROOT=pathlib.Path(__file__).resolve().parents[2]
# repo, revision, name, category, quant, engine status, optional subfolder or file selection
SPECS=[
("Xylolabs/Qwen3.8-27B-MLX-3bit","c8aba1bf2dbf93dde8574a9f2265ab401fc7b6af","Qwen3.8 27B","chat","3-bit","native",""),
("mlx-community/Qwen3-VL-8B-Instruct-3bit","2a470e8118ece95a13d504c6561487669e7f5d79","Qwen3-VL 8B","vision","3-bit","native",""),
("andrevp/Z-Image-Turbo-MLX-2bit","32b4e9ceb3a813485027b1ea942f199608fb8200","Z-Image Turbo","image","2-bit","download",""),

("mlx-community/DeepSeek-V4-Pro-Qwen3.5-9B-6bit","c77b00c7a68b7cee927b875edcdf1d30b20edbc9","DeepSeek V4 Pro 蒸馏 9B","chat","6-bit","native",""),
("mlx-community/DeepSeek-V4-Pro-Qwen3.5-9B-8bit","67c88e81a87fef3b2da2c2dd7524b4ce42f35fd7","DeepSeek V4 Pro 蒸馏 9B","chat","8-bit","native",""),
("nativ-community/MiMo-V2.6-Distill-Qwen-9B-MLX-8bit","7319fec70dd29d6a5f89e5eb9ad8820152842ad4","MiMo V2.6 蒸馏 9B","chat","8-bit","native",""),
("mlx-community/Nanbeige4.3-3B-oQ8e","cd9625f370381244ce95937add04ee2fbd9d3290","Nanbeige4.3 3B","chat","8-bit","native",""),
("mlx-community/Qwen4-35B-A3B-3bit","1eb06ea4deb54f888e9b32d5680a4516db8401f4","Qwen4 35B-A3B","chat","3-bit","download",""),
("mlx-community/Qwen4-35B-A3B-4bit","8f55c0174eea7d6ee46ccaefdc1b59b219800209","Qwen4 35B-A3B","chat","4-bit","download",""),
("netprojects/SenseNova-Loop-9B-MLX-4bit","573e0b202919043fee2a808bc1b6eb3184b7ae8a","SenseNova-Loop 9B","chat","4-bit","download",""),
("mlx-community/Qwen3-VL-4B-Instruct-4bit","2fd8dacbdb8f1e54b8c005f081ec5bf79c56376b","Qwen3-VL 4B","vision","4-bit","native",""),
("mlx-community/Qwen3-VL-4B-Instruct-8bit","0943db6e15185b86be368d3cf0704aec740b142b","Qwen3-VL 4B","vision","8-bit","native",""),
("mlx-community/Qwen3-VL-8B-Instruct-4bit","defcdea7cc7a4b0858fea563cbbce171d328e457","Qwen3-VL 8B","vision","4-bit","native",""),
("mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-4bit","08c72cad5e2fd0f41730c8bd1f28149585e46361","Qwen3-TTS 0.6B","speech","4-bit","download",""),
("mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit","049ef77fe8816b536193c0c25f9a214d17921282","Qwen3-TTS 0.6B","speech","8-bit","download",""),
("FunAudioLLM/Fun-ASR-Nano-GGUF","46e849502a867080d66d351b8dfb1018b607e509","Fun-ASR Nano","speech","Q4_K_M","download","q4"),
("FunAudioLLM/Fun-ASR-Nano-GGUF","46e849502a867080d66d351b8dfb1018b607e509","Fun-ASR Nano","speech","Q8_0","download","q8"),
("andrevp/Z-Image-Turbo-MLX-4bit","9adc576198c9126874792d35569b53cf2f45a03c","Z-Image Turbo","image","4-bit","download",""),
("andrevp/Z-Image-Turbo-MLX-8bit","c9f70995562299b1eda9b9145a94dd7a5a1ae0d6","Z-Image Turbo","image","8-bit","download",""),
("themindstudio/Qwen-Image-2.1-MLX-4bit","6dd225f38932c6be994bedf31899e5be9e471be9","Qwen-Image 2.1","image","4-bit","download",""),
("SceneWorks/wan2.2-ti2v-5b-mlx","bb1b055249614cf9d7cf4373fbdbc184b77dee88","Wan2.2 TI2V 5B","video","Q4","download","q4/"),
("SceneWorks/wan2.2-ti2v-5b-mlx","bb1b055249614cf9d7cf4373fbdbc184b77dee88","Wan2.2 TI2V 5B","video","Q8","download","q8/"),
("SarthakRawool/Wan2.2-TI2V-5B-MLX-8bit-LowMem","d28b8aa3155be97f702eaca68108533be461dcc5","Wan2.2 TI2V 5B LowMem","video","8-bit","download",""),
]
def entry(spec):
    repo,rev,name,cat,quant,engine,subset=spec
    tree=json.loads(read(f"/api/models/{repo}/tree/{rev}?recursive=true"))
    meta=json.loads(read(f"/api/models/{repo}/revision/{rev}"))
    files=[]
    for f in tree:
        p=f["path"]
        if f["type"]!="file":continue
        if subset.endswith("/") and not p.startswith(subset):continue
        if subset in ("q4","q8") and p.endswith(".gguf") and not ("encoder" in p or ("q4km" if subset=="q4" else "q8_0") in p):continue
        # Model assets only; never download executable repository code.
        if not p.lower().endswith((".json",".jinja",".safetensors",".model",".tiktoken",".txt",".gguf",".onnx",".bin",".yaml",".yml",".vocab",".npz",".npy",".pt",".pth",".md")) or p.lower().endswith("readme.md"):continue
        if any(x in p.split("/") for x in (".","..","")):raise ValueError("unsafe path")
        if f.get("lfs"):
            sha=f["lfs"]["oid"];size=f["lfs"]["size"]
        else:
            b=read(f"/{repo}/resolve/{rev}/{p}");sha=hashlib.sha256(b).hexdigest();size=len(b)
        assert re.fullmatch("[0-9a-f]{64}",sha) and size==f["size"],p
        local=p[len(subset):] if subset.endswith("/") else p
        obj=dict(name=local,bytes=size,sha256=sha)
        if p!=local:obj["remote"]=p
        files.append(obj)
    assert files and any(f["name"].endswith((".safetensors",".gguf",".onnx")) for f in files)
    if engine=="native":
        config=json.loads(read(f"/{repo}/resolve/{rev}/config.json"))
        assert config.get("model_type") in {"nanbeige","qwen3_5","qwen3_5_text","qwen3_vl"},config.get("model_type")
        assert any(f["name"]=="tokenizer.json" for f in files)
    total=sum(f["bytes"] for f in files)
    id=repo.split("/")[-1].lower()+("-"+subset.strip("/") if subset else "")
    sources=[
       dict(id="hf-mirror",displayName="hf-mirror.com",region="mainlandChina",trust="candidate",layout={"huggingFace":dict(host="hf-mirror.com",repo=repo,revision=rev)},verifiedNote="Metadata retrieved; mainland weight delivery unverified."),
       dict(id="huggingface",displayName="Hugging Face",region="global",trust="candidate",layout={"huggingFace":dict(host="huggingface.co",repo=repo,revision=rev)},verifiedNote="Pinned repository; file SHA-256 checked at installation.")
    ]
    # ModelScope is offered only if the repository actually returns matching
    # metadata for every selected file. A same-name repo is not proof.
    try:
        req=urllib.request.Request(f"https://modelscope.cn/api/v1/models/{repo}/repo/files?Revision=master&Recursive=true",headers={"User-Agent":"iTalk"})
        with urllib.request.urlopen(req,timeout=5) as resp: d=json.load(resp)
        ms={f["Path"]:f for f in d["Data"]["Files"] if "Path" in f}
        if all(ms.get(f.get("remote",f["name"]),{}).get("Sha256","").lower()==f["sha256"] and int(ms[f.get("remote",f["name"])]["Size"])==f["bytes"] for f in files):
            sources.insert(0,dict(id="modelscope",displayName="魔搭",region="mainlandChina",trust="candidate",layout={"modelScope":dict(repo=repo,revision="master")},verifiedNote="ModelScope file metadata matches pinned hashes; actual transfer still needs verification."))
    except Exception:pass
    # Known published ModelScope repository; its bytes are still unverified
    # and must pass the runtime manifest hash check.
    if repo=="FunAudioLLM/Fun-ASR-Nano-GGUF" and not any(s["id"]=="modelscope" for s in sources):
        sources.insert(0,dict(id="modelscope",displayName="魔搭",region="mainlandChina",trust="candidate",layout={"modelScope":dict(repo=repo,revision="master")},verifiedNote="Published ModelScope repository; matching weight bytes not yet verified."))
    role="visionModel" if cat=="vision" else "languageModel"
    return dict(id=id,displayName=name+"（"+quant+"）",version=rev[:12],role=role,license=meta.get("cardData",{}).get("license") or "See repository license",baseModelLicense="See upstream model card",residentBytes=int(total*1.25+500_000_000),kvBytesPerToken=131072,contextTokens=8192,maxAutonomy=0,autonomySource="Desktop candidate, unbenchmarked.",sources=sources,files=sorted(files,key=lambda f:f["name"]),desktopCategory=cat,desktopEngine=engine,desktopFamily=name,desktopQuant=quant)
def main():
    dst=ROOT/"apps/MacDesktop/Resources/desktop-expanded-model-manifest.json"
    selected=[s for s in SPECS if not sys.argv[1:] or s[0] in sys.argv[1:]]
    results=json.loads(dst.read_text())["artifacts"] if sys.argv[1:] and dst.exists() else []
    failed=[]
    with cf.ThreadPoolExecutor(max_workers=10) as pool:
        pending={pool.submit(entry,s):s for s in selected}
        for f in cf.as_completed(pending):
            try:
                a=f.result();results=[x for x in results if x["id"]!=a["id"]];results.append(a);print(a["id"],a["desktopQuant"],round(sum(f["bytes"] for f in a["files"])/1e9,2),[s["id"] for s in a["sources"]],flush=True)
            except Exception as e:failed.append(pending[f][0]+":"+str(e));print("FAILED",failed[-1],flush=True)
    if failed:raise SystemExit("Catalog incomplete: "+str(failed))
    dst=ROOT/"apps/MacDesktop/Resources/desktop-expanded-model-manifest.json"
    dst.write_text(json.dumps(dict(schemaVersion=1,manifestVersion="desktop-expanded-1",generatedAt=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),artifacts=sorted(results,key=lambda a:(a["desktopCategory"],a["desktopFamily"],a["desktopQuant"]))),ensure_ascii=False,indent=2)+"\n")
    print("Saved",len(results),flush=True)
if __name__=="__main__":main()
