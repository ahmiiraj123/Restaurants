import webpush from "npm:web-push@3.6.7";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const SITE = "https://ahmiiraj123.github.io/Restaurants/";
const stage: Record<string,string> = {
  accepted: "Your order has been accepted.", preparing: "Your order is being prepared.",
  prepared: "Your order has been prepared.", ready: "Your order is ready.",
  served: "Your order has been served.", completed: "Your order is complete.",
  cancelled: "Your order has been cancelled."
};
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const providerHost = /^(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.push\.apple\.com|[a-z0-9.-]+\.notify\.windows\.com)$/;

export function allowedEndpoint(raw: string) {
  try {
    const u = new URL(raw);
    return u.protocol === "https:" && !u.port && !u.username && !u.password && !u.hash &&
      providerHost.test(u.hostname) && u.pathname !== "/";
  } catch { return false; }
}

type Job = {
  id:string; lease:string; status:string; endpoint:string; p256dh:string; auth:string;
  order_id:string|null; order_number:number|null; qr_token:string|null; access_token:string|null; session_id:string|null;
};

export function payloadFor(job: Job) {
  if (job.status === "test") return {
    title:"Table & Thyme", body:"Test notification. No customer order was changed.",
    tag:"tt-test", url:new URL("settings.html#notifications",SITE).href
  };
  if (!job.order_id || !uuid.test(job.order_id) || !Object.hasOwn(stage,job.status)) return null;
  const url = new URL("order-status.html", SITE);
  url.searchParams.set("order",job.order_id);
  if(job.access_token && uuid.test(job.access_token)) url.searchParams.set("access",job.access_token);
  else if(job.qr_token && uuid.test(job.qr_token)) {
    url.searchParams.set("table",job.qr_token);
    if(job.session_id && uuid.test(job.session_id))url.searchParams.set("session",job.session_id);
  } else return null;
  const label = job.order_number == null ? "Table & Thyme" : "Table & Thyme • Order #"+job.order_number;
  return {title:label,body:stage[job.status],tag:"tt-order-"+job.order_id,url:url.href};
}

async function rpc(name:string,args:Record<string,unknown>) {
  const response=await fetch(SUPABASE_URL+"/rest/v1/rpc/"+name,{
    method:"POST",headers:{apikey:SERVICE_KEY,Authorization:"Bearer "+SERVICE_KEY,"content-type":"application/json"},
    body:JSON.stringify(args),signal:AbortSignal.timeout(8000),redirect:"error"
  });
  if(!response.ok) throw new Error("rpc_"+response.status);
  const body=await response.text();
  return body?JSON.parse(body):null;
}
type State = "ok"|"drop"|"gone"|"retry";
async function deliver(job:Job, pub:string, priv:string):Promise<State> {
  const payload=payloadFor(job);
  if(!payload||!allowedEndpoint(job.endpoint))return "drop";
  let request;
  try {
    request=webpush.generateRequestDetails({endpoint:job.endpoint,keys:{p256dh:job.p256dh,auth:job.auth}},JSON.stringify(payload),{
      TTL:job.status==="test"?180:900,urgency:job.status==="ready"?"high":"normal",contentEncoding:"aes128gcm",
      vapidDetails:{subject:"https://ahmiiraj123.github.io/Restaurants/",publicKey:pub,privateKey:priv}
    });
  } catch { return "drop"; }
  try {
    const headers=new Headers(request.headers);
    headers.delete("Content-Length");
    const response=await fetch(job.endpoint,{method:"POST",headers,body:request.body as unknown as BodyInit,
      redirect:"error",signal:AbortSignal.timeout(5500)});
    await response.body?.cancel().catch(()=>{});
    if(response.ok)return "ok";
    if(response.status===404||response.status===410)return "gone";
    return response.status>=500||[401,403,408,429].includes(response.status)?"retry":"drop";
  } catch { return "retry"; }
}

function answer(status:number,value:unknown) {
  return Response.json(value,{status,headers:{"cache-control":"no-store"}});
}
Deno.serve(async request=>{
  if(request.method!=="POST")return answer(405,{error:"method"});
  const k=request.headers.get("x-tt-job-token");
  if(!k||!/^[a-f0-9]{64}$/.test(k))return answer(401,{error:"unauthorized"});
  if(!SUPABASE_URL||!SERVICE_KEY)return answer(503,{error:"unavailable"});
  let claimed;
  try{ claimed=await rpc("tt_push_claim",{p_job_token:k,p_limit:12}); }
  catch(e){return answer(/^rpc_(401|403)$/.test(String((e as Error).message))?401:503,{error:"not available"});}
  const jobs:Job[]=Array.isArray(claimed?.jobs)?claimed.jobs:[];
  const results=await Promise.all(jobs.map(async job=>{
    const result=await deliver(job,claimed.public_key,claimed.private_key);
    try{await rpc("tt_push_finish",{p_id:job.id,p_lease:job.lease,p_result:result});}
    catch{return "unconfirmed";}
    return result;
  }));
  return answer(200,{claimed:jobs.length,accepted:results.filter(x=>x==="ok").length});
});
