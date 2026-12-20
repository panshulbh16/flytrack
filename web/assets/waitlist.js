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
    const response = await fetch("https://ovilmvrxgqdaapafqqix.supabase.co/functions/v1/waitlist", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: email.value.trim() }),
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
