const assert=require('node:assert/strict');
const {chromium}=require('playwright');
const site='https://ahmiiraj123.github.io/Restaurants/';
const version='20261225-ref1';
(async()=>{
 const browser=await chromium.launch({headless:true});
 const context=await browser.newContext({viewport:{width:440,height:900},deviceScaleFactor:1,isMobile:true,hasTouch:true});
 const page=await context.newPage();const writes=[];
 try{
  // Poll for the exact new release, avoiding stale CDN pages.
  let ready=false;
  for(let i=0;i<18;i++){const response=await context.request.get(site+'whatsapp-agent.html?v='+version+'-'+Date.now());if(response.ok()&&(await response.text()).includes('whatsapp-agent.js?v='+version)){ready=true;break}await new Promise(r=>setTimeout(r,10000))}
  assert(ready,'WhatsApp release not deployed');
  // Prevent any non-GET network request within the demo browser. Inspect attempted writes.
  await context.route('**/*',async route=>{const req=route.request();if(!['GET','HEAD','OPTIONS'].includes(req.method())){writes.push(req.method()+' '+req.url());return route.abort()}return route.continue()});
  await page.goto(site+'whatsapp-agent.html?v='+version,{waitUntil:'domcontentloaded'});
  await page.locator('#menuBadge').filter({hasText:'Live prices'}).waitFor({timeout:25000});
  const items=await page.locator('#menuList .dish').evaluateAll(rows=>rows.map(e=>({id:e.dataset.menuId,name:e.dataset.name,pence:Number(e.dataset.pence)})));
  assert(items.length>=1,'No live menu items');
  const first=items[0],second=items.find(x=>x.id!==first.id)||first;
  const send=async text=>{await page.locator('#messageInput').fill(text);await page.locator('#chatForm button').click();};
  const quick=async text=>page.locator('#quickReplies').getByRole('button',{name:text,exact:true}).click();
  const cash=p=>new Intl.NumberFormat('en-GB',{style:'currency',currency:'GBP'}).format(p/100);
  await send('2 '+first.name+' and 1 '+second.name);
  assert.equal(await page.locator('#basketTotal').textContent(),cash(2*first.pence+second.pence),'Typed order totals');
  await send('remove 1 '+first.name);
  assert.equal(await page.locator('#basketTotal').textContent(),cash(first.pence+second.pence));
  await send('add 1 nonexistent dish xyz');
  assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/Nothing was changed/);
  assert.equal(await page.locator('#basketTotal').textContent(),cash(first.pence+second.pence));
  // Menu quick reply and real dish button are functional.
  await quick('Show menu');
  await page.locator('#menuList .dish button').first().click();
  const expected=2*first.pence+second.pence;
  assert.equal(await page.locator('#basketTotal').textContent(),cash(expected));
  await page.screenshot({path:'mobile-whatsapp-chat.png',animations:'disabled'});
  await quick('Checkout');await quick('Delivery');await send('Demo Customer');await send('123');assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/valid-looking phone/);
  await send('07700900123');await send('x');assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/full address/);
  await send('42 Fictional Road, London');await send('xxx');assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/full UK postcode/);await send('SW1A 1AA');
  assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/42 Fictional Road, London, SW1A 1AA/);
  await quick('Confirm details');await page.locator('[data-mock-payment-link]').last().click();assert(await page.locator('#paymentDialog').isVisible());
  await page.screenshot({path:'mobile-whatsapp-payment.png',animations:'disabled'});
  assert.equal(await page.evaluate(()=>localStorage.getItem('tt-whatsapp-demo-orders-v1')),null,'Order must not exist before mock payment');
  await page.locator('#simulatePayment').click();const confirmation=await page.locator('#messages .bubble.agent').last().textContent();
  assert.match(confirmation,/Demo order confirmed — WA-DEMO-/);assert.match(confirmation,/No money taken/);assert.match(confirmation,/42 Fictional Road, London, SW1A 1AA/);
  const saved=await page.evaluate(()=>JSON.parse(localStorage.getItem('tt-whatsapp-demo-orders-v1')));assert.equal(saved.length,1);assert.equal(saved[0].totalPence,expected);assert.equal(saved[0].status,'New');
  await page.screenshot({path:'mobile-whatsapp-confirmed.png',animations:'disabled'});
  await page.goto(site+'whatsapp-owner.html?v='+version,{waitUntil:'domcontentloaded'});
  const card=page.locator('.order-card').first();await card.waitFor();assert.match(await card.textContent(),/Demo Customer/);assert.match(await card.textContent(),/Simulated paid/);assert.match(await card.textContent(),/42 Fictional Road/);assert.equal(await page.locator('#totalOrders').textContent(),'1');
  for(const status of ['Accepted','Preparing','Out for delivery','Completed']){await page.locator('.order-card [data-advance]').first().click();assert.equal(await card.getAttribute('data-status'),status)}
  await page.reload();assert.equal(await card.getAttribute('data-status'),'Completed');assert.equal(await page.locator('#completedOrders').textContent(),'1');
  await page.screenshot({path:'mobile-whatsapp-owner.png',animations:'disabled'});
  // Collection and no-address flow in same browser.
  await page.goto(site+'whatsapp-agent.html?v='+version,{waitUntil:'domcontentloaded'});await page.locator('#menuBadge').filter({hasText:'Live prices'}).waitFor({timeout:25000});
  await page.locator('#menuList .dish button').first().click();await quick('Checkout');await quick('Collection');await send('Demo Collector');await send('07700900124');
  assert.match(await page.locator('#messages .bubble.agent').last().textContent(),/Collection at Table & Thyme/);await quick('Confirm details');await page.locator('[data-mock-payment-link]').last().click();await page.locator('#simulatePayment').click();
  await page.goto(site+'whatsapp-owner.html?v='+version,{waitUntil:'domcontentloaded'});assert.equal(await page.locator('#totalOrders').textContent(),'2');assert.match(await page.locator('.order-card').first().textContent(),/Demo Collector/);
  for(const s of ['Accepted','Preparing','Ready','Completed']){await page.locator('.order-card [data-advance]').first().click();assert.equal(await page.locator('.order-card').first().getAttribute('data-status'),s)}
  assert.equal(writes.length,0,'Unexpected network write: '+writes.join(', '));
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=450),'Mobile owner overflow');
  const desktop=await browser.newContext({viewport:{width:1280,height:900}});const dp=await desktop.newPage();await dp.goto(site+'whatsapp-agent.html?v='+version,{waitUntil:'domcontentloaded'});await dp.locator('#menuBadge').filter({hasText:'Live prices'}).waitFor({timeout:25000});
  assert(await dp.evaluate(()=>document.documentElement.scrollWidth<=1280),'Desktop overflow');await dp.screenshot({path:'staff-whatsapp-desktop.png',animations:'disabled'});await desktop.close();
  console.log('PASS live WhatsApp demo: '+items.length+' available live dishes, typed multi-item order, remove, ambiguity rejection, quick replies, invalid contact/address, delivery mock payment, local confirmation, owner progression, reload, collection, totals and zero outbound writes, mobile/desktop.');
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
