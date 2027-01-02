// A party: guests join from a code, invite each other, get the same photos, and are forgotten at the end.
const {chromium,sleep,root,site,ok,serve,Desk,fs,repo}=require('./run.js');
const UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1';
const reader=fs.readFileSync(repo+'/apps/web/src/jsqr.js','utf8');
(async()=>{serve();const b=await chromium.launch({executablePath:fs.existsSync('/usr/bin/google-chrome')?'/usr/bin/google-chrome':undefined,args:['--no-sandbox','--no-proxy-server']});
const host=new Desk('Mac',47861,{wait:40});
const open=async(link,solo)=>{const c=await b.newContext({userAgent:UA,viewport:{width:390,height:844},acceptDownloads:true});if(solo)await c.addInitScript(()=>Object.defineProperty(navigator,'standalone',{value:true}));const p=await c.newPage();await p.goto(link);return p};
const title=p=>p.evaluate(()=>document.querySelector('#welcome').open?document.querySelector('#welcome h2').textContent:'');
const join=async(link,name)=>{const p=await open(link);await p.waitForSelector('#welcome input');if(name==='Ann')await p.screenshot({path:root+'/p1.png'});await p.fill('#welcome input',name);await p.click('#welcome button:text-is("Join")');return p};
const isIn=p=>p.waitForFunction(()=>!document.querySelector('#welcome').open&&/^Send to/.test(document.querySelector('#send').textContent),null,{timeout:20000}).then(()=>true,()=>false);
let last=[];host.ev.push=function(e){if(e.is==='devices')last=e.paired;return Array.prototype.push.call(this,e)};const people=()=>last;
const settled=async f=>{for(let i=0;i<100;i++){if(f())return true;await sleep(100)}return false};
// One iPhone belongs to the host for good.
host.do({do:'invite_phone'});const mine=await open((await host.see('invite')).link,true);await host.see('paired');
ok(await mine.isHidden('#invite'),'without a party there is nothing to invite to');
host.do({do:'start_party'});const code=(await host.see('party_code')).link;
ok(/\/party$/.test(code),'the party shows a code');
const ann=await join(code,'Ann');ok(await isIn(ann),'Ann joins from Safari, with only a name');await host.see('joined',e=>e.name==='Ann'&&!e.by);
await sleep(500);await ann.screenshot({path:root+'/p2.png'});
// Ann shows a code, and Ben's camera reads it off her screen.
const shown=async p=>{await p.waitForSelector('#invite:visible');await p.click('#invite');await p.waitForSelector('#party canvas:visible');await p.addScriptTag({url:'jsqr.js'}).catch(()=>{});return p.evaluate(()=>{const c=document.querySelector('#party canvas'),d=c.getContext('2d').getImageData(0,0,c.width,c.height);return jsQR(d.data,c.width,c.height)?.data})};
const hers=await shown(ann);await ann.screenshot({path:root+'/p3.png'});ok(hers&&hers!==code&&/\/party$/.test(hers),'Ann can show a code of her own, and it can be read');
const ben=await join(hers,'Ben');ok(await isIn(ben),'Ben joins from it');ok(!!await host.see('joined',e=>e.name==='Ben'&&e.by==='Ann'),'the host sees that Ann let Ben in');
await ann.context().close();await settled(()=>people().some(p=>p.name==='Ann'&&!p.near));
await sleep(500);ok(people().some(p=>p.name==='Ben'&&p.near),'Ann leaves, and Ben stays connected, because he is connected to the host');
const bens=await shown(ben),cat=await join(bens,'Cat'),dee=await join(bens,'Ben');ok(await isIn(cat)&&await isIn(dee),'two more join from Ben, a third step away');
ok(!!await settled(()=>people().filter(p=>p.guest&&p.near).length===3),'all are connected to the host');
ok(people().some(p=>p.name==='Ben 2'),'nobody can take the name of someone who is there');
ok(!!await shown(mine),"the host's own iPhone can invite too");await mine.click('#party .close');await ben.click('#party .close');
// Everyone gets the same photos at the same time.
const paths=[...Array(6)].map((_,i)=>{const p=`${root}/IMG_${i}.jpg`;fs.writeFileSync(p,require('crypto').randomBytes(1.5e6+i));return p});
const guests=people().filter(p=>p.guest&&p.near);host.do({do:'send',to:guests.map(p=>p.id),paths});
const three=[ben,cat,dee];await Promise.all(three.map(async p=>{await p.waitForSelector('#offer[open]');await p.click('#offer .yes')}));await host.see('sent',()=>true,60000);
ok((await Promise.all(three.map(p=>p.waitForFunction(()=>/^6 files/.test(document.querySelector('#line').textContent)).then(()=>1)))).length===3,'six photos reach three guests at once');
// Guests can send to the host, who still has to accept.
await cat.evaluate(()=>{window.confirm=()=>true});await cat.click('#tidy');await cat.setInputFiles('#files',{name:'from cat.jpg',mimeType:'image/jpeg',buffer:Buffer.alloc(9e5,3)});await cat.waitForFunction(()=>!document.querySelector('#send').disabled);await cat.click('#send');const offer=await host.see('offer');ok(offer.from==='Cat'&&!fs.existsSync(root+'/Mac/in/from cat.jpg'),'a guest can offer something, and nothing is saved before the host accepts');
host.do({do:'answer',offer:offer.offer,accept:true});await host.see('received');ok(fs.existsSync(root+'/Mac/in/from cat.jpg'),'it arrives after that');
// The host turns off inviting.
host.do({do:'party_invites',on:false});await ben.waitForSelector('#invite',{state:'hidden'});ok(true,'the host can stop guests from inviting');
const no=await join(bens,'Eve');await no.waitForFunction(()=>/doesn't work/.test(document.querySelector('#welcome h2').textContent));ok(true,"and the guests' codes stop working at once");
host.do({do:'party_invites',on:true});await ben.waitForSelector('#invite:visible');
// The host sends someone away.
host.do({do:'party_code'});const again=(await host.see('party_code')).link;host.do({do:'forget',id:people().find(p=>p.name==='Ben').id});
await ben.waitForFunction(()=>/over/.test(document.querySelector('#welcome h2').textContent));ok(!people().some(p=>p.name==='Ben'),'someone who was sent away is gone');
host.do({do:'party_code'});const next=(await host.see('party_code')).link;ok(next!==again,'the code changes then');
await ben.goto('about:blank');await ben.goto(next);await ben.click('#welcome button:text-is("Join")');await ben.waitForFunction(()=>/doesn't work/.test(document.querySelector('#welcome h2').textContent));ok(true,"and can't come back, even with the new code");
ok(!fs.readFileSync(root+'/Mac/set/phones.json','utf8').includes('Cat'),'guests are never written down');
// A guest's phone is asleep when it ends.
const gone=await cat.context().storageState();await dee.screenshot({path:root+'/p4.png'});
host.do({do:'end_party'});await Promise.all([cat,dee].map(p=>p.waitForFunction(()=>/over/.test(document.querySelector('#welcome h2').textContent))));await cat.screenshot({path:root+'/p5.png'});ok(true,'the party ends, and the guests hear it');
await settled(()=>people().length===1);ok(people().length===1&&!people()[0].guest,"only the host's own iPhone is left");await mine.waitForSelector('#invite',{state:'hidden'});ok(true,'and it has nothing to invite to any more');
const late=await join(next,'Fay');await late.waitForFunction(()=>/doesn't work/.test(document.querySelector('#welcome h2').textContent));ok(true,'the code is worth nothing now');
console.log(root);host.kill();await b.close();process.exit()})().catch(e=>{console.log('FAIL',e.message.slice(0,1500));process.exit(1)});
