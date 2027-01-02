// Leaving and coming back: a paired iPhone at a party, closed pages, and sending what arrived.
const {chromium,sleep,root,site,ok,serve,Desk,fs}=require('./run.js');
const UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1';
(async()=>{serve();const b=await chromium.launch({executablePath:fs.existsSync('/usr/bin/google-chrome')?'/usr/bin/google-chrome':undefined,args:['--no-sandbox','--no-proxy-server']});
const host=new Desk('Mac',47871,{wait:20,away:12});let last=[];const push=host.ev.push;host.ev.push=function(e){if(e.is==='devices')last=e.paired;return push.call(this,e)};
const settled=async(f,s=20)=>{for(let i=0;i<s*10;i++){if(f())return true;await sleep(100)}console.log(JSON.stringify(last));return false};
const phone=async(solo,w=420,h=912)=>{const c=await b.newContext({userAgent:UA,viewport:{width:w,height:h},acceptDownloads:true});if(solo)await c.addInitScript(()=>Object.defineProperty(navigator,'standalone',{value:true}));return c};
const open=async(c,link)=>{const p=await c.newPage();p.on('dialog',d=>d.accept());await p.goto(link);return p};
const isIn=p=>p.waitForFunction(()=>!document.querySelector('#welcome').open&&/^Send to/.test(document.querySelector('#send').textContent),null,{timeout:20000}).then(()=>true,()=>false);
const color=p=>p.evaluate(()=>document.querySelector('#me').textContent),title=p=>p.evaluate(()=>document.querySelector('#title').textContent);
const code=async()=>{host.do({do:'party_code'});return(await host.see('party_code')).link};
// The app on the Home Screen is paired for good.
host.do({do:'invite_phone'});const app=await phone(true),home=await open(app,(await host.see('invite')).link);await host.see('paired');await isIn(home);
ok(await color(home)==='Blue','the Home Screen app is Blue');
host.do({do:'start_party'});await host.see('party_code');
// A second phone at the same address while the first one still answers is someone else.
const other=await phone(false),pink=await open(other,await code());await pink.waitForSelector('#welcome input');await pink.click('#welcome button:text-is("Join")');await isIn(pink);
ok(await color(pink)==='Pink','another phone behind the same address is not mistaken for it');
await other.close();ok(await settled(()=>!last.some(d=>d.guest)),'a closed page is out of the party');
// The camera opens the page in Safari, which can't see what the app knows.
await home.close();await settled(()=>last.every(d=>!d.near),12);
const safari=await phone(false);let page=await open(safari,await code());await page.waitForSelector('#welcome input');
const px=await page.evaluate(()=>[...document.querySelectorAll('input[type=text]')].map(i=>parseFloat(getComputedStyle(i).fontSize)));ok(px.every(n=>n>=16),'fields are large enough that Safari does not zoom in: '+px);
ok(/maximum-scale=1/.test(await page.evaluate(()=>document.querySelector('meta[name=viewport]').content)),'and it is told not to');
await page.click('#welcome button:text-is("Join")');await isIn(page);ok(await color(page)==='Blue'&&/still Blue/.test(await title(page)),'the same iPhone stays Blue in Safari');
await settled(()=>last.some(d=>d.guest&&d.near));let me=last.find(d=>d.guest);
ok(me.name==='Blue iPhone'&&me.known&&last.filter(d=>!d.elsewhere).length===1&&last.find(d=>!d.guest).elsewhere,'the computer lists it once');
// Closing the tab leaves; scanning again brings the same one back, without questions.
await page.close();ok(await settled(()=>!last.some(d=>d.guest),15),'closing the tab takes it out of the party');
page=await open(safari,await code());ok(await settled(()=>last.some(d=>d.guest&&d.near))&&await isIn(page)&&await color(page)==='Blue','the same code brings Blue back, with nothing to fill in');
await page.reload();await isIn(page);await sleep(11500);ok(last.some(d=>d.guest&&d.near),'reloading the page does not leave');
// The app takes over again when it is opened.
await page.close();const back=await open(app,site+'/tachyon/app/');await isIn(back);ok(await settled(()=>last.length===1&&last[0].near&&!last[0].guest&&!last[0].elsewhere),'opening the app shows only the app');
// What arrived goes back with one tap, and the phone keeps its copy.
const paths=['a.jpg','b.pdf'].map((n,i)=>{const p=root+'/'+n;fs.writeFileSync(p,Buffer.alloc(7e5+i,i+1));return p});
host.do({do:'send',to:last[0].id,paths});await back.waitForSelector('#offer[open]');await back.click('#offer .yes');await host.see('sent');await back.waitForSelector('#got:visible');await sleep(1300);await back.screenshot({path:root+'/r1.png'});
host.ev.length=0;await back.click('#again');const o=await host.see('offer');ok(o.files===2&&o.who===last[0].id,'both go back with one tap');
host.do({do:'answer',offer:o.offer,accept:false});await back.waitForFunction(()=>/declined/.test(document.querySelector('#title').textContent));await back.waitForFunction(()=>!document.querySelector('#send').disabled);ok(true,'declined, and they are ready to send again');
await back.click('#send');const o2=await host.see('offer');host.do({do:'answer',offer:o2.offer,accept:true});const got=await host.see('received');ok(got.places.length===2&&got.who===last[0].id&&fs.readFileSync(got.places[0]).length>=7e5,'they arrive');
await back.waitForSelector('#got:visible');ok(await back.evaluate(()=>/2 files/.test(document.querySelector('#line').textContent)),"and the phone still has its own, to save");
// No screen is wider than the phone.
for(const [w,h] of [[320,568],[375,667],[393,852],[420,912],[440,956],[844,390]]){await back.setViewportSize({width:w,height:h});await sleep(150);const r=await back.evaluate(()=>{const over=[...document.querySelectorAll('header *,footer *')].filter(e=>{const r=e.getBoundingClientRect();return r.width&&(r.right>innerWidth+.5||r.left<-.5)}).map(e=>e.id||e.tagName);return [document.documentElement.scrollWidth<=innerWidth,over,[...document.querySelectorAll('footer button')].filter(b=>b.offsetWidth&&b.scrollWidth>b.clientWidth+1).map(b=>b.id)]});ok(r[0]&&!r[1].length&&!r[2].length,`everything fits at ${w}x${h} ${r[1]} ${r[2]}`)}
host.kill();await b.close();console.log(root);process.exit()})().catch(e=>{console.log('FAIL',e.message.slice(0,900));process.exit(1)});
