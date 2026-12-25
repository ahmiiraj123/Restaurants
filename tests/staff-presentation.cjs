// UI-only fixtures. This does not authenticate against production, modify
// permissions, submit live orders or exercise backend authorization.
const fixture=(role)=>{
  const now=new Date().toISOString();
  const user={id:'fixture-owner',email:'fixture@example.invalid'};
  const permissions=Object.fromEntries(['dashboard','orders','tables','menu','requests','reviews','reports','wifi','retention','staff','branding','notifications','kitchen','waiter','qr','screen'].map(k=>[k,true]));
  const table={id:'fixture-table',table_name:'Fixture Table 1',qr_token:'fixture-not-a-real-qr',availability_status:'available',is_active:true,created_at:now};
  const item={id:'fixture-item',item_name:'Fixture dish',quantity:2,item_status:'accepted',kitchen_status:'queued',unit_price:8,line_total:16,purchaser_name:'Fixture guest'};
  const order={id:'fixture-order',order_number:901,status:'accepted',payment_status:'unpaid',order_type:'dine_in',subtotal:16,created_at:now,table_id:table.id,table_name_snapshot:table.table_name,dining_tables:{table_name:table.table_name},order_items:[item]};
  const request={id:'fixture-request',table_id:table.id,table_name:table.table_name,dining_tables:{table_name:table.table_name},request_type:'request_bill',message:'Fixture request',status:'open',created_at:now};
  let takeClaim=null;
  const member={role,permissions:role==='manager'?permissions:{},is_active:true};
  const rows={
    restaurant_members:[member],dining_tables:[table],orders:[order],service_requests:[request],table_sessions:[],
    menu_items:[{id:'fixture-dish',name:'Fixture dish',category_id:'fixture-category',price:8,description:'Fixture description',ingredients:'Fixture ingredients',allergens:'None',is_available:true,is_active:true}],
    menu_categories:[{id:'fixture-category',name:'Fixture category',is_active:true}],
    customer_reviews:[],restaurant_settings:[{past_request_retention_days:30}],restaurant_guest_wifi:[{enabled:false,ssid:'',security:'WPA'}],
  };
  function rpc(name,args){
    if(name==='get_waiter_board')return {orders:[{...order,table_name:table.table_name,claim:takeClaim,items:[item]}],requests:[request]};
    if(name==='claim_ready_order'){takeClaim=args.p_release?null:'mine';return [order]}
    if(name==='advance_kitchen_items'){item.kitchen_status={queued:'preparing',preparing:'ready',ready:'served'}[args.p_from];order.status=item.kitchen_status;return [order]}
    if(name==='resolve_waiter_request'){request.status=args.p_status;return [request]}
    if(name==='search_orders_page'||name==='get_table_settings_orders')return [order];
    if(name==='search_requests_page')return args.p_past?[]:[request];
    if(name==='restaurant_report_summary')return {sales:16,order_count:1,sold_count:1,top:[['Fixture dish',2]],buckets:[['Today',16]]};
    if(name==='list_restaurant_staff')return [{...member,user_id:user.id,email:user.email,created_at:now}];
    return [];
  }
  function query(get){
    let single=false;
    const proxy=new Proxy({}, {get(_,key){
      if(key==='then')return (resolve,reject)=>{try{const data=get();return Promise.resolve({data:single?(Array.isArray(data)?data[0]??null:data):data,error:null,count:Array.isArray(data)?data.length:0}).then(resolve,reject)}catch(e){return Promise.reject(e).then(resolve,reject)}};
      if(key==='maybeSingle'||key==='single')return ()=>{single=true;return proxy};
      return ()=>proxy;
    }});
    return proxy;
  }
  const channel={on(){return this},subscribe(cb){if(cb)cb('SUBSCRIBED');return this},unsubscribe(){return Promise.resolve()}};
  window.supabase={createClient:()=>({
    auth:{getSession:async()=>({data:{session:{user}}}),getUser:async()=>({data:{user}}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}}),signOut:async()=>({error:null})},
    from:name=>query(()=>rows[name]||[]),rpc:(name,args={})=>query(()=>rpc(name,args)),
    channel:()=>channel,removeChannel:()=>Promise.resolve(),storage:{from:()=>({})}
  })};
};
async function testStaff(browser,site){
  const panels=[
    ...['dashboard','orders','menu','requests','reviews','reports'].map(p=>({role:'owner',route:'management.html#'+p,selector:'#'+p,content:{dashboard:'#floorGrid .floor-table',orders:'#ordersList article',menu:'#menuList article',requests:'#requestsList',reviews:'#reviewsList',reports:'#reportsSummary .stat'}[p]})),
    ...['tables','retention','wifi','staff','branding','notifications'].map(p=>({role:'owner',route:'settings.html#'+p,selector:'#'+p,content:{tables:'#tablesList article',retention:'#requestRetention',wifi:'#wifiForm',staff:'#staffList article',branding:'#brandingForm',notifications:'#staffPushTest'}[p]})),
    {role:'manager',route:'management.html#dashboard',selector:'#dashboard',content:'#floorGrid .floor-table'},
    {role:'kitchen',route:'kitchen.html',selector:'#board',content:'#accepted .ticket'},
    {role:'waiter',route:'waiter.html',selector:'#orders',content:'#orders article'},
    {role:'owner',route:'history.html#orders',selector:'#mainContent',content:'#list article'},
    {role:'owner',route:'qr-codes.html',selector:'#grid',content:'#grid .card'},
  ];
  for(const width of [440,1280]){
    const context=await browser.newContext({viewport:{width,height:900},serviceWorkers:'block'});
    let role='owner';
    await context.route('**/npm/@supabase/supabase-js@2',route=>route.fulfill({contentType:'application/javascript',body:'('+fixture.toString()+')('+JSON.stringify(role)+');'}));
    // The branding module uses direct fetch; no data leaves the test context.
    await context.route('https://khmooxevdkoaayfvbaki.supabase.co/**',route=>route.fulfill({contentType:'application/json',body:'[{"name":"Table & Thyme"}]'}));
    const page=await context.newPage();
    try{
      for(const p of panels){
        role=p.role;
        const [path,hash]=p.route.split('#');
        await page.goto(site+path+'?v=20261225-ref1'+(hash?'#'+hash:''),{waitUntil:'domcontentloaded'});
        await page.locator(p.selector).waitFor({state:'visible',timeout:15000});
        await page.locator(p.content).first().waitFor({state:'visible',timeout:15000});
        if(await page.evaluate(()=>document.documentElement.scrollWidth)>width+2)throw Error(p.route+' horizontal overflow at '+width);
        const cream=await page.evaluate(()=>getComputedStyle(document.documentElement).getPropertyValue('--tt-cream').trim());
        if(cream!=='#faf6ef')throw Error(p.route+' warm tokens missing');
        console.log('PASS isolated visual',width,p.role,p.route);
        if(['management.html#dashboard','kitchen.html','waiter.html','settings.html#tables'].includes(p.route))await page.screenshot({path:'staff-'+width+'-'+p.role+'-'+p.route.replace(/[^a-z]/g,'_')+'.png',animations:'disabled'});
        if(p.route==='kitchen.html'){
          await page.locator('[data-ref-lane=preparing]').click();
          if(await page.locator('#accepted').isVisible())throw Error('Kitchen filter did not hide other lanes');
          await page.locator('[data-ref-lane=all]').click();
          await page.locator('#accepted .ticket').waitFor({state:'visible'});
        }
        if(p.route==='management.html#dashboard'){
          const overlap=await page.evaluate(()=>{const header=document.querySelector('.top'),stats=document.querySelector('.dashboard-stats');return stats&&header?stats.getBoundingClientRect().top<header.getBoundingClientRect().bottom:false});
          if(overlap)throw Error('Management statistics obscured by header at '+width);
          await page.locator('#floorGrid [data-open-table]').first().click();
          await page.locator('#tableDrawer').waitFor({state:'visible'});
          await page.locator('#closeTableDrawer').click();
        }
        if(p.route==='kitchen.html'){
          await page.locator('#accepted [data-from="queued"]').first().click();
          await page.locator('#preparing .ticket').first().waitFor({state:'visible'});
        }
        if(p.route==='waiter.html'){
          await page.locator('#orders [data-action="take"]').first().click();
          await page.locator('#orders [data-action="serve"]').first().waitFor({state:'visible'});
        }
      }
    }finally{await context.close()}
  }
}
module.exports={testStaff};
