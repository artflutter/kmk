const { chromium } = require('playwright');
const fs = require('node:fs');
// Uses fresh browser storage; never touches the user's open browser.
// NODE_PATH=/tmp/kmk-hover-tools/node_modules node tool/profile_assembly_hover.cjs before 8767
const out = 'build/performance';
fs.mkdirSync(out, { recursive: true });
(async () => {
 const label=process.argv[2]||'before';
 if (!/^[a-zA-Z0-9_-]+$/.test(label)) throw Error('Use an alphanumeric label');
 const port=Number(process.argv[3] || (label==='before'?8767:8768));
 const browser=await chromium.launch({executablePath:process.env.CHROME_PATH || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',headless:true});
 const page=await browser.newPage({viewport:{width:1440,height:1000}});
 const errors=[];page.on('pageerror',e=>errors.push(String(e)));
 await page.addInitScript(() => {
  const project={id:'hover-profile',name:'Hover profile 14x13',createdAt:'2026-12-08T00:00:00',updatedAt:'2026-12-08T00:00:00',config:{widthTriangles:14,heightTriangles:13,bedPreset:'small180'},cells:{},assemblyStepIndex:1};
  localStorage.setItem('flutter.kmk_v1_project_ids',JSON.stringify(['hover-profile']));
  localStorage.setItem('flutter.kmk_v1_project_hover-profile',JSON.stringify(JSON.stringify(project)));
 });
 await page.goto(`http://127.0.0.1:${port}`);
 await page.locator('flt-semantics-placeholder').waitFor({state:'attached',timeout:30000});
 await page.locator('flt-semantics-placeholder').evaluate(e=>e.click());
 await page.getByRole('button',{name:'4. Assembly Guide',exact:true}).dispatchEvent('click');
 await page.getByText(/^All Front \(/).waitFor({timeout:120000});
 await page.getByText(/^All Front \(/).dispatchEvent('click');
 await page.waitForTimeout(1200);
 await page.screenshot({path:`${out}/hover-${label}.png`});

 const cdp=await page.context().newCDPSession(page);await cdp.send('Performance.enable');
 await page.evaluate(()=>{
  window.gaps=[];window.longs=[];window.active=true;
  window.obs=new PerformanceObserver(list=>longs.push(...list.getEntries().map(e=>e.duration)));obs.observe({type:'longtask'});
  let last=performance.now();function tick(t){if(!active)return;gaps.push(t-last);last=t;requestAnimationFrame(tick);}requestAnimationFrame(tick);
 });
 const metrics=async()=>Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.map(m=>[m.name,m.value]));
 const before=await metrics();
 for(let i=0;i<120;i++){await page.mouse.move(320+(i%15)*35,235+Math.floor(i/15)*70);await page.waitForTimeout(16);}
 await page.waitForTimeout(250);const after=await metrics();
 const times=await page.evaluate(()=>{active=false;obs.disconnect();return {gaps,longs}});
 times.gaps.sort((a,b)=>a-b);
 const result={label,browser:browser.version(),taskMs:(after.TaskDuration-before.TaskDuration)*1000,frames:times.gaps.length,p95:times.gaps[Math.floor(times.gaps.length*.95)],framesOver32:times.gaps.filter(n=>n>32).length,longTasks:times.longs.length,maxLong:Math.max(0,...times.longs),errors};
 fs.writeFileSync(`${out}/hover-${label}.json`,JSON.stringify(result,null,2));console.log(JSON.stringify(result));
 await page.screenshot({path:`${out}/hover-${label}-focused.png`});
 await browser.close();
})().catch(e=>{console.error(e);process.exit(1)});
