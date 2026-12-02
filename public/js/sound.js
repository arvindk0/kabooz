// Subtle Web Audio API synthesizer with distinct audio signatures per Kabooz action

class SoundFX {
  constructor() {
    this.enabled = true;
    this.ctx = null;
  }

  toggle() {
    this.enabled = !this.enabled;
    return this.enabled;
  }

  ensureCtx() {
    if (!this.enabled) return null;
    if (!this.ctx) {
      const AudioCtx = window.AudioContext || window.webkitAudioContext;
      if (AudioCtx) this.ctx = new AudioCtx();
    }
    if (this.ctx && this.ctx.state === 'suspended') {
      this.ctx.resume().catch(() => {});
    }
    return this.ctx;
  }

  tone(freq, duration = 0.08, type = 'sine', gainVal = 0.06, delay = 0) {
    const ctx = this.ensureCtx();
    if (!ctx) return;

    const now = ctx.currentTime + delay;
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.type = type;
    osc.frequency.setValueAtTime(freq, now);
    gain.gain.setValueAtTime(gainVal, now);
    gain.gain.exponentialRampToValueAtTime(0.0001, now + duration);
    osc.connect(gain);
    gain.connect(ctx.destination);
    osc.start(now);
    osc.stop(now + duration);
  }

  // Soft lift when drawing a card
  cardFlip() {
    this.tone(410, 0.045, 'triangle', 0.045, 0);
  }

  // Dry single flick: Draw Pile -> Discard directly (hand untouched!)
  deckDiscard() {
    this.tone(500, 0.04, 'triangle', 0.05, 0);
    this.tone(330, 0.05, 'triangle', 0.04, 0.03);
  }

  // Warm ascending two-note chime: Took visible Discard card -> Hand!
  discardTakeSwap() {
    this.tone(440, 0.09, 'sine', 0.07, 0);
    this.tone(659.25, 0.13, 'sine', 0.075, 0.075);
  }

  // Soft double slide: Blind Draw Pile -> Hand swap
  blindSwap() {
    this.tone(310, 0.06, 'triangle', 0.055, 0);
    this.tone(415, 0.065, 'triangle', 0.05, 0.055);
    this.tone(355, 0.05, 'triangle', 0.035, 0.11);
  }

  // Gentle crystalline ping: 7/8 or 9/10 peek
  peek() {
    this.tone(880, 0.09, 'sine', 0.05, 0);
    this.tone(1174.66, 0.08, 'sine', 0.035, 0.055);
  }

  // Smooth swap arc: Jack / Queen / King swap
  twoCardSwap() {
    this.tone(370, 0.08, 'sine', 0.06, 0);
    this.tone(554.37, 0.09, 'sine', 0.06, 0.065);
    this.tone(440, 0.1, 'sine', 0.05, 0.13);
  }

  snap() {
    this.tone(720, 0.06, 'square', 0.05, 0);
    this.tone(980, 0.08, 'triangle', 0.06, 0.05);
  }

  penalty() {
    this.tone(240, 0.14, 'sawtooth', 0.06, 0);
    this.tone(175, 0.18, 'sawtooth', 0.06, 0.12);
  }

  kaboo() {
    this.tone(523.25, 0.11, 'triangle', 0.08, 0);
    this.tone(659.25, 0.11, 'triangle', 0.08, 0.09);
    this.tone(783.99, 0.18, 'triangle', 0.09, 0.18);
  }

  effect() {
    this.tone(600, 0.07, 'sine', 0.06, 0);
    this.tone(820, 0.09, 'sine', 0.06, 0.06);
  }
}

export const sound = new SoundFX();
