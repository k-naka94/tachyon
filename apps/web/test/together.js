// Several phones and several computers at once: one code for all, one app for two computers, and one send to both.
const {repo,chromium,sleep,sha,root,site,ok,serve,Desk,fs}=require('./run.js');
const {execFileSync}=require('child_process');
const UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1';
const chrome=(...more)=>chromium.launch({executablePath:fs.existsSync('/usr/bin/google-chrome')?'/usr/bin/google-chrome':undefined,args:['--no-sandbox','--no-proxy-server',...more]});
(async()=>{serve();const b=await chrome(),mac=new Desk('Mac',47841,{wait:40}),mom=new Desk('Mom',47842,{wait:40});
const invite=async d=>{d.do({do:'invite_phone'});return d.see('invite')};
const phone=async(br,link,name)=>{const c=await br.newContext({userAgent:UA,viewport:{width:390,height:844},acceptDownloads:true});await c.addInitScript(n=>{Object.defineProperty(navigator,'standalone',{value:true});if(n&&!localStorage.getItem('name'))localStorage.setItem('name',n)},name);const p=await c.newPage();if(process.env.LOUD)p.on('console',m=>console.log('page',m.text()));await p.goto(link);return p};
const card=p=>p.evaluate(()=>document.querySelector('#welcome').open?document.querySelector('#welcome h2').textContent:'');
const ready=async p=>{for(let i=0;i<80;i++){if(!await card(p)&&await p.evaluate(()=>!document.querySelector('#send').textContent.startsWith('Pair')))return true;await sleep(100)}return false};
const people=d=>d.ev.filter(e=>e.is==='devices').at(-1)?.paired??[];
// Four phones load the same code at the same moment.
let code=(await invite(mac)).link;
const four=await Promise.all(['Ann','Ben','Cat',''].map(n=>phone(b,code,n)));
ok((await Promise.all(four.map(ready))).every(Boolean),'four phones pair with one code at the same moment');await sleep(600);
ok(JSON.stringify(people(mac).map(p=>p.name).sort()).replace(/"[A-Z][a-z]+ iPhone"/,'"a color"')==='["Ann","Ben","Cat","a color"]'&&people(mac).every(p=>p.near),'the computer lists all four, each with its own name');
const wears=p=>p.evaluate(()=>({word:document.querySelector('#me').textContent,tint:getComputedStyle(document.documentElement).getPropertyValue('--you')}));
const worn=await Promise.all(four.map(wears)),told=people(mac).map(p=>p.color+p.tint).sort();
ok(new Set(worn.map(w=>w.word)).size===4&&JSON.stringify(worn.map(w=>w.word+w.tint).sort())===JSON.stringify(told),'each phone wears its own color, the one the computer shows: '+worn.map(w=>w.word).join(', '));
// A newer code, and closing the panel, don't shut out someone still adding the app.
const early=(await invite(mac)).link;await invite(mac);mac.do({do:'end_invite'});await sleep(200);
const late=await phone(b,early,'Dee');ok(await ready(late),'an earlier code still works after a new one was shown and the window was closed');
// A made-up code is still refused, and so is one from another computer.
const bad=await phone(b,early.replace(/\/[^/]+\/([^/]+)$/,'/AAAAAAAAAAAAAAAAAAAAAA/$1'));await bad.waitForFunction(()=>/run out/.test(document.querySelector('#welcome h2').textContent),null,{timeout:15000});ok(true,'a made-up code is refused');await bad.context().close();
ok(people(mac).length===5,'and nothing was added for it');
// The computer sends to all five at once.
const photo=root+'/photo.jpg';fs.writeFileSync(photo,require('crypto').randomBytes(5e6));mac.ev.length=0;
const all=[...four,late];mac.do({do:'send',to:people(mac).length?people(mac).map(p=>p.id):(mac.do({do:'forget',id:'0'.repeat(64)}),await mac.see('devices')).paired.map(p=>p.id),paths:[photo]});
await Promise.all(all.map(p=>p.waitForSelector('#offer[open]')));await Promise.all(all.map((p,i)=>p.evaluate(s=>document.querySelector(s).click(),i===2?'#offer .no':'#offer .yes')));
let end=await mac.see('not_sent');ok(end.why==='some'&&end.missing.length===1&&/^[\w ]+, [\w ]+ and 2 others got it\. Cat declined\./.test(end.text),'five phones at once: '+end.text);
ok((await Promise.all([0,1,3,4].map(i=>all[i].waitForFunction(()=>!document.querySelector('#got').hidden).then(()=>1)))).length===4,'the four who accepted have the photo');
mac.do({do:'send',to:end.missing,paths:[photo]});await four[2].waitForSelector('#offer[open]');await four[2].click('#offer .yes');await mac.see('sent');ok(true,'sending again reaches only the one who missed it');
await b.close(); // Without a graphics card, many open pages slow everything down.
// One phone app adds a second computer with its camera.
const second=await invite(mom);fs.writeFileSync(root+'/rows.json',JSON.stringify(second.rows));
execFileSync('python3',[repo+'/apps/web/test/code.py',root+'/rows.json',root+'/code.mjpeg']);
const cam=await chrome('--use-fake-ui-for-media-stream','--use-fake-device-for-media-stream','--use-file-for-fake-video-capture='+root+'/code.mjpeg');
code=(await invite(mac)).link;const two=await phone(cam,code,'Eve');ok(await ready(two),'a fifth friend pairs with the first computer');
await two.click('#who');await two.screenshot({path:root+'/t1.png'});await two.click('#join');await mom.see('paired');await two.waitForFunction(()=>/Send to Mom/.test(document.querySelector('#send').textContent));ok(!await card(two),'the same app scans the second computer and pairs with it');
await two.reload();await sleep(1500);ok(!await card(two)&&await two.evaluate(()=>JSON.parse(localStorage.getItem('computers')).length)===2,'opening it again keeps both, without asking for a code');
await two.click('#who');await two.waitForFunction(()=>document.querySelectorAll('#devices .tick').length===2);await two.click('#devices .tick[aria-checked=false]');await two.screenshot({path:root+'/t2.png'});await two.click('#devices .close');
ok(await two.textContent('#send')==='Send to 2','both can be chosen');
const pics=[...Array(6)].map((_,i)=>({name:`IMG_${i}.jpg`,mimeType:'image/jpeg',buffer:require('crypto').randomBytes(2e6+i)}));
await two.setInputFiles('#files',pics);await two.waitForFunction(()=>!document.querySelector('#send').disabled);await two.click('#send');
const o1=await mac.see('offer'),o2=await mom.see('offer');await sleep(400);await two.screenshot({path:root+'/t3.png'});
mac.do({do:'answer',offer:o1.offer,accept:true});await sleep(800);await two.screenshot({path:root+'/t4.png'});mom.do({do:'answer',offer:o2.offer,accept:true});
const r=await Promise.all([mac.see('received'),mom.see('received')]);
ok(r.every(e=>e.count===6&&e.places.every((f,i)=>pics.some(x=>sha(x.buffer)===sha(fs.readFileSync(f))))),'one send puts six photos on both computers, intact');
await two.waitForFunction(()=>/It's all on 2 computers/.test(document.querySelector('#title').textContent));
await two.setInputFiles('#files',pics.slice(0,2));await two.waitForFunction(()=>!document.querySelector('#send').disabled);await two.click('#send');
const p1=await mac.see('offer'),p2=await mom.see('offer');mac.do({do:'answer',offer:p1.offer,accept:true});mom.do({do:'answer',offer:p2.offer,accept:false});
await two.waitForFunction(()=>/^Mac got it/.test(document.querySelector('#title').textContent));ok(await two.textContent('#send')==='Send to Mom'&&/Mom declined/.test(await two.textContent('#detail')),'when one declines, the next send is only for that one');await two.screenshot({path:root+'/t5.png'});
// A name given later reaches every computer.
await sleep(6500);await two.click('#who');await two.fill('#mine',"Eve's iPhone");await two.click('#devices .close');
await Promise.all([mac,mom].map(d=>d.see('devices',e=>e.paired.some(p=>p.name==="Eve's iPhone"&&p.near))));ok(true,'a new name reaches both computers');
console.log(root);mac.kill();mom.kill();process.exit()})().catch(e=>{console.log('FAIL',e);process.exit(1)});
