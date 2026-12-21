const form = document.querySelector("#waitlist");
const email = form.querySelector("input");
const button = form.querySelector("button");
const message = form.querySelector("output");
form.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (button.disabled) return;
  button.disabled = email.readOnly = true;
  message.textContent = "Joining…";
  try {
    const captchaToken = await challenge(form.dataset.sitekey, "waitlist");
    const response = await fetch("https://ovilmvrxgqdaapafqqix.supabase.co/functions/v1/waitlist", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: email.value.trim(), captchaToken }),
      signal: AbortSignal.timeout(12000),
    });
    if (response.status !== 204) throw new Error();
    form.reset();
    form.querySelector("label").hidden = button.hidden = true;
    message.textContent = "Thank you! You’re on the waitlist.";
  } catch {
    message.textContent = "Couldn’t join. Please try again or email us.";
    button.disabled = email.readOnly = false;
  }
});
form.hidden = false;
let loading;
function loadWidget() {
    return loading ??= new Promise((resolve, reject)=>{
        const script = document.createElement("script");
        script.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
        script.onload = ()=>{
            const api = window.turnstile;
            if (api) resolve(api);
            else reject(new Error("Verification unavailable."));
        };
        script.onerror = ()=>{
            loading = undefined;
            reject(new Error("Verification unavailable. Please retry."));
        };
        document.head.append(script);
    });
}
async function challenge(sitekey, action) {
    if (!sitekey) return "";
    const api = await loadWidget();
    const dialog = document.createElement("dialog");
    dialog.style.width = "min(310px, 85vw)";
    dialog.setAttribute("aria-label", "Security check");
    document.body.append(dialog);
    dialog.showModal();
    return new Promise((resolve, reject)=>{
        let id;
        function finish(token) {
            clearTimeout(timer);
            if (id) api.remove(id);
            dialog.remove();
            if (token) resolve(token);
            else reject(new Error("Verification failed. Please retry."));
        }
        const timer = setTimeout(()=>finish(), 120000);
        dialog.oncancel = ()=>finish();
        try {
            id = api.render(dialog, {
                sitekey,
                action,
                size: "flexible",
                callback: finish,
                "error-callback": ()=>finish(),
                "expired-callback": ()=>finish()
            });
        } catch  {
            finish();
        }
    });
}

window.flightChallenge = challenge;
