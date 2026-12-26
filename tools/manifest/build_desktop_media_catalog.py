"""Pin complete stable-diffusion.cpp packages, including shared encoders and VAEs.
Models are never marked tested based only on metadata. No weights downloaded here."""
import json, pathlib, concurrent.futures as cf, datetime, urllib.parse, hashlib, sys
from build_desktop_catalog import read
ROOT=pathlib.Path(__file__).resolve().parents[2]
# (HF repository, fixed revision, ModelScope repository, remote file)
Z="leejet/Z-Image-Turbo-GGUF"; ZR="c61c0e422dc8b541b7548cf33a4ef8302b0f8085"
T="unsloth/Qwen3-4B-Instruct-2507-GGUF"; TR="a06e946bb6b655725eafa393f4a9745d460374c9"
C="Comfy-Org/z_image_turbo"; CR="6fc90a3b1b653e935a0d175e260736de25b84df5"
H="unsloth/MiniMax-H3-GGUF"; HR="babc040eff0084465460ead58fdb8ec44296f8dd"
I="unsloth/MiniMax-H3-Image-GGUF"; IR="0d25c7349e007529691bbc0f4426b579fce7de01"
HC="Comfy-Org/MiniMax-H3-Image"; HCR="bacff39403ac8e4a4cb6e34d5a130455b3da3bf2"
P="PrunaAI/P-H3-Image-Comfy"; PR="177745a635feb2f0adf3db3693297cb63fea3dda"
W="QuantStack/Wan2.2-TI2V-5B-GGUF"; WR="57437632ddd08bdcbd1508c866aa22e126ed51d2"
U="city96/umt5-xxl-encoder-gguf"; UR="b535255bee98c2b0a59ea7c0ae2dcd0c6657b3b7"
Q="unsloth/Qwen-Image-2.1-Turbo-GGUF"; QR="bd53e520a64472adaff780da0b2f2d7eb1605e30"
QC="Comfy-Org/Qwen-Image-2.1"; QCR="aacf31a6d48e707f352ecba714cee0680da3479b"
QT="unsloth/Qwen3-VL-8B-Instruct-GGUF"; QTR="b93a7ee713758252c555be4210c00540df954dc2"
def part(repo,rev,path,ms=None):return (repo,rev,ms or repo,path)
def z(q):return {"--diffusion-model":part(Z,ZR,"z_image_turbo-"+q+".gguf"),"--llm":part(T,TR,"Qwen3-4B-Instruct-2507-Q4_K_M.gguf"),"--vae":part(C,CR,"split_files/vae/ae.safetensors","Comfy-Org/Z-Image-Turbo")}
def h(q):return {"--diffusion-model":part(H,HR,"minimax_h3_fl2va_pruned-"+q+".gguf"),"--llm":part(P,PR,"text_encoders/p-h3-image_text_encoder_int8_convrot.safetensors"),"--vae":part(H,HR,"vae/minimax_h3_video_vae_fp16.safetensors"),"--audio-vae":part(H,HR,"vae/minimax_h3_audio_vae_fp32.safetensors")}
def hi(q):return {"--diffusion-model":part(I,IR,"minimax_h3_image_pruned-"+q+".gguf"),"--llm":part(P,PR,"text_encoders/p-h3-image_text_encoder_int8_convrot.safetensors"),"--vae":part(HC,HCR,"vae/minimax_h3_image_vae_fp16.safetensors")}
def w(q):return {"--diffusion-model":part(W,WR,"Wan2.2-TI2V-5B-"+q+".gguf"),"--t5xxl":part(U,UR,"umt5-xxl-encoder-Q4_K_M.gguf"),"--vae":part(W,WR,"VAE/Wan2.2_VAE.safetensors")}
def qi(q):return {"--diffusion-model":part(Q,QR,"qwen-image-2.1-turbo-"+q+".gguf"),"--llm":part(QT,QTR,"Qwen3-VL-8B-Instruct-UD-Q4_K_XL.gguf"),"--vae":part(QC,QCR,"vae/qwen_image_2.1_vae_bf16.safetensors")}
# Family, quantization, model parts, default sampler settings. Conservative
# desktop presets; the compact H3 text encoder is an approximation.
SPECS=[]
for q in ["Q2_K","Q3_K","Q4_K"]:SPECS.append(("Z-Image Turbo","image",q,z(q),["--cfg-scale","1","--steps","8"],512,512,0,0))
for q in ["Q2_K","Q4_K_M"]:SPECS.append(("Qwen-Image 2.1 Turbo","image",q,qi(q),["--cfg-scale","1","--steps","8","--sampling-method","euler","--sigmas","1.0,0.978453,0.95418,0.926626,0.89508,0.845148,0.704534,0.414568,0.0"],512,512,0,0))
for q in ["Q2_K","Q4_K_M"]:SPECS.append(("Wan2.2 TI2V 5B","video",q,w(q),["--cfg-scale","6","--steps","20","--sampling-method","euler","--flow-shift","3"],480,832,33,16))
for q in ["Q2_K","Q3_K"]:SPECS.append(("MiniMax H3","video",q,h(q),["--cfg-scale","1","--rng","cpu"],864,480,56,24))
for q in ["Q2_K","Q4_K_S"]:SPECS.append(("MiniMax H3 Image","image",q,hi(q),["--cfg-scale","1","--steps","6","--sampling-method","euler","--sigmas","minimax-h3-image"],512,512,0,0))
def metadata(pair):
 repo,rev=pair; tree=json.loads(read(f"/api/models/{repo}/tree/{rev}?recursive=true"))
 return {f["path"]:f for f in tree if f["type"]=="file"}
def main():
 pairs=sorted({(p[0],p[1]) for s in SPECS for p in s[3].values()})
 with cf.ThreadPoolExecutor(max_workers=8) as pool: trees=dict(zip(pairs,pool.map(metadata,pairs)))
 result=[]
 for name,cat,q,parts,args,width,height,frames,fps in SPECS:
  files=[]; urls={s:{} for s in ["modelscope","hf-mirror","huggingface"]}; opts={}
  for flag,(repo,rev,ms,path) in parts.items():
   f=trees[(repo,rev)][path]; size=f["size"]; sha=f["lfs"]["oid"]; assert len(sha)==64 and size==f["lfs"]["size"]
   local=flag[2:]+"/"+path.split("/")[-1]; opts[flag]=local
   files.append(dict(name=local,bytes=size,sha256=sha))
   urls["modelscope"][local]="https://modelscope.cn/api/v1/models/"+ms+"/repo?"+urllib.parse.urlencode({"Revision":"master","FilePath":path})
   for source,host in [("hf-mirror","hf-mirror.com"),("huggingface","huggingface.co")]:urls[source][local]=f"https://{host}/{repo}/resolve/{rev}/{urllib.parse.quote(path)}"
  sources=[dict(id=s,displayName={"modelscope":"魔搭 ModelScope","hf-mirror":"HF 镜像","huggingface":"Hugging Face"}[s],region="global" if s=="huggingface" else "mainlandChina",trust="candidate",layout={"mapped":{"urls":u}},verifiedNote="Pinned per-file SHA-256. ModelScope mirror bytes and mainland full transfers not verified.") for s,u in urls.items()]
  id="sd-"+name.lower().replace(" ","-")+"-"+q.lower().replace("_","-")
  version=hashlib.sha256(json.dumps(files,sort_keys=True).encode()).hexdigest()[:12]
  result.append(dict(id=id,displayName=name+"（"+q+"）",version=version,role="languageModel",license="See each upstream component model license",baseModelLicense="See upstream model license",residentBytes=sum(f["bytes"] for f in files),kvBytesPerToken=0,contextTokens=8192,maxAutonomy=0,autonomySource="Media generator; unbenchmarked",sources=sources,files=files,desktopCategory=cat,desktopEngine="sd",desktopFamily=name,desktopQuant=q,desktopRecipe=dict(components=opts,arguments=args,width=width,height=height,frames=frames,fps=fps)))
  print(id,round(sum(f["bytes"] for f in files)/1e9,2),flush=True)
 dst=ROOT/"apps/MacDesktop/Resources/desktop-media-model-manifest.json"
 dst.write_text(json.dumps(dict(schemaVersion=1,manifestVersion="desktop-media-1",generatedAt=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),artifacts=result),indent=2,ensure_ascii=False)+"\n")
 print("Saved",len(result),flush=True)
if __name__=="__main__":main()
