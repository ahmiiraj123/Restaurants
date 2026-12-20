const { chromium } = require('playwright');
const fs=require('node:fs');
const site='https://ahmiiraj123.github.io/Restaurants/';
(async()=>{
const browser=await chromium.launch({headless:true});
const context=await browser.newContext({viewport:{width:440,height:900},deviceScaleFactor:1,isMobile:true,hasTouch:true});
const page=await context.newPage();const results=[];
const check=(name,fn)=>results.push({name,fn});
async function step(name,fn){try{await fn();console.log('PASS',name)}catch(e){console.error('FAIL',name,e.message);results.push({failed:name});}}
try{
  await step('deployed build',async()=>{
    let found=false;for(let i=0;i<15;i++){await page.goto(site,{waitUntil:'domcontentloaded',timeout:20000});if(await page.locator('#tt-mobile-reliability-fixes').count()){found=true;break;}await new Promise(r=>setTimeout(r,10000));}
    if(!found)throw Error('GitHub Pages has not published this revision');
  });
  await step('menu loads',async()=>{await page.locator('#menu .item').first().waitFor({timeout:25000});if(await page.locator('#menu .item').count()<1)throw Error('No dishes loaded');});
  await step('back navigation reloads menu',async()=>{await page.locator('a[href="admin.html"]').click();await page.goBack({waitUntil:'domcontentloaded'});await page.locator('#menu .item').first().waitFor({timeout:25000});});
  await step('invalid order link shows inline error',async()=>{
    await page.locator('#ttTrackExisting').evaluate(x=>x.closest('details').open=true);
    await page.locator('#ttTrackingInput').fill('invalid-test');
    await page.locator('#ttTrackExisting button').click();
    const trackingFeedback=page.locator('#ttTrackingError');await trackingFeedback.waitFor({state:'attached'});await page.waitForTimeout(500);const txt=await trackingFeedback.textContent();if(!/valid|not found|try again/i.test(txt||''))throw Error('Tracking feedback missing, got: '+JSON.stringify(txt));
  });
  await step('scanner starts in correct idle state and rejects bad links',async()=>{
    await page.locator('#ttTableScan').click();
    if(await page.locator('#ttScanStart').isDisabled())throw Error('Start camera disabled');
    if(await page.locator('#ttScanStop').isVisible())throw Error('Stop camera visible before start');
    await page.locator('#ttScanLink').fill('not-a-table-link');
    await page.locator('#ttScanForm button').click();
    await page.locator('#ttScanStatus').getByText(/not valid/i).waitFor({timeout:4000});
    await page.locator('#ttScanClose').click();
  });
  await step('empty basket cannot be submitted',async()=>{
    await page.locator('#menu [data-add]').first().click();
    await page.locator('#checkout').waitFor({state:'visible'});
    await page.locator('#checkout').click();
    await page.locator('#cartLines [data-minus]').first().click();
    if(!await page.locator('#sendOrder').isDisabled())throw Error('Place order enabled with empty basket');
    await page.locator('#cancel').click();
  });
  await step('music starts off',async()=>{if(await page.locator('#customerMusicToggle').getAttribute('aria-pressed')!=='false')throw Error('Music defaults on')});
  await step('mobile controls fit viewport',async()=>{
    const scrollWidth=await page.evaluate(()=>document.documentElement.scrollWidth);
    if(scrollWidth>450)throw Error('Horizontal page overflow '+scrollWidth);
    await page.screenshot({path:'mobile-customer.png',fullPage:true});
  });
  await step('staff inline form validation',async()=>{
    await page.goto(site+'admin.html',{waitUntil:'domcontentloaded'});
    await page.locator('#form button').click();
    await page.locator('#emailError').getByText(/enter your email/i).waitFor({timeout:4000});
    await page.locator('#passwordError').getByText(/enter your password/i).waitFor({timeout:4000});
    await page.screenshot({path:'mobile-admin.png',fullPage:true});
  });
}catch(e){console.error('FATAL',e)}
await browser.close();
const failures=results.filter(x=>x.failed);fs.writeFileSync('mobile-smoke-results.json',JSON.stringify({failures},null,2));if(failures.length)process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});