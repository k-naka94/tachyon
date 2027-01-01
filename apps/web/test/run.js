// Runs the real page in Chrome against the real core. First: sh apps/web/build.sh, and
// cargo build --release -p tachyon-bridge --example drive. Then: node apps/web/test/everyday.js
const {chromium}=require('playwright');
const {spawn}=require('child_process'),fs=require('fs'),path=require('path'),crypto=require('crypto'),http=require('http');
const sleep=ms=>new Promise(r=>setTimeout(r,ms)),sha=b=>crypto.createHash('sha256').update(b).digest('hex');
const root=fs.mkdtempSync(require('os').tmpdir()+'/tachyon-web-'),repo=path.join(__dirname,'../../..'),site='http://localhost:8099';
const ok=(c,w)=>{console.log((c?'ok  ':'FAIL ')+w);if(!c)process.exitCode=1};
function serve(from={dir:repo+'/build/web'}){const T={html:'text/html',js:'text/javascript',css:'text/css',png:'image/png',wav:'audio/wav',webmanifest:'application/manifest+json'};
 return http.createServer((q,s)=>{let f=q.url.replace(/[?#].*/,'').replace('/tachyon/app/','/');if(f.endsWith('/'))f+='index.html';const p=path.join(from.dir,f);if(!fs.existsSync(p)){s.writeHead(404);return s.end()}s.writeHead(200,{'content-type':T[p.split('.').pop()]||'text/plain'});s.end(fs.readFileSync(p))}).listen(8099)}
class Desk{constructor(name,port,extra={}){this.name=name;this.ev=[];this.cfg={settings:root+'/'+name+'/set',folder:root+'/'+name+'/in',name,port,wait:6,own_discovery:true,phones:true,site,...extra};this.boot()}
 boot(){this.p=spawn(repo+'/target/release/examples/drive');this.p.stdin.write(JSON.stringify(this.cfg)+'\n');let b='';this.p.stdout.on('data',d=>{b+=d;let i;while((i=b.indexOf('\n'))>=0){const e=JSON.parse(b.slice(0,i));b=b.slice(i+1);this.ev.push(e);if(this.auto!==undefined&&e.is==='offer')this.do({do:'answer',offer:e.offer,accept:this.auto})}});this.p.stderr.on('data',d=>console.log(this.name,String(d)))}
 do(c){this.p.stdin.write(JSON.stringify(c)+'\n')}
 async see(is,f=()=>true,ms=15000){const end=Date.now()+ms;while(Date.now()<end){const i=this.ev.findIndex(e=>e.is===is&&f(e));if(i>=0){const e=this.ev[i];this.ev.splice(0,i+1);return e}await sleep(30)}throw Error(this.name+' never said '+is+'; last '+JSON.stringify(this.ev.slice(-4)))}
 kill(){this.p.stdin.end();this.p.kill()}}
module.exports={repo,chromium,sleep,sha,root,site,ok,serve,Desk,fs,path};
