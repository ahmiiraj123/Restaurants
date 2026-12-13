(() => {
 const labelRole=r=>({owner:'Owner',manager:'Manager',kitchen:'Kitchen',waiter:'Waiter'})[r]||'Staff';
 const field=id=>document.getElementById(id);
 function message(text){const status=field('ttHeaderStatus');if(status){status.hidden=false;status.textContent=text;}}
 function useAccount(db,session,member,options={}){
  const email=session?.user?.email;
  if(!session?.user||!member?.is_active)return;
  const who=field('who'),reset=field('ttResetPassword'),exit=field('ttHeaderLogout');
  if(who){who.textContent=labelRole(member.role)+(email?' · '+email:'');who.hidden=false;}
  if(reset&&email){
   reset.hidden=false;
   reset.onclick=async()=>{
    if(!window.confirm('Send a password reset link to your signed-in address: '+email+'?'))return;
    reset.disabled=true;message('Sending password reset link…');
    try{
     const redirectTo=new URL('admin.html',location.href).href;
     const result=await db.auth.resetPasswordForEmail(email,{redirectTo});
     message(result.error?'Could not send the link. Please try again.':'Password reset link sent. Check your inbox.');
    }catch(e){message('Could not send the link. Please try again.')}
    finally{reset.disabled=false;}
   };
  }
  if(exit&&options.handleSignOut){
   exit.hidden=false;
   exit.onclick=async()=>{
    exit.disabled=true;
    try{
     const result=await db.auth.signOut();
     if(result.error)throw result.error;
     location.replace(new URL('admin.html',location.href).href);
    }catch(e){message('Could not sign out. Please try again.');exit.disabled=false;}
   };
  }
 }
 window.TTStaffHeader=Object.freeze({useAccount});
})();
