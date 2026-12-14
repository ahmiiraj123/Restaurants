/* Staff-only test; does not enroll this browser for customer order updates. */
(() => {
  'use strict';
  const bound = new WeakSet(), cooldown = 30000;
  const iphoneHelp = 'On iPhone or iPad, use Share → Add to Home Screen, open the new icon, then sign in and return to Settings → Notifications.';
  function support() {
    const nav = window.navigator;
    const ios = /iPad|iPhone|iPod/i.test(nav.userAgent) || (nav.platform === 'MacIntel' && nav.maxTouchPoints > 1);
    if (ios && !nav.standalone && !window.matchMedia('(display-mode: standalone)').matches && !window.matchMedia('(display-mode: fullscreen)').matches) return iphoneHelp;
    if (!window.isSecureContext) return 'Use the secure HTTPS site to test browser notifications.';
    if (!('serviceWorker' in nav) || !window.Notification ||
      !('PushManager' in window || 'pushManager' in (window.ServiceWorkerRegistration?.prototype || {}))) {
      return ios ? iphoneHelp : 'This browser cannot receive Web Push. Try a supported browser on this device.';
    }
    return '';
  }
  function vapidKey(value) {
    if (typeof value !== 'string' || !/^[a-z0-9_-]+={0,2}$/i.test(value)) throw new Error('key');
    const key = value.replace(/=+$/, '').replace(/-/g, '+').replace(/_/g, '/');
    const bytes = Uint8Array.from(atob(key.padEnd(Math.ceil(key.length / 4) * 4, '=')), c => c.charCodeAt(0));
    if (bytes.length !== 65 || bytes[0] !== 4) throw new Error('key');
    return bytes;
  }
  function withDeadline(promise, millis) {
    let timeout;
    return Promise.race([promise, new Promise((_, reject) => { timeout = setTimeout(() => reject(new Error('worker')), millis); })])
      .finally(() => clearTimeout(timeout));
  }
  async function prepareRegistration() {
    const script = new URL('./customer-order-sw.js', document.baseURI);
    const scope = new URL('./', script).href;
    const registration = await withDeadline(navigator.serviceWorker.register(script.href, {scope}), 8000);
    const active = registration.active ? registration : await withDeadline(navigator.serviceWorker.ready, 8000);
    if (active.scope !== scope || !active.pushManager) throw new Error('worker');
    return active;
  }
  function bind({button, status, db, canTest}) {
    if (!button || !status || bound.has(button)) return;
    bound.add(button);
    let busy = false, until = 0, timer = null;
    const set = (message, kind = '') => { status.textContent = message; status.dataset.state = kind; };
    function updateButton() {
      button.disabled = busy || !!support() || Date.now() < until;
      button.setAttribute('aria-busy', String(busy));
    }
    function setCooldown() {
      until = Date.now() + cooldown;
      clearTimeout(timer);
      timer = setTimeout(updateButton, cooldown);
    }
    const unsupported = support();
    if (unsupported) set(unsupported, 'info');
    updateButton();
    button.addEventListener('click', async () => {
      if (busy || Date.now() < until) return;
      if (!canTest()) { set('Only an active owner or manager can send a test from here.', 'error'); return; }
      const unsupportedNow = support();
      if (unsupportedNow) { set(unsupportedNow, 'info'); updateButton(); return; }
      if (Notification.permission === 'denied') {
        set('Notifications are blocked. Allow them in your browser or phone settings, then try again.', 'error');
        return;
      }
      busy = true;
      updateButton();
      set('Preparing the test on this device…');
      let stage = 'permission';
      try {
        // The permission request must begin in the original tap, before awaiting any network work.
        const permission = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
        if (permission !== 'granted') {
          set(permission === 'denied' ? 'Notifications are blocked. Allow them in your browser or phone settings, then try again.' : 'No permission was granted. Select Send test notification to try again.', 'error');
          return;
        }
        stage = 'subscription';
        const registration = await prepareRegistration();
        let subscription = await registration.pushManager.getSubscription();
        if (!subscription) {
          stage = 'configuration';
          const keyResult = await db.rpc('tt_push_public_key');
          if (keyResult.error) throw keyResult.error;
          const key = vapidKey(keyResult.data);
          stage = 'subscription';
          subscription = await registration.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: key});
        }
        const data = subscription?.toJSON();
        if (typeof data?.endpoint !== 'string' || !data.keys?.p256dh || !data.keys?.auth) throw new Error('subscription');
        if (!canTest()) { set('This session no longer has permission to send a test.', 'error'); return; }
        stage = 'enqueue';
        const reply = await db.rpc('tt_push_test', {p_endpoint: data.endpoint, p_p256dh: data.keys.p256dh, p_auth: data.keys.auth});
        if (reply.error) throw reply.error;
        if (reply.data !== true) throw new Error('unconfirmed');
        setCooldown();
        set('Test notification queued. Check your notification centre on this device. Allow 30 seconds before trying again.', 'success');
      } catch (error) {
        if (stage === 'enqueue' && (/rate limit|30 seconds|too many|wait.*second/i.test(error?.message || '') || ['429','P4290','PT429'].includes(String(error?.code)))) {
          setCooldown(); set('A test was requested recently. Wait 30 seconds before trying again.', 'info');
        } else if (stage === 'enqueue') {
          set(String(error?.code) === '42501' ? 'This account cannot send test notifications.' : 'Could not confirm that the test was queued. Wait a moment before trying again.', 'error');
        } else if (stage === 'configuration') set('Push notifications are not configured yet. Try again later.', 'error');
        else if (stage === 'permission') set('Could not request notification permission. Check this browser’s settings.', 'error');
        else set('This device could not start Web Push. Check notification permissions, reload, and try again.', 'error');
      } finally {
        busy = false;
        updateButton();
      }
    });
  }
  window.TTStaffPushTest = Object.freeze({bind});
})();
