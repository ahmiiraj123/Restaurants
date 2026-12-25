const assert=require('node:assert/strict');
const W=require('../whatsapp-agent-core.js');
const menu=W.sanitizeMenu([
{id:'a',name:'Burrata & Heirloom Tomato',price:8,is_available:true},
{id:'b',name:'Chicken Burger',price:10.55,is_available:true},
{id:'c',name:'Coca Cola',price:2.25,is_available:true},
{id:'d',name:'Chicken Pasta',price:11,is_available:true},
{id:'e',name:'Unavailable',price:25,is_available:false}
]);
const mem=new Map();const storage={getItem:k=>mem.has(k)?mem.get(k):null,setItem:(k,v)=>mem.set(k,v)};
let ids=0;const a=new W.Agent(menu,storage,()=> 'WA-DEMO-TEST-'+(++ids));
assert.equal(menu.length,4);
assert.match(a.message('2 chicken burgers and a coke'),/£23\.35/);assert.equal(a.total(),2335);
assert.match(a.message('add chicken'),/Which chicken/);assert.equal(a.total(),2335);
assert.match(a.message('1 chicken burger and an unknown dessert'),/Nothing was changed/);assert.equal(a.total(),2335);
assert.match(a.message('remove a coke'),/£21\.10/);assert.equal(a.total(),2110);
assert.match(a.message('remove 99 chicken burgers'),/Nothing was changed/);
assert.match(a.message('add 1 Burrata & Heirloom Tomato'),/£29\.10/);
assert.match(a.message('checkout'),/delivery or collection/);
a.message('delivery');a.message('Demo Person');assert.match(a.message('123'),/valid-looking phone/);a.message('07700900123');
assert.match(a.message('street'),/full address/);a.message('42 Example Street, London');
assert.match(a.message('invalid'),/full UK postcode/);assert.match(a.message('SW1A 1AA'),/42 Example Street, London/);
a.message('confirm');assert.equal(a.stage,'payment');assert.equal(W.readOrders(storage).length,0);
assert.match(a.pay(),/WA-DEMO-TEST-1/);assert.equal(W.readOrders(storage)[0].totalPence,2910);
assert.throws(()=>a.pay());assert.equal(W.readOrders(storage).length,1);
for(const status of ['Accepted','Preparing','Out for delivery','Completed'])assert.equal(W.advanceOrder(storage,a.order.id).status,status);
a.message('new order');a.message('a coke');a.message('checkout');a.message('collection');a.message('Test Person');a.message('07700900124');a.message('confirm');a.pay();
assert.equal(W.readOrders(storage).length,2);for(const status of ['Accepted','Preparing','Ready','Completed'])assert.equal(W.advanceOrder(storage,a.order.id).status,status);
console.log('PASS local state engine: natural order, penny totals, ambiguity/atomic rejection, removal, validation, delivery, collection, mock payment, status progression, storage.');
