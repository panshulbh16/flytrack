// Keep the code in the fragment. Opening or previewing this page never accepts an invite.
function renderInvite() {
  const value = location.hash.slice(1).toUpperCase();
  const valid = /^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{4}-?[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{4}$/.test(value);
  const code = document.getElementById('code');
  const open = document.getElementById('open');
  const copy = document.getElementById('copy');
  const status = document.getElementById('status');
  document.getElementById('invite').hidden = !valid;
  document.getElementById('missing').hidden = valid;
  status.textContent = '';
  code.textContent = '';
  open.removeAttribute('href');
  copy.onclick = null;
  if (!valid) return;
  const raw = value.replace('-', '');
  code.textContent = raw.slice(0, 4) + '-' + raw.slice(4);
  open.href = 'flightnudge://friend?code=' + raw;
  copy.onclick = async () => {
    try {
      await navigator.clipboard.writeText(code.textContent);
      status.textContent = 'Code copied';
    } catch {
      status.textContent = 'Press and hold the code to copy it.';
    }
  };
}
window.addEventListener('hashchange', renderInvite);
renderInvite();
