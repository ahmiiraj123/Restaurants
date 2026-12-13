/* Remember enabled sound in this tab. Manual mute still applies only to the current page load. */
(() => {
  const button = document.getElementById('customerSoundToggle');
  if (!button || new URLSearchParams(location.search).get('receipt') === '1') return;
  const Audio = window.AudioContext || window.webkitAudioContext;
  if (!Audio) { button.hidden = true; return; }
  const preferenceKey = 'tt-customer-sound-enabled';
  let audio, muted = false, wanted = false;
  try { wanted = sessionStorage.getItem(preferenceKey) === '1'; } catch {}
  const available = () => !document.body.classList.contains('receipt-only');
  function rememberEnabled() {
    wanted = true;
    try { sessionStorage.setItem(preferenceKey, '1'); } catch {}
  }
  function updateButton() {
    const on = !muted && wanted;
    const playingAllowed = audio?.state === 'running';
    button.textContent = on ? 'Disable sound' : 'Enable sound';
    button.setAttribute('aria-pressed', String(on));
    button.dataset.soundState = muted ? 'muted' : on ? playingAllowed ? 'enabled' : 'armed' : 'waiting';
    button.title = on && !playingAllowed ? 'Sound is on. Your browser may need a tap anywhere on this page before it can play.' : '';
  }
  function onAudioState() {
    if (!muted && audio?.state === 'running') rememberEnabled();
    updateButton();
  }
  function unlock() {
    if (muted || !available()) return;
    if (audio?.state === 'running') { onAudioState(); return; }
    try {
      if (!audio || audio.state === 'closed') {
        audio = new Audio();
        audio.addEventListener('statechange', onAudioState);
      }
      audio.resume().then(onAudioState, updateButton);
      onAudioState();
    } catch { updateButton(); }
  }
  function setMuted(value) {
    muted = value;
    if (muted && audio?.state === 'running') audio.suspend().catch(() => {});
    updateButton();
  }
  button.addEventListener('click', () => {
    if (!muted && wanted) setMuted(true);
    else { setMuted(false); rememberEnabled(); unlock(); updateButton(); }
  });
  for (const event of ['click', 'pointerup', 'touchend', 'keydown', 'wheel', 'scroll']) {
    document.addEventListener(event, e => {
      if (!e.isTrusted || button.contains(e.target) || e.key === 'Escape') return;
      if ((event === 'wheel' || event === 'scroll') && !navigator.userActivation?.hasBeenActive) return;
      unlock();
    }, { passive: true, capture: true });
  }
  window.playCustomerOrderSound = () => {
    if (muted || !available() || audio?.state !== 'running') return;
    const now = audio.currentTime;
    [0, 0.22].forEach((offset, i) => {
      const oscillator = audio.createOscillator(), gain = audio.createGain();
      oscillator.type = 'sine';
      oscillator.frequency.value = i ? 1046 : 784;
      gain.gain.setValueAtTime(0.0001, now + offset);
      gain.gain.exponentialRampToValueAtTime(0.18, now + offset + 0.025);
      gain.gain.exponentialRampToValueAtTime(0.0001, now + offset + 0.18);
      oscillator.connect(gain);
      gain.connect(audio.destination);
      oscillator.start(now + offset);
      oscillator.stop(now + offset + 0.2);
    });
  };
  updateButton();
  if (wanted) unlock();
})();
