(() => {
  const choice = document.getElementById('measurement');
  const blocked = () => navigator.globalPrivacyControl === true || navigator.doNotTrack === '1' || window.doNotTrack === '1';
  if (!choice || location.origin !== 'https://flightnudge.com' ||
      !['/', '/index.html'].includes(location.pathname) || blocked()) return;

  const sent = new Set();
  let allowed = false;
  function reset() {
    allowed = false;
    for (const radio of choice.elements) radio.checked = false;
    choice.hidden = blocked();
  }
  reset();
  window.addEventListener('pageshow', reset);

  function count(event) {
    if (!allowed || sent.has(event) || blocked() || document.visibilityState !== 'visible') return;
    sent.add(event);
    // Never wait for a response, retry a lost event or alter navigation.
    try {
      fetch('https://ovilmvrxgqdaapafqqix.supabase.co/functions/v1/homepage-count', {
        method: 'POST', body: event, keepalive: true, credentials: 'omit',
        referrerPolicy: 'no-referrer', cache: 'no-store', redirect: 'error'
      }).catch(() => {});
    } catch { /* Measurement is optional. */ }
  }
  choice.addEventListener('change', e => {
    allowed = e.isTrusted && e.target.checked && e.target.value === 'allow';
    if (allowed) count('view');
  });
  function activate(e) {
    if (!e.isTrusted || e.defaultPrevented || e.button !== (e.type === 'click' ? 0 : 1)) return;
    if (e.target.closest?.('a[href]')?.href === 'https://apps.apple.com/app/id6845863471') count('store');
  }
  window.addEventListener('click', activate);
  window.addEventListener('auxclick', activate);
})();
