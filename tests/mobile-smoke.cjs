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
    let found=false;for(let i=0;i<15;i++){await page.goto(site+'?v=20261225-ref1-smoke-'+Date.now()+'-'+i,{waitUntil:'domcontentloaded',timeout:20000});if(await page.locator('link[href*="softqira.css?v=20261225-ref1"]').count()){found=true;break;}await new Promise(r=>setTimeout(r,10000));}
    if(!found)throw Error('GitHub Pages has not published this revision');
  });
  await step('menu loads',async()=>{await page.locator('#menu .item').first().waitFor({timeout:25000});if(await page.locator('#menu .item').count()<1)throw Error('No dishes loaded');});
  await step('warm menu, photography, detail and navigation',async()=>{
    const tokens=await page.evaluate(()=>getComputedStyle(document.documentElement).getPropertyValue('--tt-cream').trim());
    if(tokens!=='#faf6ef')throw Error('Warm tokens not loaded: '+tokens);
    const cols=await page.locator('#menu').evaluate(e=>getComputedStyle(e).gridTemplateColumns.split(' ').length);
    if(cols!==1)throw Error('Menu not compact single-column list: '+cols);
    const searchHeight=await page.locator('#search').evaluate(e=>e.getBoundingClientRect().height);
    if(searchHeight>50||searchHeight<40)throw Error('Search height not compact: '+searchHeight);
    await page.evaluate(()=>window.scrollTo(0,0));
    await page.screenshot({path:'mobile-warm-menu.png',animations:'disabled'});
    await page.locator('#menu .tt-featured').waitFor({state:'visible'});
    await page.locator('#menu .tt-featured .dishart').click({position:{x:18,y:20}});
    await page.locator('#ttDishDetail[open]').waitFor({state:'visible'});
    if(!(await page.locator('#warmDishTitle').textContent()).trim())throw Error('Dish missing');
    await page.screenshot({path:'mobile-warm-detail.png',animations:'disabled'});
    await page.locator('#ttDishDetail .warm-detail-close').click();
    await page.locator('.warm-bottom-nav').waitFor({state:'visible'});
    const photo=await context.request.get(site+'warm-hospitality.webp');
    if(!photo.ok())throw Error('Hospitality photo missing');
  });
  await step('back navigation reloads menu',async()=>{await page.locator('a[href="admin.html"]').click();await page.goBack({waitUntil:'domcontentloaded'});await page.locator('#menu .item').first().waitFor({timeout:25000});});
  await step('invalid order link shows inline error',async()=>{
    await page.locator('#ttTrackExisting').evaluate(x=>x.closest('details').open=true);
    await page.locator('#ttTrackingInput').fill('invalid-test');
    await page.locator('#ttTrackExisting button').click();
    const trackingFeedback=page.locator('#ttTrackingError');await trackingFeedback.waitFor({state:'attached'});await page.waitForTimeout(500);const txt=await trackingFeedback.textContent();if(!/valid|not found|try again/i.test(txt||''))throw Error('Tracking feedback missing, got: '+JSON.stringify(txt));
  });
  await step('scanner starts in correct idle state and rejects bad links',async()=>{
    await page.locator('.warm-bottom-nav [data-warm-action=scan]').click();
    if(await page.locator('#ttScanStart').isDisabled())throw Error('Start camera disabled');
    if(await page.locator('#ttScanStop').isVisible())throw Error('Stop camera visible before start');
    await page.screenshot({path:'mobile-warm-scanner.png',animations:'disabled'});
    await page.locator('#ttScanLink').fill('not-a-table-link');
    await page.locator('#ttScanForm button').click();
    await page.locator('#ttScanStatus').getByText(/not valid/i).waitFor({timeout:4000});
    await page.locator('#ttScanClose').click();
  });
  await step('advance dine-in basket does not require a table',async()=>{
    await page.locator('#menu [data-add]').first().click();
    await page.locator('#checkout').click();
    await page.locator('#orderType').selectOption('dine_in');
    await page.locator('#warmAdvance').waitFor({state:'visible'});
    await page.screenshot({path:'mobile-warm-basket.png',animations:'disabled'});
    if(await page.locator('#sendOrder').isDisabled())throw Error('Advance dine-in unexpectedly blocked');
    if(!/without a table/i.test(await page.locator('#orderTypeHelp').textContent()))throw Error('Advance order guidance missing');
    await page.locator('#cartLines [data-minus]').first().click();
    await page.locator('#cancel').click();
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
    await page.goto(site+'admin.html?v=20261225-ref1',{waitUntil:'domcontentloaded'});
    await page.locator('#form button').click();
    await page.locator('#emailError').getByText(/enter your email/i).waitFor({timeout:4000});
    await page.locator('#passwordError').getByText(/enter your password/i).waitFor({timeout:4000});
    await page.screenshot({path:'mobile-admin.png',fullPage:true});
  });
  await step('public tracking, feedback, session, display and not-found routes',async()=>{
    for(const [route,kind] of [['order-status.html','tracking'],['session-ended.html','ended'],['rating.html','rating'],['screen.html','board'],['404.html','not-found']]){
      await page.goto(site+route+'?v=20261225-ref1',{waitUntil:'domcontentloaded'});
      if(!await page.locator('body[data-sq-ui="'+kind+'"]').count())throw Error(route+' release marker missing');
      if(await page.evaluate(()=>document.documentElement.scrollWidth)>450)throw Error(route+' horizontal overflow');
    }
  });
  await step('protected staff routes load and redirect unauthenticated visitors',async()=>{
    for(const route of ['management.html','kitchen.html','waiter.html','settings.html','history.html','qr-codes.html']){
      const response=await context.request.get(site+route+'?v=20261225-ref1');
      if(!response.ok()||!(await response.text()).includes('softqira.css?v=20261225-ref1'))throw Error(route+' release not served');
      await page.goto(site+route,{waitUntil:'domcontentloaded'});
      await page.waitForURL('**/admin.html',{timeout:20000});
      await page.locator('#form').waitFor({state:'visible'});
    }
  });
  await step('isolated staff presentation at mobile and desktop widths',async()=>{
    await require('./staff-presentation.cjs').testStaff(browser,site);
  });
}catch(e){console.error('FATAL',e);results.push({failed:'fatal: '+e.message})}
await browser.close();
const failures=results.filter(x=>x.failed);fs.writeFileSync('mobile-smoke-results.json',JSON.stringify({failures},null,2));if(failures.length)process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});
