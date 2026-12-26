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

by={}
for p in js:
  t=open(p,encoding="utf-8",errors="ignore").read()
  for m in re.finditer(r'defaultMessage:"((?:[^"\\]|\\.){1,60})",id:"([^"]+)"',t): by.setdefault(m.group(2),(m.group(1),set()))[1].add(os.path.relpath(p,res)[-60:])
print("messages in JS:",len(by))
for k,(v,f) in sorted(by.items(),key=lambda x:x[1][0]):
  if re.search(r"\b(stop|interrupt|working|thinking|responding|generating)\b",v,re.I) and len(v)<44: print(repr(v),"|",repr(tr["ko"].get(k)),"|",sorted(f)[0])
print("== raw hits")
for w in ("Stop response","stop-button","Stop Claude","Interrupt","epitaxy","ccd-stop","chat-stop"):
  n=0
  for p in js:
    t=open(p,encoding="utf-8",errors="ignore").read()
    for m in re.finditer(re.escape(w),t):
      n+=1
      if n<=3: print(w,"::",os.path.basename(p),t[max(0,m.start()-110):m.end()+90].replace("\n"," "))
  print(w,"total",n)
