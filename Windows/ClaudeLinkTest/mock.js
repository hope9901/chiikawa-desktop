// Mock Anthropic API (port 48001) + mock Chiikawa bridge (port 47621 unless NO_BRIDGE)
const http=require('http'),fs=require('fs');const log=m=>fs.appendFileSync(process.env.LOG||'events.log',m+'\n');
const sse=(res,ev)=>res.write(`event: ${ev.type}\ndata: ${JSON.stringify(ev)}\n\n`);
http.createServer((q,r)=>{let b='';q.on('data',d=>b+=d);q.on('end',()=>{
 if(!q.url.startsWith('/v1/messages')||q.url.includes('count_tokens')){r.setHeader('content-type','application/json');return r.end(q.url.includes('count')?'{"input_tokens":1}':'{}');}
 let j={};try{j=JSON.parse(b)}catch{}
 const last=JSON.stringify((j.messages||[]).slice(-1));const tools=(j.tools||[]).map(t=>t.name);
 const done=last.includes('tool_result');const sh=tools.includes('Bash')?'Bash':tools.includes('PowerShell')?'PowerShell':null;
 const c=(!done&&sh)?{t:'tool_use',n:sh}:{t:'text'};
 const m={id:'msg_1',type:'message',role:'assistant',model:j.model||'x',content:[],stop_reason:null,stop_sequence:null,usage:{input_tokens:1,output_tokens:1}};
 if(!j.stream){r.setHeader('content-type','application/json');m.content=[{type:'text',text:'ok'}];m.stop_reason='end_turn';return r.end(JSON.stringify(m));}
 r.writeHead(200,{'content-type':'text/event-stream'});sse(r,{type:'message_start',message:m});
 if(c.t=='tool_use'){sse(r,{type:'content_block_start',index:0,content_block:{type:'tool_use',id:'toolu_1',name:c.n,input:{}}});
  sse(r,{type:'content_block_delta',index:0,delta:{type:'input_json_delta',partial_json:JSON.stringify({command:'echo hi',description:'say hi'})}});}
 else{sse(r,{type:'content_block_start',index:0,content_block:{type:'text',text:''}});sse(r,{type:'content_block_delta',index:0,delta:{type:'text_delta',text:'done'}});}
 sse(r,{type:'content_block_stop',index:0});sse(r,{type:'message_delta',delta:{stop_reason:c.t=='tool_use'?'tool_use':'end_turn',stop_sequence:null},usage:{output_tokens:1}});sse(r,{type:'message_stop'});r.end();
})}).listen(48001,'127.0.0.1');
if(!process.env.NO_BRIDGE)http.createServer((q,r)=>{let b='';q.on('data',d=>b+=d);q.on('end',()=>{log(`${q.method} ${q.url} ${b}`);r.setHeader('content-type','application/json');r.end('{"ok":true}')})}).listen(47621,'127.0.0.1');
