// Every way of arriving at the page: which card shows, that it can be put away, and that an old copy updates itself.
const {chromium,sleep,root,site,ok,serve,Desk,fs,path,repo}=require('./run.js');
const IPHONE='Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.4 Mobile/15E148 Safari/604.1';
(async()=>{const now={dir:repo+'/build/web'},web=serve(now);await new Promise(r=>web.listen?web.listening?r():web.once('listening',r):r());
const d=new Desk('Fedora',47861),b=await chromium.launch({executablePath:'/usr/bin/google-chrome',args:['--no-sandbox','--no-proxy-server']});
const fresh=async()=>{d.do({do:'invite_phone'});return (await d.see('invite')).link};
let last;const open=async(home,at,shot,c)=>{if(!c)await last?.close();c??=await b.newContext({userAgent:IPHONE,viewport:{width:390,height:844},hasTouch:true,isMobile:true,permissions:['clipboard-read','clipboard-write']});
 if(home)await c.addInitScript(()=>Object.defineProperty(navigator,'standalone',{value:true}));last=c;const p=await c.newPage();await p.goto(at);await sleep(1300);if(shot)await p.screenshot({path:root+'/'+shot+'.png'});return p};
const card=p=>p.evaluate(()=>document.querySelector('#welcome').open?document.querySelector('#welcome').innerText:'');
const away=async(p,w)=>{await p.click('#welcome button:text-is("Not now")');ok(!await card(p),w+': can be put away');await p.click('#send');ok(await card(p),w+': comes back from the main button')};
try{const app=site+'/tachyon/app/';let p=await open(false,await fresh(),'a1'),t=await card(p);
 ok(/^Add Tachyon to your Home Screen/.test(t)&&!/Scan|camera/i.test(t),'scanned in Safari: the Home Screen comes first, and no scanning again');await away(p,'scanned in Safari');
 await p.click('#welcome button:has-text("already on my")');await p.screenshot({path:root+'/a2.png'});await p.click('#welcome button:text-is("Copy link")');const copied=await p.evaluate(()=>navigator.clipboard.readText());ok(copied===p.url(),'the link can be carried over');
 p=await open(true,app,'a3');t=await card(p);ok(/choose Devices, then Pair an iPhone/.test(t),'from the Home Screen without a code: says how to get one');await away(p,'from the Home Screen without a code');
 await p.evaluate(x=>navigator.clipboard.writeText(x),copied);await p.click('#welcome button:text-is("Paste the link")');await d.see('paired');await sleep(600);ok(!await card(p),'pairs from a pasted link, and the card goes away');
 const link=await fresh();p=await open(true,link,'a4');ok(/^Pair with your computer\?/.test(await card(p)),'from the Home Screen with a code: asks to pair');await p.click('#welcome button.main');await d.see('paired');await sleep(600);ok(!await card(p),'pairs, and the card goes away');
 await p.reload();await sleep(1200);ok(!await card(p),'opening it again shows no card');
 p=await open(true,link);await p.click('#welcome button.main');await sleep(2500);await p.screenshot({path:root+'/a5.png'});ok(/used or has expired/.test(await card(p)),'a used code says so');await p.click('#welcome button:text-is("Not now")');ok(!await card(p),'and can be put away');
 p=await open(false,app,'a6');ok(/^Start on your computer/.test(await card(p)),'in Safari without a code: starts at the computer');await away(p,'in Safari without a code');
 p=await open(false,app+'#1.2.3.4/47810/zz/zz','a7');ok(/can't be read/.test(await card(p)),'a code it does not know');await away(p,'a code it does not know');
 // An older copy is kept on the phone, and the website has a newer one.
 for(const [dir,what] of [[process.env.OLDER,'a copy from before'],[null,'the next version']]){let old=dir;
  if(!old){old=root+'/old';fs.cpSync(repo+'/build/web',old,{recursive:true});fs.writeFileSync(old+'/sw.js',fs.readFileSync(old+'/sw.js','utf8').replace(/tachyon2-\w+/,'tachyon2-older'));fs.appendFileSync(old+'/app.js','\ndocument.body.dataset.old=1;\n')}
  if(dir===undefined)continue;
  now.dir=old;p=await open(false,app);await sleep(1500);const c=p.context();await p.close();now.dir=repo+'/build/web';
  p=await open(false,await fresh(),null,c);console.log('   first: '+(await card(p)).split('\n')[0]);for(let i=0;i<24;i++){await sleep(500);try{t=await card(p);if(/The code worked/.test(t)&&!await p.evaluate(()=>document.body.dataset.old))break}catch{/* Between two versions. */}}ok(/^Add Tachyon to your Home Screen\n\nThe code worked/.test(t)&&!await p.evaluate(()=>document.body.dataset.old),what+' updates itself and keeps the code');}
}catch(e){console.log('FAIL',e.stack)}
console.log(root);d.kill();await b.close();process.exit()})();
