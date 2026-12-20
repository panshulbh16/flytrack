"use strict";
const {SUPABASE_URL:base,SUPABASE_ANON_KEY:apikey}=window.FLIGHTNUDGE_SHARE_CONFIG;
const el=id=>document.getElementById(id);
const form=el("checkout"),email=el("email"),code=el("code"),statusLine=el("status");
let token;
async function post(path,body,bearer){
 const headers={apikey,"Content-Type":"application/json"};
 if(bearer)headers.Authorization="Bearer "+bearer;
 const res=await fetch(base+path,{method:"POST",headers,body:JSON.stringify(body),redirect:"error",cache:"no-store"});
 if(!res.ok)throw Error();
 return res.json();
}
if(new URLSearchParams(location.search).has("return")){
 form.hidden=true;
 statusLine.textContent="Check your payment receipt. Once payment is confirmed, reopen FlightNudge to sync your pass. If it’s missing, contact support before paying again.";
}
el("reset").onclick=()=>location.reload();
form.onsubmit=async event=>{
 event.preventDefault();
 const submit=el("submit");
 submit.disabled=true;
 statusLine.textContent="";
 try{
  if(!email.readOnly){
   // Supabase Auth verifies this token when CAPTCHA is enabled in Auth settings.
   const sitekey = form.dataset?.sitekey;
   const captcha = sitekey ? { gotrue_meta_security: {
     captcha_token: await window.flightChallenge(sitekey, "checkout")
   }} : {};
   await post("/auth/v1/otp",{email:email.value.trim(),create_user:false,...captcha});
   email.readOnly=true;
   code.required=true;
   el("verify").hidden=el("reset").hidden=false;
   submit.textContent="Verify and continue to payment";
   statusLine.textContent="Enter the code sent to your saved email.";
   code.focus();
   return;
  }
  if(!token){
   const session=await post("/auth/v1/verify",{email:email.value.trim(),token:code.value,type:"email"});
   if(!session.access_token||session.user?.email?.toLowerCase()!==email.value.trim().toLowerCase())throw Error();
   token=session.access_token;
   code.required=false;
   code.value="";
   el("verify").hidden=true;
   submit.textContent="Continue to payment";
  }
  const {url}=await post("/functions/v1/create-checkout",Object.fromEntries(new FormData(form)),token);
  const target=new URL(url);
  if(target.protocol!=="https:"||!["rzp.io","rzp.lt","razorpay.com","checkout.dodopayments.com","test.checkout.dodopayments.com"].includes(target.host))throw Error();
  location.assign(target.href);
 }catch{
  statusLine.textContent=token?"Checkout is unavailable. Try again later or choose the other payment provider.":"Couldn’t verify your saved account. Check the email and code or save your account in the app first.";
 }finally{submit.disabled=false;}
};
