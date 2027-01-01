const {chromium,sleep,sha,root,site,ok,serve,Desk,fs,path}=require('./run.js');const dgram=require('dgram'),crypto=require('crypto');
// A UDP relay that can go silent, standing in for bad Wi-Fi.
class Relay{constructor(port,to){this.on=true;this.map=new Map();this.s=dgram.createSocket('udp4');this.s.bind(port);this.s.on('message',(m,r)=>{if(!this.on)return;const k=r.port;let o=this.map.get(k);if(!o){o=dgram.createSocket('udp4');o.on('message',b=>{this.n=(this.n||0)+b.length;if(this.on)this.s.send(b,r.port,r.address)});this.map.set(k,o)}this.up=(this.up||0)+m.length;o.send(m,to,'127.0.0.1')})}}
(async()=>{const srv=serve(),d=new Desk('Fedora',47831);await d.see('ready');const relay=new Relay(47832,47831);
const b=await chromium.launch({executablePath:'/usr/bin/google-chrome',args:['--no-sandbox']});
const c=await b.newContext({viewport:{width:390,height:800}}),p=await c.newPage();p.on('pageerror',e=>console.log('PAGE',e.stack));
d.do({do:'invite_phone'});let inv=await d.see('invite');const link=inv.link.replace(/#[^/]+\/47831/,'#127.0.0.1/47832');
await p.goto(link);await p.click('#welcome button.main');await d.see('paired');await d.see('devices',e=>e.paired.some(x=>x.near));
await sleep(500);ok(await p.evaluate(()=>!JSON.parse(localStorage.computers)[0].key),'no secrets in plain storage');
await p.evaluate(()=>{const c=JSON.parse(localStorage.computers);});
const dir=root+'/src';fs.mkdirSync(dir);const big=dir+'/big.bin',data=crypto.randomBytes(150_000_000);fs.writeFileSync(big,data);
d.auto=true;await p.setInputFiles('#files',[big]);await sleep(600);
relay.up=0;await p.click('#send');while(relay.up<40e6)await sleep(5);relay.on=false;const t=Date.now();
await p.waitForFunction(()=>/Lost/.test(document.querySelector('#title').textContent),null,{timeout:20000});ok(true,`phone says it lost the connection after ${((Date.now()-t)/1000).toFixed(1)} s`);
await sleep(7000);const offers=d.ev.filter(e=>e.is==='offer').length;relay.up=0;relay.on=true;
await d.see('received',()=>true,90000);ok(sha(fs.readFileSync(d.cfg.folder+'/big.bin'))===sha(data),`sending resumes and arrives intact, ${(relay.up/1e6|0)} MB after the break`);
ok(d.ev.filter(e=>e.is==='offer').length===0,'without asking again');await sleep(1500);ok(/all on/.test(await p.textContent('#title')),'phone says done');
// the other way
const id=JSON.parse(fs.readFileSync(d.cfg.settings+'/phones.json'))[0].id;relay.n=0;d.ev=[];d.do({do:'send',to:id,paths:[big]});await p.waitForSelector('#offer[open]');await p.click('#offer .yes');
while(relay.n<40e6)await sleep(5);relay.on=false;await d.see('stalled',()=>true,12000).catch(()=>0);await p.waitForFunction(()=>/Lost/.test(document.querySelector('#title').textContent),null,{timeout:20000});ok(true,'phone notices while receiving');
await sleep(7000);relay.n=0;relay.on=true;await d.see('sent',()=>true,90000);ok(relay.n<340e6,`receiving resumes, ${(relay.n/1e6|0)} MB after the break`);
await p.waitForSelector('#got:not([hidden])');const h=await p.evaluate(async()=>{const i=await(await navigator.storage.getDirectory()).getDirectoryHandle('tachyon-inbox');for await(const f of i.values()){const x=await f.getFile();return [x.size,Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',await x.arrayBuffer())),b=>b.toString(16).padStart(2,'0')).join('')]}});ok(h[1]===sha(data),'and arrives intact');
// the computer restarts
d.kill();await sleep(800);d.ev=[];d.boot();await d.see('devices',e=>e.paired.some(x=>x.near),30000);ok(true,'phone comes back by itself after the computer restarts');
// strangers
const c2=await b.newContext(),q=await c2.newPage();await q.goto(site+'/tachyon/app/');
const un=x=>Buffer.from(x,'base64url').toString('hex'),hash=un(link.split('/').pop());
const knock=(path,body)=>q.evaluate(async([hash,path,body])=>{const wt=new WebTransport('https://127.0.0.1:47831'+path,{serverCertificateHashes:[{algorithm:'sha-256',value:new Uint8Array(hash.match(/../g).map(x=>parseInt(x,16)))}]});wt.closed.catch(()=>{});try{await wt.ready}catch{return 'refused'}
 const s=await wt.createBidirectionalStream(),w=s.writable.getWriter();const b=Uint8Array.from(body);await w.write(b).catch(()=>{});const r=s.readable.getReader();const t=Date.now();let n=0;try{for(;;){const{done,value}=await Promise.race([r.read(),new Promise((_,x)=>setTimeout(()=>x(Error('quiet')),14000))]);if(done)break;n+=value.length}}catch(e){return `closed after ${((Date.now()-t)/1000).toFixed(0)}s, ${n} bytes, ${e.message}`}return 'ended '+n},[hash,path,[...body]]);
ok(await knock('/else',[])==='refused','a wrong address is refused');
console.log('   offers straight away:',await knock('/tachyon/1',[0,0,0,0]),'|',await knock('/tachyon/1',[255,255,255,255,1,2,3]),'|',await knock('/tachyon/1',[]));
const wrong=await q.evaluate(async([h,tok])=>{const m=await import('/tachyon/app/wire.js');try{await m.Computer.pair({at:'127.0.0.1',port:47831,token:tok,certs:[h]},'x');return 'paired'}catch(e){return e.constructor.name}},[hash,un(link.split('/').at(-2))]);ok(wrong==='NotPaired','a used code pairs nobody else');
d.do({do:'invite_phone'});await d.see('invite');const guess=await q.evaluate(async h=>{const m=await import('/tachyon/app/wire.js');try{await m.Computer.pair({at:'127.0.0.1',port:47831,token:'0'.repeat(32),certs:[h]},'x');return 'paired'}catch(e){return e.constructor.name}},hash);ok(guess==='NotPaired','a guessed code pairs nobody');
ok(JSON.parse(fs.readFileSync(d.cfg.settings+'/phones.json')).length===1,'still one phone');
http=require('http').createServer((a,s)=>{s.setHeader('content-type','text/html');s.end('x')}).listen(8098);const e=await c2.newPage();await e.goto('http://localhost:8098/');
const other=await e.evaluate(async h=>{const wt=new WebTransport('https://127.0.0.1:47831/tachyon/1',{serverCertificateHashes:[{algorithm:'sha-256',value:new Uint8Array(h.match(/../g).map(x=>parseInt(x,16)))}]});wt.closed.catch(()=>{});try{await wt.ready;return 'in'}catch{return 'refused'}},hash);ok(other==='refused','pages from other websites are refused');
await b.close();d.kill();process.exit()})().catch(e=>{console.log('FAIL',e.stack);process.exit(1)});
