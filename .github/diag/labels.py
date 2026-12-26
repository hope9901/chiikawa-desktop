# Prints the accessible names the Claude desktop UI uses for its stop / interrupt controls.
import json,os,re,subprocess,sys
root=sys.argv[1]; res=os.path.join(root,"Contents/Resources")
print("bundle id:",subprocess.run(["defaults","read",os.path.join(root,"Contents/Info"),"CFBundleIdentifier"],capture_output=True,text=True).stdout.strip(),
      "version:",subprocess.run(["defaults","read",os.path.join(root,"Contents/Info"),"CFBundleShortVersionString"],capture_output=True,text=True).stdout.strip())
print("top:",sorted(os.listdir(res))[:60])
subprocess.run(["npx","--yes","@electron/asar@3.2.13","extract",os.path.join(res,"app.asar"),"asar"],stdout=subprocess.DEVNULL)
en={},{}; js=[]; tr={"en":{},"ko":{}}
for base in (res,"asar"):
  for d,_,fs in os.walk(base):
    if "node_modules" in d: continue
    for f in fs:
      p=os.path.join(d,f)
      if f.endswith((".js",".mjs")): js.append(p)
      elif f.endswith(".json") and re.match(r"(en|ko)([-_]\w+)?(\.\w+)*\.json$",f):
        try: j=json.load(open(p,encoding="utf-8"))
        except Exception: continue
        n=0
        for k,v in j.items():
          v=v if isinstance(v,str) else (v.get("defaultMessage") or v.get("message") if isinstance(v,dict) else None)
          if isinstance(v,str): tr[f[:2]][k]=v; n+=1
        print("i18n",os.path.relpath(p,base),n)
pat=re.compile(r"^(stop|interrupt|pause|cancel)\b.{0,28}$",re.I)
print("== short en strings about stopping, with ko")
for k,v in sorted(tr["en"].items(),key=lambda x:x[1].lower()):
  if pat.match(v): print(repr(v),"|",repr(tr["ko"].get(k)))
print("== aria-label uses in JS (",len(js),"files )")
seen=set()
for p in js:
  s=open(p,encoding="utf-8",errors="ignore").read()
  for m in re.finditer(r'.{0,140}(?:aria-label|ariaLabel|label)"?:.{0,60}?defaultMessage:"((?:Stop|Interrupt)[^"]{0,30})".{0,120}',s):
    t=(m.group(1)); c=m.group(0)
    if (t,c[:60]) in seen: continue
    seen.add((t,c[:60])); print("-",t,"::",c[:330].replace("\n"," "))
  for m in re.finditer(r'data-testid"?:\s*"([^"]*(?:stop|interrupt)[^"]*)"',s): 
    if m.group(1) not in seen: seen.add(m.group(1)); print("testid",m.group(1))
