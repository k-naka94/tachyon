// Every way of arriving at the page: which card shows, that it can be put away, and that an old copy updates itself.
const {chromium,sleep,root,site,ok,serve,Desk,fs,path,repo}=require('./run.js');
const IPHONE='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Mobile/15E148 Safari/604.1';
(async()=>{const now={dir:repo+'/build/web'},web=serve(now);await new Promise(r=>web.listen?web.listening?r():web.once('listening',r):r());
const d=new Desk('Fedora',47861),b=await chromium.launch({executablePath:'/usr/bin/google-chrome',args:['--no-sandbox','--no-proxy-server']});
const fresh=async()=>{d.do({do:'invite_phone'});return (await d.see('invite')).link};
let last;const open=async(home,at,shot,c)=>{if(!c)await last?.close();c??=await b.newContext({userAgent:IPHONE,viewport:{width:390,height:844},hasTouch:true,isMobile:true,permissions:['clipboard-read','clipboard-write']});
 if(home)await c.addInitScript(()=>Object.defineProperty(navigator,'standalone',{value:true}));last=c;const p=await c.newPage();await p.goto(at);await sleep(1600);for(let i=0;i<40&&/^$|starting again/.test(await card(p));i++)await sleep(150);if(shot)await p.screenshot({path:root+'/'+shot+'.png'});return p};
const card=p=>p.evaluate(()=>document.querySelector('#welcome').open?document.querySelector('#welcome').innerText:'').catch(()=>'(starting again)');
const away=async(p,w)=>{await p.click('#welcome button:text-is("Not now")');ok(!await card(p),w+': can be put away');await p.click('#send');ok(await card(p),w+': comes back from the main button')};
try{const app=site+'/tachyon/app/',old=/Open Tachyon on your computer/;let p=await open(false,await fresh(),'a1'),t=await card(p);
 ok(/^Put Tachyon on your Home Screen/.test(t)&&/1\. Tap the three lines[^]*2\. Tap Share[^]*3\. Tap View More[^]*4\. Tap Add to Home Screen[^]*5\. Tap Add\n[^]*6\. Open Tachyon/.test(t)&&!/scan|camera|computer/i.test(t),'scanned in Safari on iOS 27: every tap, in order');
 const seen=new Set();for(let i=0;i<9;i++){seen.add(await p.evaluate(()=>[...document.querySelectorAll('.guide li')].findIndex(l=>l.classList.contains('now'))));await sleep(2000)}ok(seen.size===6,'the drawn iPhone plays all six by itself');
 await p.click('.guide li:nth-child(4) button');ok(/Add to Home Screen/.test(await p.textContent('.phone')),'a tap on a line shows that one');
 await p.click('#welcome button:text-is("Skip this and use it in Safari")');await d.see('paired');await sleep(700);ok(!await card(p)&&/^You're /.test(await p.textContent('#title')),'or it just pairs in the browser: '+await p.textContent('#title'));
 const again=p.context();p=await open(false,await fresh(),null,again);ok(/^Pair with another computer\?/.test(await card(p)),'a browser that is paired asks before it adds another computer');
 // Every other browser on an iPhone has its own first button, and all of them can skip it.
 const A='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) ';
 for(const [name,ua,first] of [['Chrome','CriOS/149.0.0.0 Mobile/15E148 Safari/604.1','Tap Share'],['Firefox','FxiOS/150.0 Mobile/15E148 Safari/605.1.15','Tap the three lines'],['Edge','EdgiOS/149.0 Version/18.0 Mobile/15E148 Safari/604.1','Tap the three lines'],['DuckDuckGo','Version/27.2 Mobile/15E148 DuckDuckGo/7 Safari/605.1.15 Ddg/27.2','Tap Share']]){
  const c=await b.newContext({userAgent:A+ua,viewport:{width:375,height:553}});p=await open(false,await fresh(),null,c);t=await card(p);const fits=await p.evaluate(async()=>{await Promise.all(document.querySelector('#welcome').getAnimations().map(a=>a.finished));const r=document.querySelector('#welcome').getBoundingClientRect();return r.top>=0&&r.bottom<=innerHeight&&document.querySelector('#welcome').scrollHeight<=Math.ceil(r.height)});
  ok(t.includes('1. '+first)&&t.includes('Skip this and use it in '+name)&&!/Safari/.test(t),name+': its own steps, and it can be skipped');if(!t.includes('1. '+first))console.log('   showed: '+JSON.stringify(t.slice(0,200)));if(!fits)console.log('   does not fit a small iPhone: '+name);ok(fits,name+': all of it fits a small iPhone');await p.screenshot({path:root+'/b-'+name+'.png'});await c.close()}
 const inside=await b.newContext({userAgent:A+'Mobile/15E148 [FBAN/FBIOS]',viewport:{width:375,height:553}});p=await open(false,await fresh(),null,inside);t=await card(p);ok(/^Open this in Safari/.test(t)&&/Copy the link/.test(t)&&/Skip this and use it here/.test(t),'inside another app: points to Safari, or use it here');await inside.close();
 
 const c26=await b.newContext({userAgent:IPHONE.replace('Version/27.2','Version/26.4'),viewport:{width:390,height:664}});p=await open(false,await fresh(),'a2',c26);ok(/three dots[^]*View More/.test(await card(p)),'on iOS 26 it names the button that is there');await c26.close();
 p=await open(true,await fresh(),'a3');await d.see('paired');await sleep(700);ok(!await card(p),'opened from the Home Screen: pairs by itself, and no card is left');
 await p.reload();await sleep(1500);ok(!await card(p),'opening it again shows no card');
 let link=await fresh();const back=[...link.split('#')[1].split('/')];p=await open(true,link.replace(/#.*/,'#'+[back[0],'47899',...back.slice(2)].join('/')));ok(/^Pairing with your computer/.test(await card(p)),'keeps trying while the computer does not answer');
 p=await open(true,link);await d.see('paired');p=await open(true,link);await d.see('paired');await sleep(700);ok(!await card(p),'the same code pairs the next phone too');
 p=await open(true,link.replace(/\/[^/]+(\/[^/]+)$/,'/AAAAAAAAAAAAAAAAAAAAAA$1'));await sleep(1500);await p.screenshot({path:root+'/a5.png'});ok(/^This code has run out/.test(await card(p)),'a code that no longer works says so');
 await p.click('#welcome button:text-is("Scan the new code")');await sleep(1200);ok(/can't use the camera/.test(await card(p)),'without a camera it says what to do');await p.click('#welcome button:text-is("Not now")');ok(!await card(p),'and can be put away');
 // Another computer's code, on a phone that has the app already.
 p=await open(false,await fresh());const c2=p.context();p=await open(false,await fresh(),'a8',c2);ok(/^Is Tachyon on your Home Screen/.test(await card(p)),'a second code points to the app that is already there');await p.click('#welcome .column button');ok(/^Put Tachyon on your Home Screen/.test(await card(p)),'and still shows how to add it');
 p=await open(false,app,'a6');t=await card(p);ok(/^Scan the code on your computer/.test(t)&&!old.test(t),'without a code: says where the code is');await away(p,'without a code');
 p=await open(false,app+'#1.2.3.4/47810/zz/zz','a7');ok(/can't be read/.test(await card(p)),'a code it does not know');await away(p,'a code it does not know');
 // An older copy is kept on the phone, and the website has a newer one.
 for(const [dir,what] of [[process.env.OLDER,'a copy from before'],[null,'the next version']]){let old=dir;
  if(!old){old=root+'/old';fs.cpSync(repo+'/build/web',old,{recursive:true});fs.writeFileSync(old+'/sw.js',fs.readFileSync(old+'/sw.js','utf8').replace(/tachyon2-\w+/,'tachyon2-older'));fs.appendFileSync(old+'/app.js','\ndocument.body.dataset.old=1;\n')}
  if(dir===undefined)continue;
  now.dir=old;p=await open(false,app);await sleep(1500);const c=p.context();await p.close();now.dir=repo+'/build/web';
  p=await open(false,await fresh(),null,c);console.log('   first: '+(await card(p)).split('\n')[0]);for(let i=0;i<24;i++){await sleep(500);try{t=await card(p);if(/connects by itself/.test(t)&&!await p.evaluate(()=>document.body.dataset.old))break}catch{/* Between two versions. */}}ok(/^Put Tachyon on your Home Screen/.test(t)&&!await p.evaluate(()=>document.body.dataset.old),what+' updates itself and keeps the code');}
}catch(e){console.log('FAIL',e.stack)}
console.log(root);d.kill();await b.close();process.exit()})();
