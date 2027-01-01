const {repo,chromium,sleep,sha,root,site,ok,serve,Desk,fs,path}=require('./run.js');
(async()=>{const srv=serve(),d=new Desk('Fedora',47830);await d.see('ready');
const udp=()=>['/proc/net/udp6','/proc/net/udp'].some(f=>fs.existsSync(f)&&fs.readFileSync(f,'utf8').includes(':'+(47830).toString(16).toUpperCase()));
await sleep(300);ok(!udp(),'the door is shut before any phone is paired');
const b=await chromium.launch({executablePath:'/usr/bin/google-chrome',args:['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader','--autoplay-policy=no-user-gesture-required']});
const c=await b.newContext({viewport:{width:390,height:800},deviceScaleFactor:1,acceptDownloads:true,permissions:['clipboard-read','clipboard-write']}),p=await c.newPage();
p.on('pageerror',e=>console.log('PAGE',e.stack));p.on('console',m=>{if(m.type()!=='log'&&!/GPU stall|GL Driver/.test(m.text()))console.log('CON',m.text())});
await p.goto(site+'/tachyon/app/');await sleep(1500);await p.screenshot({path:root+'/s1-welcome.png'});
d.do({do:'invite_phone'});const inv=await d.see('invite');ok(inv.rows.length===inv.rows[0].length&&inv.link.startsWith(site+'/tachyon/app/#'),'shows a code');
await sleep(300);ok(udp(),'the door opens for the code');
await p.goto(inv.link);await p.reload();await p.click('#welcome button.main');await d.see('paired');ok(true,'pairs');
await d.see('devices',e=>e.paired.some(x=>x.near&&x.phone));ok(true,'the computer sees the phone is there');
const dir=root+'/src';fs.mkdirSync(dir);const mk=(n,s)=>{const f=dir+'/'+n;fs.writeFileSync(f,require('crypto').randomBytes(s));return f};
const pics=fs.readdirSync(repo+'/apps/linux/icons').filter(n=>n.endsWith('.png')).slice(0,3).map(n=>{fs.copyFileSync(repo+'/apps/linux/icons/'+n,dir+'/'+n);return dir+'/'+n});
const files=[...pics,mk('a.zip',5_300_000),mk('empty.md',0),mk('b.md',900)];fs.writeFileSync(dir+'/notes.txt','hi');
await p.setInputFiles('#files',files);await sleep(2500);await p.screenshot({path:root+'/s2-orbit.png'});
// decline
await p.click('#send');const o=await d.see('offer');await sleep(1500);await p.screenshot({path:root+'/s3-waiting.png'});ok(!fs.readdirSync(d.cfg.folder).length,'nothing is saved before accepting');
d.do({do:'answer',offer:o.offer,accept:false});await p.waitForFunction(()=>/declined/.test(document.querySelector('#title').textContent));await sleep(2500);ok(await p.evaluate(()=>!document.querySelector('#send').disabled),'declined: everything is back');
// accept
await p.click('#send');const o2=await d.see('offer');ok(o2.files===6&&o2.bytes===files.reduce((n,f)=>n+fs.statSync(f).size,0),'the offer says what it is');d.do({do:'answer',offer:o2.offer,accept:true});const rec=await d.see('received');
ok(files.every(f=>sha(fs.readFileSync(f))===sha(fs.readFileSync(d.cfg.folder+'/'+path.basename(f)))),'six files arrive unchanged');
await p.waitForFunction(()=>/all on/.test(document.querySelector('#title').textContent));ok(true,'and the phone says so');
// duplicates
await p.setInputFiles('#files',[pics[0]]);await sleep(800);d.auto=true;await p.click('#send');await d.see('received');ok(fs.readdirSync(d.cfg.folder).filter(n=>n.startsWith(path.basename(pics[0],'.png'))).length===2,'never replaces a file');d.auto=undefined;await sleep(600);
// to the phone
const ph=(()=>{return d.ev})();const id=JSON.parse(fs.readFileSync(d.cfg.settings+'/phones.json'))[0].id;
d.do({do:'send',to:id,paths:[files[3]]});await p.waitForSelector('#offer[open]');await p.screenshot({path:root+'/s4-offer.png'});await p.click('#offer .no');ok((await d.see('not_sent')).why==='declined','the phone can decline');
d.do({do:'send',to:id,paths:files});await p.waitForSelector('#offer[open]');await p.click('#offer .yes');await d.see('sent');await p.waitForSelector('#got:not([hidden])');await sleep(2500);await p.screenshot({path:root+'/s5-received.png'});
const got=[];p.on('download',x=>got.push(x));await p.evaluate(()=>{navigator.canShare=undefined});await p.click('#save');await sleep(2000);
let same=true;for(const x of got){const q=await x.path();same&&=sha(fs.readFileSync(q))===sha(fs.readFileSync(dir+'/'+x.suggestedFilename()))}ok(got.length===6&&same,`the phone gets six files unchanged (${got.length})`);
await p.click('#tidy');await sleep(300);ok(await p.evaluate(async()=>{const r=await navigator.storage.getDirectory(),i=await r.getDirectoryHandle('tachyon-inbox');let n=0;for await(const _ of i.keys())n++;return n===0}),'Done clears them from the phone');
// no answer
d.do({do:'send',to:id,paths:[files[5]]});await p.waitForSelector('#offer[open]');ok((await d.see('not_sent',()=>true,12000)).why==='no_answer','gives up when nobody answers');await p.waitForSelector('#offer:not([open])',{state:'attached'});ok(true,'and the question goes away');
// cancel on phone
await p.setInputFiles('#files',[files[5]]);await sleep(800);await p.click('#send');await d.see('offer');await p.click('#stop');await d.see('withdrawn');ok(true,'cancelling takes the question back');await sleep(1800);
// preview, swap, note
await p.evaluate(()=>navigator.clipboard.writeText('See you at eight'));await p.click('#paste');await sleep(1500);
await p.screenshot({path:root+'/s6.png'});
await c.close();await d.see('devices',e=>e.paired.every(x=>!x.near),20000);ok(true,'the computer notices when the phone closes');
d.do({do:'forget',id});await sleep(900);ok(!udp(),'the door shuts when the last phone is forgotten');
await b.close();d.kill();srv.close();process.exit()})().catch(e=>{console.log('FAIL',e.stack);process.exit(1)});
