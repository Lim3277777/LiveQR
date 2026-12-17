// Local integration service. Reuse the real Worker with a disposable D1 adapter.
import { createServer } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import worker from '../../Resources/Web/index.js';
const db = new DatabaseSync(':memory:');
function prepare(sql,values=[]) {
  const stmt=db.prepare(sql);
  return {
    bind:(...args)=>prepare(sql,args),
    run:async()=>({meta:stmt.run(...values)}),
    all:async()=>({results:stmt.all(...values)}),
    first:async()=>stmt.get(...values) ?? null
  };
}
const env={DB:{prepare},PASSWORD:'fixture-only',ASSETS:{fetch:async()=>new Response('',{status:404})}};
const server=createServer(async(req,res)=>{
  try {
    const pending=[];
    const chunks=[];
    for await(const b of req) chunks.push(b);
    const url='http://127.0.0.1:'+server.address().port+req.url;
    if (!req.url.startsWith('/api/') && req.headers.cookie) throw Error('Cookie on public request');
    const result=await worker.fetch(new Request(url,{method:req.method,headers:req.headers,
      body:chunks.length?Buffer.concat(chunks):undefined}),env,{waitUntil:p=>pending.push(p)});
    await Promise.all(pending);
    res.writeHead(result.status,Object.fromEntries(result.headers));
    res.end(Buffer.from(await result.arrayBuffer()));
  } catch(e) {console.error(e.message);res.writeHead(500);res.end();}
});
server.listen(0,'127.0.0.1',()=>console.log('http://127.0.0.1:'+server.address().port));
