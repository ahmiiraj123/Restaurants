/* Manual mute lasts only for this page instance, not a reload. */
(() => {
  const button = document.getElementById('customerSoundToggle');
  if (!button || new URLSearchParams(location.search).get('receipt') === '1') return;
  const Audio = window.AudioContext || window.webkitAudioContext;
  if (!Audio) { button.hidden = true; return; }
  let audio, muted = false;
  const available = () => !document.body.classList.contains('receipt-only');
  function updateButton() {
    const on = !muted && audio?.state === 'running';
    button.textContent = on ? 'Disable sound' : 'Enable sound';
    button.dataset.soundState = muted ? 'muted' : on ? 'enabled' : 'waiting';
  }
  function unlock() {
    if (muted || !available() || audio?.state === 'running') return;
    try {
      if (!audio || audio.state === 'closed') {
        audio = new Audio();
        audio.addEventListener('statechange', updateButton);
      }
      audio.resume().then(updateButton, updateButton);
      updateButton();
    } catch { updateButton(); }
  }
  function setMuted(value) {
    muted = value;
    if (muted && audio?.state === 'running') audio.suspend().catch(() => {});
    updateButton();
  }
  button.addEventListener('click', () => {
    if (!muted && audio?.state === 'running') setMuted(true);
    else { setMuted(false); unlock(); }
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
})();
