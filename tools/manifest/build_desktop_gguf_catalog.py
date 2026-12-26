"""Pinned GGUF chat variants. Official ModelScope repositories, exact SHA-256."""
import json,pathlib,datetime,re
from build_desktop_catalog import read
ROOT=pathlib.Path(__file__).resolve().parents[2]
SPECS=[
("ggml-org/Qwen4-35B-A3B-GGUF","a13293c9b6e09d4a3d767b3f5cad8e0b8491eb11","Qwen4 35B-A3B",["Q2_K","Q4_K_M"]),
("Nanbeige/Nanbeige4.3-3B-GGUF","fe50591c889c2beeb957f0bc39a9bec23783846f","Nanbeige4.3 3B",["Q4_K_M","Q6_K","Q8_0"])]
out=[]
for repo,rev,family,quants in SPECS:
 tree=json.loads(read(f"/api/models/{repo}/tree/{rev}?recursive=true"))
 for q in quants:
  files=[]
  for f in tree:
   path=f["path"]
   if f["type"]!="file" or not re.search(r"-"+re.escape(q)+r"(?:-\d+-of-\d+)?\.gguf$",path):continue
   if path.startswith(("mmproj","mtp")):continue
   files.append(dict(name=path,bytes=f["size"],sha256=f["lfs"]["oid"]))
  assert files
  sources=[dict(id="modelscope",displayName="魔搭",region="mainlandChina",trust="candidate",layout={"modelScope":dict(repo=repo,revision="master")},verifiedNote="ModelScope path; verify every file against pinned upstream hash.")]
  for id,host,region in [("hf-mirror","hf-mirror.com","mainlandChina"),("huggingface","huggingface.co","global")]:
   sources.append(dict(id=id,displayName=host,region=region,trust="candidate",layout={"huggingFace":dict(host=host,repo=repo,revision=rev)},verifiedNote="Pinned source metadata."))
  size=sum(f["bytes"] for f in files)
  out.append(dict(id="gguf-"+family.lower().replace(" ","-")+"-"+q.lower().replace("_","-"),displayName=family+"（"+q+"）",version=rev[:12],role="languageModel",license="See upstream model card",baseModelLicense="See upstream model license",residentBytes=int(size*1.1+400_000_000),kvBytesPerToken=131072,contextTokens=8192,maxAutonomy=0,autonomySource="Unbenchmarked GGUF chat candidate",sources=sources,files=sorted(files,key=lambda f:f["name"]),desktopCategory="chat",desktopEngine="gguf",desktopFamily=family,desktopQuant=q))
  print(family,q,size,flush=True)
(ROOT/"apps/MacDesktop/Resources/desktop-gguf-model-manifest.json").write_text(json.dumps(dict(schemaVersion=1,manifestVersion="desktop-gguf-1",generatedAt=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),artifacts=out),indent=2,ensure_ascii=False)+"\n")
