import { spawn, execFile } from 'node:child_process';
import { promises as fs } from 'node:fs';
import { dirname, join } from 'node:path';
import { randomUUID } from 'node:crypto';
import {fileURLToPath} from 'node:url';
import { tmpdir } from 'node:os';
import { promisify } from 'node:util';
const runFile = promisify(execFile);
const here = dirname(fileURLToPath(import.meta.url));
const cli = join(here,'publisher-runtime/node_modules/wrangler/wrangler-dist/cli.js');
const emit = obj => console.log(JSON.stringify(obj));
const step = message => emit({step:message});
const support = process.argv[2];
const tmp = await fs.mkdtemp(join(tmpdir(),'liveqr-cloud-'));
const env = {PATH:dirname(process.execPath)+':/usr/bin:/bin:/usr/sbin:/sbin',HOME:tmp,
    XDG_CONFIG_HOME:tmp, WRANGLER_HOME:join(tmp,'wrangler'), WRANGLER_LOG_PATH:join(tmp,'helper.log'),
    CLOUDFLARE_AUTH_USE_KEYRING:'false',WRANGLER_SEND_METRICS:'false',CI:'true',NO_COLOR:'1',LANG:'en_US.UTF-8'};
let child;
let stopped=false;
process.on('SIGTERM',async()=>{ stopped=true; child?.kill(); await fs.rm(tmp,{recursive:true,force:true});process.exit(1); });
function invoke(args, extra={}) {
    return new Promise((resolve,reject)=>{
        const proc=spawn(process.execPath,[cli,...args],{env:{...env,...extra},cwd:tmp,stdio:['ignore','pipe','pipe']});
        child=proc;
        let out='',err='';
        proc.stdout.on('data',b=>{out=(out+b).slice(-64000)});
        proc.stderr.on('data',b=>{err=(err+b).slice(-16000)});
        const timer=setTimeout(()=>proc.kill(),args[0]==='login' ? 300000 : 180000);
        proc.on('error',e=>{clearTimeout(timer);reject(e)});
        proc.on('close',code=>{
            clearTimeout(timer);
            if(code===0) return resolve(out);
            const cause=out+' '+err;
            if (/EADDRINUSE/.test(cause)) return reject(Error('登录窗口正被占用，请稍后重试。'));
            if (/denied|cancel|timed out|timeout/i.test(cause) || args[0]==='login') return reject(Error('登录未完成。请在浏览器中允许授权，再重试。'));
            const apiCode=cause.match(/\[code:\s*(\d+)\]/i)?.[1];
            const error = Error(args[0] === 'deploy'
                ? 'Cloudflare 部署失败。请检查账号权限和网络后重试。'
                : 'Cloudflare 授权失败。请检查账号权限和网络后重试。');
            error.apiCode = apiCode;
            reject(error);
        });
    });
}
async function passwordInput(){
    let data='';
    for await(const b of process.stdin)data+=b;
    try {return JSON.parse(data)}
    catch {throw Error('本机连接信息无效。')}
}
async function saveAccount(path,id) {
    const temporary=path+'.'+randomUUID()+'.tmp';
    try {
        await fs.writeFile(temporary,JSON.stringify({id}),{mode:0o600,flag:'wx'});
        await fs.rename(temporary,path);
    } finally {
        await fs.rm(temporary,{force:true});
    }
}
function writeConfig(dir,name,db){
    const cfg={name,main:'./index.js',compatibility_date:'2025-03-10',workers_dev:true,
        d1_databases:[{binding:'DB',database_name:name,database_id:db}],
        assets:{directory:'./dist',binding:'ASSETS'}};
    return fs.writeFile(join(dir,'wrangler.json'),JSON.stringify(cfg),{mode:0o600});
}
try {
    const {password,instance,dryRun,updateURL,accountPrompt}=await passwordInput();
    if (!/^[a-f0-9]{16}$/.test(instance) || typeof password!=='string' || password.length<32) throw Error('本机连接信息无效。');
    const name='liveqr-'+instance;
    const project=join(tmp,'web');
    await fs.cp(join(here,'Web'),project,{recursive:true});
    const secrets=join(tmp,'secrets.json');
    await fs.writeFile(secrets,JSON.stringify({PASSWORD:password}),{mode:0o600});
    if(dryRun){
        await writeConfig(project,name,'00000000-0000-0000-0000-000000000000');
        await invoke(['deploy','--config',join(project,'wrangler.json'),'--dry-run','--secrets-file',secrets]);
        emit({dryRun:true});
    } else {
        step('请在浏览器登录 Cloudflare 并允许授权…');
        await invoke(['login','--browser','--scopes','account:read','user:read','workers_scripts:write','d1:write']);
        const response=await invoke(['auth','token','--json']);
        let auth;
        try { auth=JSON.parse(response) }
        catch { throw Error('未取得本次登录授权。') }
        if(auth?.type!=='oauth'||!auth.token) throw Error('未取得本次登录授权。');
        async function api(path,method='GET',body) {
            const r=await fetch('https://api.cloudflare.com/client/v4'+path,{method,redirect:'error',signal:AbortSignal.timeout(25000),
                headers:{Authorization:'Bearer '+auth.token,'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined});
            const obj=await r.json();
            if(!r.ok||!obj.success){
                const e=Error(obj.errors?.[0]?.message||'Cloudflare 请求失败');e.code=obj.errors?.[0]?.code;e.status=r.status;throw e;
            }
            return obj.result;
        }
        const statePath=join(support,'cloud-account-'+instance+'.json');
        let saved;
        try{saved=JSON.parse(await fs.readFile(statePath,'utf8'))}catch(e){if(e.code!=='ENOENT')throw e}
        if(updateURL && !saved?.id)throw Error('找不到原部署的账号记录，已停止更新。');
        step('正在确认账号…');
        const accounts=await api('/accounts?per_page=50');
        if(!accounts.length)throw Error('账号下没有可用的 Cloudflare 工作区。');
        let account=accounts.find(a=>a.id===saved?.id);
        if(saved&&!account)throw Error('请登录上次部署服务时使用的 Cloudflare 账号。');
        if(!account&&accounts.length===1)account=accounts[0];
        if(!account){
            const opts=accounts.map(a=>a.name+' ('+a.id.slice(-6)+')');
            const script='on run argv\nset chosen to choose from list (items 2 thru -1 of argv) with prompt (item 1 of argv)\nif chosen is false then return ""\nreturn item 1 of chosen\nend run';
            const {stdout}=await runFile('/usr/bin/osascript',['-e',script,accountPrompt||'选择用于发布二维码的 Cloudflare 账号',...opts]);
            account=accounts[opts.indexOf(stdout.trim())];
            if(!account)throw Error('已取消选择账号。');
        }
        if(!saved)await saveAccount(statePath,account.id);
        const root='/accounts/'+account.id;
        step('正在准备固定网址…');
        let sub;
        try {sub=await api(root+'/workers/subdomain')}
        catch(e){
            if(updateURL || e.code!==10007)throw e;
            sub=await api(root+'/workers/subdomain','PUT',{subdomain:'qr-'+instance});
        }
        if(!sub?.subdomain)throw Error('请在 Cloudflare 控制台完成 Workers 首次开通，再重试。');
        const url='https://'+name+'.'+sub.subdomain+'.workers.dev';
        if(updateURL && url!==updateURL)throw Error('当前账号与原固定网址不匹配。');
        step('正在准备二维码存储空间…');
        const existing=await api(root+'/d1/database?name='+name);
        let db=existing.find(d=>d.name===name);
        if(updateURL && !db)throw Error('原数据库不存在，已停止更新。');
        if(!db)db=await api(root+'/d1/database','POST',{name});
        if(!db.uuid)throw Error('数据库未就绪，请重试。');
        await writeConfig(project,name,db.uuid);
        let exists=true;
        try{
            const settings=await api(root+'/workers/scripts/'+name+'/settings');
            if(!settings.bindings?.some(b=>b.type==='d1' && b.name==='DB' && (b.id ?? b.database_id)===db.uuid))
                throw Error('服务实际使用的数据库与预期不符，已停止更新。');
        }
        catch(e){if(e.status!==404 && e.code!==10007)throw e;exists=false}
        if(updateURL && !exists)throw Error('原固定网址对应的服务不存在，已停止更新。');
        if(updateURL){
            step('正在更新固定网页…');
            await invoke(['deploy','--config',join(project,'wrangler.json'),'--keep-vars'],{CLOUDFLARE_ACCOUNT_ID:account.id,CLOUDFLARE_API_TOKEN:auth.token});
        } else if(!exists){
            step('正在发布固定网页…');
            await invoke(['deploy','--config',join(project,'wrangler.json'),'--secrets-file',secrets],{CLOUDFLARE_ACCOUNT_ID:account.id,CLOUDFLARE_API_TOKEN:auth.token});
        }
        // Also recovers a first deployment interrupted after upload but before the route was enabled.
        await api(root+'/workers/scripts/'+name+'/subdomain','POST',{enabled:true});
        emit({url});
    }
} catch(e) {if(!stopped)emit({error:String(e.message).slice(0,450),apiCode:e.apiCode});process.exitCode=1}
finally {await fs.rm(tmp,{recursive:true,force:true})}
