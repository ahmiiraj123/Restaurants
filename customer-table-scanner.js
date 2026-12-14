/* Table scanner: frames stay in this browser. Only the restaurant's own table links are accepted. */
const decoderURL=new URL("./vendor/jsqr-1.4.0.js",import.meta.url);
const decoderIntegrity="sha384-b5Ya4Bq3qCyz39m2ISh+4DxjAIljdeFwK/BsXLuj9gugaNwAcj/ia15fxNZL9Nlx";
const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const inviteKeys=new Set(["session_join_code","join_code"]);

export function validatedTableURL(raw,here){
 if(typeof raw!=="string"||raw.length>2048||!/^https:\/\//i.test(raw.trim()))return null;
 try{
  const base=new URL("./",here),read=new URL(raw.trim());
  if(base.protocol!=="https:"||read.origin!==base.origin||read.username||read.password||read.hash)return null;
  if(read.pathname!==base.pathname&&read.pathname!==base.pathname+"index.html")return null;
  const params=read.searchParams,table=params.getAll("table");
  if(table.length!==1||!uuid.test(table[0]))return null;
  let invite=null;
  for(const [key,value] of params){
   if(key==="table")continue;
   if(!inviteKeys.has(key)||invite||!/^\d{6}$/.test(value))return null;
   invite=[key,value];
  }
  base.searchParams.set("table",table[0].toLowerCase());
  if(invite)base.searchParams.set(...invite);
  return base.href;
 }catch{return null}
}

let decoder;
function loadDecoder(){
 if(typeof window.jsQR==="function")return Promise.resolve(window.jsQR);
 if(!decoder){
  decoder=new Promise((resolve,reject)=>{
   const script=document.createElement("script");
   function finish(ok){
    clearTimeout(timeout);
    script.onload=script.onerror=null;
    if(ok&&typeof window.jsQR==="function")resolve(window.jsQR);
    else{script.remove();reject(new Error("QR decoder could not load"));}
   }
   const timeout=setTimeout(()=>finish(false),10000);
   script.src=decoderURL.href;script.integrity=decoderIntegrity;script.async=true;
   script.onload=()=>finish(true);script.onerror=()=>finish(false);
   document.head.append(script);
  }).catch(error=>{decoder=null;throw error;});
 }
 return decoder;
}

function initialise(){
 const el=id=>document.getElementById(id);
 const launch=el("ttTableScan"),dialog=el("ttScannerDialog");
 if(!launch||!dialog)return;
 const close=el("ttScanClose"),camera=el("ttScanStart"),stop=el("ttScanStop"),manual=el("ttScanForm"),input=el("ttScanLink"),video=el("ttScanVideo"),status=el("ttScanStatus");
 const canvas=document.createElement("canvas");
 let context,active=null,timer=0,generation=0,navigating=false,invalidAt=0;
 function message(text,error=false){status.textContent=text;status.dataset.error=String(error);}
 function clearStream(stream){for(const track of stream?.getTracks()||[])track.stop();}
 function stopCamera(){
  generation++;
  clearTimeout(timer);timer=0;
  clearStream(active);active=null;
  video.pause();video.srcObject=null;video.hidden=true;
  canvas.width=canvas.height=0;context=null;
  camera.disabled=false;stop.hidden=true;
 }
 function openTable(raw){
  if(navigating)return true;
  const url=validatedTableURL(raw,location.href);
  if(!url)return false;
  navigating=true;stopCamera();input.value="";message("Opening your table…");
  location.assign(url);
  return true;
 }
 function capture(useQR,g){
  if(g!==generation||!dialog.open||document.hidden)return;
  if(video.readyState>=2&&video.videoWidth>0&&video.videoHeight>0)try{
   const scale=Math.min(1,640/Math.max(video.videoWidth,video.videoHeight));
   const w=Math.max(1,Math.round(video.videoWidth*scale)),h=Math.max(1,Math.round(video.videoHeight*scale));
   if(canvas.width!==w||canvas.height!==h){canvas.width=w;canvas.height=h;}
   if(!context)context=canvas.getContext("2d",{willReadFrequently:true});
   if(context){
    context.drawImage(video,0,0,w,h);
    const frame=context.getImageData(0,0,w,h);
    const code=useQR(frame.data,w,h,{inversionAttempts:"dontInvert"});
    if(code?.data){
     if(openTable(code.data))return;
     if(Date.now()-invalidAt>4000){invalidAt=Date.now();message("That is not a Table & Thyme table QR. Point the camera at the printed table code.",true);}
    }
   }
  }catch{} // A switching camera can yield an empty frame; keep the manual fallback available.
  timer=setTimeout(()=>capture(useQR,g),235);
 }
 async function startCamera(){
  if(camera.disabled||!dialog.open||navigating)return;
  if(!window.isSecureContext||!navigator.mediaDevices?.getUserMedia){
   message("Camera access is unavailable here. Paste the printed table link below instead.",true);return;
  }
  stopCamera();const g=generation;
  camera.disabled=true;stop.hidden=false;
  message("Allow camera access to scan the QR on your table.");
  try{
   const stream=await navigator.mediaDevices.getUserMedia({audio:false,video:{facingMode:{ideal:"environment"},width:{ideal:1280},height:{ideal:720}}});
   if(g!==generation||!dialog.open||document.hidden){clearStream(stream);return;}
   active=stream;video.muted=true;video.playsInline=true;video.srcObject=stream;video.hidden=false;
   message("Preparing the QR scanner…");
   await video.play();
   const useQR=await loadDecoder();
   if(g!==generation||!dialog.open||document.hidden)return;
   message("Hold the table QR inside the camera view.");
   capture(useQR,g);
  }catch{
   if(g!==generation)return;
   stopCamera();message("Could not open the scanner. Check camera permission, or paste the table link below.",true);
  }
 }
 launch.onclick=()=>{
  if(dialog.open)return;
  navigating=false;invalidAt=0;message("Choose Start camera, or paste the link from your table QR.");
  if(typeof dialog.showModal==="function")dialog.showModal();else{dialog.setAttribute("open","");dialog.setAttribute("aria-modal","true");}
  camera.focus();
 };
 close.onclick=()=>{stopCamera();input.value="";if(typeof dialog.close==="function")dialog.close();else{dialog.removeAttribute("open");launch.focus();}};
 camera.onclick=()=>void startCamera();
 stop.onclick=()=>{stopCamera();message("Camera off. Start it again or paste the table link.");camera.focus();};
 dialog.addEventListener("close",()=>{stopCamera();input.value="";if(!navigating)launch.focus();});
 dialog.addEventListener("cancel",stopCamera);
 manual.addEventListener("submit",event=>{
  event.preventDefault();
  if(!openTable(input.value)){message("Paste a valid Table & Thyme table QR link.",true);input.focus();}
 });
 window.addEventListener("pagehide",stopCamera);
 document.addEventListener("visibilitychange",()=>{
  if(document.hidden&&dialog.open){stopCamera();message("Camera paused. Tap Start camera when you return.");}
 });
}
if(typeof document!=="undefined")initialise();
