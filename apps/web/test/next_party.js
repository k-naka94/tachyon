// One phone at one party after another: every new code works, whatever the page remembers of the last one.
const {chromium,sleep,root,site,ok,serve,Desk,fs}=require('./run.js');
const UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1';
(async()=>{serve();const b=await chromium.launch({executablePath:fs.existsSync('/usr/bin/google-chrome')?'/usr/bin/google-chrome':undefined,args:['--no-sandbox','--no-proxy-server']});
const host=new Desk('Mac',47881,{wait:20,away:12});let last=[];const push=host.ev.push;host.ev.push=function(e){if(e.is==='devices')last=e.paired;return push.call(this,e)};
const settled=async(f,s=20)=>{for(let i=0;i<s*10;i++){if(f())return true;await sleep(100)}console.log('   '+JSON.stringify(last));return false};
const open=async(c,link)=>{const p=await c.newPage();await p.goto(link);return p};
const isIn=(p,s=15)=>p.waitForFunction(()=>!document.querySelector('#welcome').open&&/^Send to/.test(document.querySelector('#send').textContent),null,{timeout:s*1000}).then(()=>settled(()=>last.some(d=>d.guest&&d.near),s),()=>false);
const card=p=>p.evaluate(()=>document.querySelector('#welcome').open?document.querySelector('#welcome').innerText.replace(/\s+/g,' '):'');
const color=p=>p.evaluate(()=>document.querySelector('#me').textContent);
const party=async()=>{host.ev.length=0;host.do({do:'start_party'});host.do({do:'party_code'});return(await host.see('party_code')).link};
const over=async()=>{host.do({do:'end_party'});await settled(()=>!last.some(d=>d.guest))};
const c=await b.newContext({userAgent:UA,viewport:{width:420,height:912}});
const first=await party();let p=await open(c,first);await p.waitForSelector('#welcome input');await p.fill('#welcome input','Kyle');await p.click('#welcome button:text-is("Join")');ok(await isIn(p),'joins the first party');const was=await color(p);
// The tab is closed, the party ends, and another one starts.
await p.close();await settled(()=>!last.some(d=>d.guest),15);await over();let code=await party();ok(code!==first,'the next party has its own code');
p=await open(c,code);ok(await isIn(p),'closed the tab, then scanned the next party: in, with nothing to fill in '+await card(p));ok(await color(p)===was&&last.some(d=>d.guest&&d.near&&d.name==='Kyle'),'as Kyle, and still '+was);
// The party ends while the page is closed, and the next code is scanned before the computer could tell it.
await p.close();await over();code=await party();p=await open(c,code);ok(await isIn(p),'straight on to a third party '+await card(p));
// The page is open when the party ends: it says so, and the next code works in the same tab.
await over();await p.waitForFunction(()=>/The party is over/.test(document.querySelector('#welcome').innerText),null,{timeout:15000}).catch(()=>{});ok(/The party is over/.test(await card(p)),'an open page says that the party is over');
await p.reload();await sleep(2500);ok(/This party is over/.test(await card(p)),'its old code says so too');
code=await party();await p.evaluate(h=>{location.hash=h},code.split('#')[1]);ok(await isIn(p),'the next code in the same tab works '+await card(p));
// A newer code of the same party changes nothing, and an old one doesn't throw anyone out.
await p.evaluate(h=>{location.hash=h},first.split('#')[1]);await sleep(3500);ok(await isIn(p)&&last.some(d=>d.guest&&d.near),'an old code leaves a guest where they are '+await card(p));
await p.close();await sleep(300);p=await open(c,first);ok(await isIn(p),'also when the page is opened with it '+await card(p));
// Someone the host sent away stays out.
const me=last.find(d=>d.guest);host.do({do:'forget',id:me.id});await sleep(2500);ok(!last.some(d=>d.guest),'a guest who was removed is out');await p.reload();await sleep(4000);ok(!last.some(d=>d.guest),'and stays out after opening the page again '+await card(p));
})().catch(e=>{ok(false,String(e).slice(0,500))}).finally(()=>{console.log(root);process.exit()});
