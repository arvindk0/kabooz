import { sound } from './sound.js';

const SUIT_SYMBOLS = {
  spades: '♠',
  hearts: '♥',
  diamonds: '♦',
  clubs: '♣',
  red: '★',
  black: '★'
};

const EFFECT_BADGE = {
  peek_own: 'PEEK',
  peek_opponent: 'SPY',
  jack_swap: 'SWAP',
  queen_swap: 'Q-SWP',
  king_peek_swap: 'KING'
};

const state = {
  ws: null,
  connected: false,
  roomCode: null,
  playerId: null,
  sessionToken: null,
  game: null,
  selectedTargets: [],
  lastEventSeq: 0,
  summaryDismissedForRound: null,
  timerBaseTime: 0,
  reconnectAttempt: 0,
  slotHighlights: new Map(), // "pid:slot" => { kind, color, label, expiresAt }
  focusedOpponentId: null,
  lastActiveOpponentId: null,
  dualOpponentIds: null,     // [idA, idB] when showing 2 opponents side-by-side on mobile stage
  dualExpiresAt: 0,
  lastSpotlightMode: false
};

const $ = (id) => document.getElementById(id);

const els = {
  viewHome: $('view-home'),
  viewLobby: $('view-lobby'),
  viewTable: $('view-table'),
  headerSubtitle: $('header-subtitle'),
  roomBadgeWrap: $('room-badge-wrap'),
  headerRoomCode: $('header-room-code'),
  headerBotSpeed: $('header-bot-speed'),
  copyLinkBtn: $('copy-link-btn'),
  tableMenuBtn: $('table-menu-btn'),
  tableMenuDropdown: $('table-menu-dropdown'),
  menuRestartRound: $('menu-restart-round'),
  menuNewMatch: $('menu-new-match'),
  menuReturnLobby: $('menu-return-lobby'),
  menuBotSpeedRow: $('menu-bot-speed-row'),
  menuBotSpeed: $('menu-bot-speed'),
  menuLeaveTable: $('menu-leave-table'),
  scoreboardBtn: $('scoreboard-btn'),
  rulesBtn: $('rules-btn'),
  soundBtn: $('sound-btn'),
  toastContainer: $('toast-container'),
  fxLayer: $('fx-layer'),

  // Home
  playerNameInput: $('player-name-input'),
  quickSoloBtn: $('quick-solo-btn'),
  createRoomBtn: $('create-room-btn'),
  joinCodeInput: $('join-code-input'),
  joinRoomBtn: $('join-room-btn'),
  connectionPill: $('connection-pill'),

  // Lobby
  lobbyRoomCode: $('lobby-room-code'),
  lobbyCopyBtn: $('lobby-copy-btn'),
  inviteLinkInput: $('invite-link-input'),
  lobbyPlayerCount: $('lobby-player-count'),
  lobbyPlayerList: $('lobby-player-list'),
  addBotBtn: $('add-bot-btn'),
  settingJokers: $('setting-jokers'),
  settingTargetScore: $('setting-target-score'),
  settingBotSpeed: $('setting-bot-speed'),
  leaveLobbyBtn: $('leave-lobby-btn'),
  startGameBtn: $('start-game-btn'),
  waitingHostMsg: $('waiting-host-msg'),

  // Table
  statusBanner: $('status-banner'),
  statusPill: $('status-pill'),
  statusText: $('status-text'),
  statusTimer: $('status-timer'),
  opponentsArea: $('opponents-area'),
  drawCount: $('draw-count'),
  drawPileBtn: $('draw-pile-btn'),
  drawHint: $('draw-hint'),
  discardCount: $('discard-count'),
  discardPileBtn: $('discard-pile-btn'),
  discardHint: $('discard-hint'),
  topDiscardMount: $('top-discard-mount'),
  snapBtn: $('snap-btn'),
  drawnStaging: $('drawn-staging'),
  drawnLabel: $('drawn-label'),
  drawnCardMount: $('drawn-card-mount'),
  drawnActions: $('drawn-actions'),
  actionBar: $('action-bar'),
  mySeat: $('my-seat'),
  myName: $('my-name'),
  myBadges: $('my-badges'),
  myTotalScore: $('my-total-score'),
  myCards: $('my-cards'),

  // Sidebar
  kpiRound: $('kpi-round'),
  kpiTarget: $('kpi-target'),
  kpiLeader: $('kpi-leader'),
  kpiLeaderPts: $('kpi-leader-pts'),
  miniStandings: $('mini-standings'),

  // Modals
  summaryModal: $('summary-modal'),
  summaryEyebrow: $('summary-eyebrow'),
  summaryTitle: $('summary-title'),
  summarySubtitle: $('summary-subtitle'),
  summaryTbody: $('summary-tbody'),
  closeSummaryBtn: $('close-summary-btn'),
  inspectTableBtn: $('inspect-table-btn'),
  nextRoundBtn: $('next-round-btn'),
  summaryWaitingHost: $('summary-waiting-host'),
  scoreboardModal: $('scoreboard-modal'),
  scoreboardTbody: $('scoreboard-tbody'),
  rulesModal: $('rules-modal')
};

// Drag & Drop Runtime State
const drag = {
  pending: null,
  active: false,
  ghostEl: null,
  hintEl: null,
  sourceEl: null,
  targets: [], // [{ el, label, action }]
  hovered: null,
  suppressClickUntil: 0
};

// ============================================================================
// Utilities & Session Storage
// ============================================================================

function showToast(message, isError = false) {
  const el = document.createElement('div');
  el.className = `toast${isError ? ' error' : ''}`;
  el.textContent = message;
  els.toastContainer.appendChild(el);
  setTimeout(() => {
    el.style.opacity = '0';
    el.style.transition = 'opacity 0.25s';
    setTimeout(() => el.remove(), 260);
  }, 3000);
}

function getRoomCodeFromUrl() {
  const m = window.location.pathname.match(/^\/room\/([A-Za-z0-9]{4,8})$/i);
  return m ? m[1].toUpperCase() : null;
}

function inviteUrl(code) {
  return `${window.location.origin}/room/${code}`;
}

function saveSession(code, token, name) {
  try {
    localStorage.setItem(`kabooz_session_${code}`, JSON.stringify({ token, name }));
    if (name) localStorage.setItem('kabooz_name', name);
  } catch {
    // ignore
  }
}

function loadSession(code) {
  try {
    const raw = localStorage.getItem(`kabooz_session_${code}`);
    return raw ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
}

function clearSession(code) {
  if (!code) return;
  try {
    localStorage.removeItem(`kabooz_session_${code}`);
  } catch {
    // ignore
  }
}

function cardLabel(card) {
  if (!card) return 'Card';
  if (card.rank === 'JOKER') return card.suit === 'red' ? 'Red Joker' : 'Black Joker';
  return `${card.rank}${SUIT_SYMBOLS[card.suit] || ''}`;
}

function copyInviteLink() {
  if (!state.roomCode) return;
  const url = inviteUrl(state.roomCode);
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(url).then(() => {
      showToast(`Invite link copied! Room ${state.roomCode}`);
    }).catch(() => fallbackCopy(url));
  } else {
    fallbackCopy(url);
  }
}

function fallbackCopy(text) {
  const ta = document.createElement('textarea');
  ta.value = text;
  document.body.appendChild(ta);
  ta.select();
  document.execCommand('copy');
  ta.remove();
  showToast('Invite link copied!');
}

// ============================================================================
// WebSocket Connection
// ============================================================================

function connectWs() {
  const proto = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  const ws = new WebSocket(`${proto}//${window.location.host}/ws`);
  state.ws = ws;

  ws.addEventListener('open', () => {
    state.connected = true;
    state.reconnectAttempt = 0;
    els.connectionPill.textContent = '● Server Ready';
    els.connectionPill.classList.remove('offline');

    const targetCode = state.roomCode || getRoomCodeFromUrl();
    if (targetCode) {
      const saved = loadSession(targetCode);
      const token = state.sessionToken || (saved && saved.token);
      if (token) {
        send({
          action: 'join_room',
          room_code: targetCode,
          name: (saved && saved.name) || els.playerNameInput.value.trim(),
          session_token: token
        });
      }
    }
  });

  ws.addEventListener('message', (ev) => {
    let msg;
    try {
      msg = JSON.parse(ev.data);
    } catch {
      return;
    }

    if (msg.type === 'joined') {
      state.roomCode = msg.room_code;
      state.playerId = msg.player_id;
      state.sessionToken = msg.session_token;
      const me = msg.state.players.find((p) => p.id === msg.player_id);
      saveSession(msg.room_code, msg.session_token, me ? me.name : '');
      window.history.replaceState(null, '', `/room/${msg.room_code}`);
      applyGameState(msg.state);
    } else if (msg.type === 'state') {
      applyGameState(msg.state);
    } else if (msg.type === 'left') {
      clearSession(state.roomCode);
      state.roomCode = null;
      state.playerId = null;
      state.sessionToken = null;
      state.game = null;
      state.slotHighlights.clear();
      state.focusedOpponentId = null;
      state.lastActiveOpponentId = null;
      state.dualOpponentIds = null;
      state.dualExpiresAt = 0;
      els.tableMenuDropdown.hidden = true;
      window.history.replaceState(null, '', '/');
      render();
    } else if (msg.type === 'error') {
      if (msg.code === 'ROOM_NOT_FOUND') {
        clearSession(state.roomCode || getRoomCodeFromUrl());
        state.roomCode = null;
        state.sessionToken = null;
      }
      showToast(msg.message || 'Action failed', true);
    }
  });

  ws.addEventListener('close', () => {
    state.connected = false;
    els.connectionPill.textContent = 'Reconnecting…';
    els.connectionPill.classList.add('offline');
    const delay = Math.min(1000 * Math.pow(1.5, state.reconnectAttempt++), 6000);
    setTimeout(connectWs, delay);
  });
}

function send(payload) {
  if (!state.ws || state.ws.readyState !== WebSocket.OPEN) {
    showToast('Still connecting to server…', true);
    return;
  }
  state.ws.send(JSON.stringify(payload));
}

// ============================================================================
// Flying Card Animations & Live Slot Callouts
// ============================================================================

function addSlotHighlight(playerId, slotIndex, kind, color, label, durationMs = 4500) {
  state.slotHighlights.set(`${playerId}:${slotIndex}`, {
    kind,
    color,
    label,
    expiresAt: Date.now() + durationMs
  });
}

function pruneSlotHighlights() {
  const now = Date.now();
  let removed = false;
  for (const [k, v] of state.slotHighlights.entries()) {
    if (now >= v.expiresAt) {
      state.slotHighlights.delete(k);
      removed = true;
    }
  }
  return removed;
}

function animateCardFlight(fromSelector, toSelector, cardData = null, delayMs = 0) {
  const run = () => {
    const fromEl = document.querySelector(fromSelector);
    const toEl = document.querySelector(toSelector);
    if (!fromEl || !toEl) return;

    const r1 = fromEl.getBoundingClientRect();
    const r2 = toEl.getBoundingClientRect();
    if (r1.width === 0 || r2.width === 0) return;

    const flyer = cardData ? renderCardFace(cardData, true) : renderCardBack(true);
    flyer.classList.add('fx-card');
    const sx = r1.left + (r1.width - 52) / 2;
    const sy = r1.top + (r1.height - 74) / 2;
    const dx = r2.left + (r2.width - 52) / 2;
    const dy = r2.top + (r2.height - 74) / 2;

    flyer.style.transform = `translate(${sx}px, ${sy}px) scale(1.14)`;
    els.fxLayer.appendChild(flyer);

    // Smooth ~760ms glide with a gentle hover beat over the destination slot before settling
    requestAnimationFrame(() => {
      requestAnimationFrame(() => {
        flyer.style.transform = `translate(${dx}px, ${dy - 5}px) scale(1.07)`;
      });
    });

    setTimeout(() => {
      flyer.style.transition = 'transform 0.18s ease-out, opacity 0.22s ease';
      flyer.style.transform = `translate(${dx}px, ${dy}px) scale(1)`;
    }, 760);

    setTimeout(() => {
      flyer.style.opacity = '0';
      setTimeout(() => flyer.remove(), 230);
    }, 900);
  };

  if (delayMs > 0) setTimeout(run, delayMs);
  else run();
}

function processNewEventEffects(ev) {
  if (!ev) return;
  const t = ev.type;

  // Distinct audio signatures per action type
  if (t === 'kaboo' || t === 'counter_kaboo' || t === 'auto_kaboo') {
    sound.kaboo();
    showToast(ev.message);
  } else if (t === 'snap_claim' || t === 'snap_match' || t === 'snap_match_opponent') {
    sound.snap();
  } else if (t === 'snap_miss' || t === 'snap_penalty' || t === 'snap_timeout') {
    sound.penalty();
    showToast(ev.message, true);
  } else if (t === 'discard') {
    sound.deckDiscard();
  } else if (t === 'swap_drawn') {
    if (ev.source === 'discard') sound.discardTakeSwap();
    else sound.blindSwap();
  } else if (t === 'effect_peek') {
    sound.peek();
  } else if (t === 'effect_swap' || t === 'effect_queen_swap' || t === 'effect_king_swap') {
    sound.twoCardSwap();
    if (t === 'effect_king_swap') showToast(ev.message);
  } else if (t === 'effect_king_keep') {
    sound.effect();
    showToast(ev.message);
  } else if (t === 'draw_deck' || t === 'draw_discard') {
    sound.cardFlip();
  } else if (t === 'restart' || t === 'new_match') {
    state.slotHighlights.clear();
    showToast(ev.message);
  }

  // Slot Callouts + Smoother Staggered Card Flights
  if (t === 'discard' && ev.source === 'deck') {
    requestAnimationFrame(() => {
      animateCardFlight('[data-anchor="deck"]', '[data-anchor="discard"]', ev.discarded_card);
    });
  } else if (t === 'swap_drawn' && ev.actor_id != null && ev.slot_index != null) {
    const slotSel = `[data-anchor="slot:${ev.actor_id}:${ev.slot_index}"]`;
    if (ev.source === 'discard' && ev.taken_card) {
      addSlotHighlight(ev.actor_id, ev.slot_index, 'discard', 'emerald', `TOOK ${cardLabel(ev.taken_card)}`, 5500);
      requestAnimationFrame(() => {
        animateCardFlight('[data-anchor="discard"]', slotSel, ev.taken_card);
        animateCardFlight(slotSel, '[data-anchor="discard"]', ev.discarded_card, 200);
      });
    } else {
      addSlotHighlight(ev.actor_id, ev.slot_index, 'blind', 'amber', 'BLIND IN', 4500);
      requestAnimationFrame(() => {
        animateCardFlight('[data-anchor="deck"]', slotSel, null);
        animateCardFlight(slotSel, '[data-anchor="discard"]', ev.discarded_card, 200);
      });
    }
  } else if (t === 'effect_peek' && ev.target_player_id != null && ev.slot_index != null) {
    addSlotHighlight(ev.target_player_id, ev.slot_index, 'peek', 'violet', '👀 PEEKED', 4200);
  } else if ((t === 'effect_swap' || t === 'effect_queen_swap' || t === 'effect_king_swap') && Array.isArray(ev.targets) && ev.targets.length === 2) {
    const [a, b] = ev.targets;
    addSlotHighlight(a.player_id, a.slot_index, 'swap', 'sky', '⇄ SWAPPED', 4800);
    addSlotHighlight(b.player_id, b.slot_index, 'swap', 'sky', '⇄ SWAPPED', 4800);
    requestAnimationFrame(() => {
      const selA = `[data-anchor="slot:${a.player_id}:${a.slot_index}"]`;
      const selB = `[data-anchor="slot:${b.player_id}:${b.slot_index}"]`;
      animateCardFlight(selA, selB, null);
      animateCardFlight(selB, selA, null, 110);
    });
  } else if ((t === 'snap_match' || t === 'snap_match_opponent') && ev.target_player_id != null && ev.slot_index != null) {
    const slotSel = `[data-anchor="slot:${ev.target_player_id}:${ev.slot_index}"]`;
    requestAnimationFrame(() => {
      animateCardFlight(slotSel, '[data-anchor="discard"]', ev.discarded_card);
    });
  } else if (t === 'snap_give' && ev.actor_id != null && ev.target_player_id != null) {
    addSlotHighlight(ev.target_player_id, ev.slot_index, 'swap', 'amber', 'GIVEN CARD', 4500);
    requestAnimationFrame(() => {
      animateCardFlight(`[data-anchor="slot:${ev.actor_id}:${ev.source_slot}"]`, `[data-anchor="slot:${ev.target_player_id}:${ev.slot_index}"]`, null);
    });
  }
}

function applyGameState(next) {
  const prev = state.game;
  state.game = next;
  state.timerBaseTime = Date.now();

  const prevKey = prev ? `${prev.phase}|${prev.turn_subphase}|${prev.current_player_id}|${prev.pending_effect?.stage}|${prev.snap_state?.step}` : '';
  const nextKey = `${next.phase}|${next.turn_subphase}|${next.current_player_id}|${next.pending_effect?.stage}|${next.snap_state?.step}`;
  if (prevKey !== nextKey) {
    state.selectedTargets = [];
    cancelActiveDrag();
  }

  let newEvent = null;
  if (next.last_event && next.last_event.seq > state.lastEventSeq) {
    state.lastEventSeq = next.last_event.seq;
    newEvent = next.last_event;
  }

  if (next.phase === 'initial_peek' || next.phase === 'playing') {
    state.summaryDismissedForRound = null;
  }

  // Register slot callouts & update mobile spotlight BEFORE render so badges and flying anchors exist on this frame!
  updateMobileSpotlight(next, prev, newEvent);
  if (newEvent) {
    processNewEventEffects(newEvent);
  }

  render();
}

// ============================================================================
// Mobile Seat Rail + Dynamic Spotlight State (4+ players on portrait phones)
// ============================================================================

function isMobilePortraitViewport() {
  return window.innerWidth <= 720 && window.innerHeight >= window.innerWidth;
}

function isMobileSpotlightMode(g) {
  if (!g) return false;
  if (g.phase === 'lobby' || g.phase === 'round_over' || g.phase === 'match_over') return false;
  if (g.players.length < 4) return false; // Threshold: 4+ players (3+ opponents)
  return isMobilePortraitViewport();
}

function shortSeatName(name) {
  return String(name || '').replace(/\s*\(Bot\)\s*$/i, '').trim() || name;
}

function updateMobileSpotlight(next, prev, ev) {
  const oppIds = next.players.filter((p) => p.id !== next.you_id).map((p) => p.id);
  const isOpp = (id) => id != null && oppIds.includes(id);

  if (oppIds.length === 0) {
    state.focusedOpponentId = null;
    state.lastActiveOpponentId = null;
    state.dualOpponentIds = null;
    return;
  }

  // Keep references valid if players changed
  if (!isOpp(state.lastActiveOpponentId)) state.lastActiveOpponentId = oppIds[0];
  if (!isOpp(state.focusedOpponentId)) state.focusedOpponentId = state.lastActiveOpponentId;
  if (state.dualOpponentIds && !state.dualOpponentIds.every(isOpp)) {
    state.dualOpponentIds = null;
    state.dualExpiresAt = 0;
  }

  // Track turn transitions cleanly
  const prevTurn = prev ? prev.current_player_id : null;
  const currTurn = next.current_player_id;
  const userHoldingSnap = next.snap_state && next.snap_state.claimer_id === next.you_id;

  if (next.phase === 'initial_peek' && (!prev || prev.phase !== 'initial_peek')) {
    state.dualOpponentIds = null;
    state.dualExpiresAt = 0;
    state.lastActiveOpponentId = oppIds[0];
    state.focusedOpponentId = oppIds[0];
  }

  if (isOpp(currTurn) && currTurn !== prevTurn) {
    state.lastActiveOpponentId = currTurn;
    if (!userHoldingSnap) {
      state.focusedOpponentId = currTurn;
    }
  }

  // React to specific game events so animations & callouts are always mounted on stage!
  if (ev) {
    const t = ev.type;
    if (t === 'restart' || t === 'new_match' || t === 'round_start') {
      state.dualOpponentIds = null;
      state.dualExpiresAt = 0;
      state.focusedOpponentId = oppIds[0];
      state.lastActiveOpponentId = oppIds[0];
    } else if (
      (t === 'effect_swap' || t === 'effect_queen_swap' || t === 'effect_king_swap' || t === 'effect_king_peek' || t === 'effect_king_keep') &&
      Array.isArray(ev.targets) && ev.targets.length === 2
    ) {
      const involvedOpps = [...new Set(ev.targets.map((x) => x.player_id).filter(isOpp))];
      if (involvedOpps.length === 2) {
        state.dualOpponentIds = involvedOpps;
        state.dualExpiresAt = Date.now() + 4800;
        state.focusedOpponentId = involvedOpps[0];
        state.lastActiveOpponentId = isOpp(ev.actor_id) ? ev.actor_id : involvedOpps[0];
      } else if (involvedOpps.length === 1) {
        state.dualOpponentIds = null;
        state.dualExpiresAt = 0;
        state.focusedOpponentId = involvedOpps[0];
        if (isOpp(ev.actor_id)) state.lastActiveOpponentId = ev.actor_id;
      }
    } else if ((t === 'snap_match_opponent' || t === 'snap_give') && isOpp(ev.target_player_id)) {
      if (isOpp(ev.actor_id) && ev.actor_id !== ev.target_player_id) {
        state.dualOpponentIds = [ev.actor_id, ev.target_player_id];
        state.dualExpiresAt = Date.now() + 4800;
        state.focusedOpponentId = ev.target_player_id;
      } else {
        state.dualOpponentIds = null;
        state.focusedOpponentId = ev.target_player_id;
      }
    } else if ((t === 'effect_peek' || t === 'snap_match' || t === 'snap_miss') && isOpp(ev.target_player_id)) {
      state.dualOpponentIds = null;
      state.focusedOpponentId = ev.target_player_id;
      if (isOpp(ev.actor_id)) state.lastActiveOpponentId = ev.actor_id;
    } else if ((t === 'draw_deck' || t === 'draw_discard' || t === 'discard' || t === 'swap_drawn' || t === 'snap_claim') && isOpp(ev.actor_id)) {
      if (!userHoldingSnap) {
        state.dualOpponentIds = null;
        state.dualExpiresAt = 0;
        state.focusedOpponentId = ev.actor_id;
        state.lastActiveOpponentId = ev.actor_id;
      }
    } else if ((t === 'kaboo' || t === 'counter_kaboo' || t === 'auto_kaboo') && isOpp(ev.actor_id)) {
      state.dualOpponentIds = null;
      state.focusedOpponentId = ev.actor_id;
      state.lastActiveOpponentId = ev.actor_id;
    }
  }

  // Always auto-focus the opponent waiting to receive a SNAP give-card from you
  if (userHoldingSnap && next.snap_state.step === 'give_card' && isOpp(next.snap_state.give_to_player_id)) {
    state.dualOpponentIds = null;
    state.focusedOpponentId = next.snap_state.give_to_player_id;
  }

  // When it's your turn, default back to lastActiveOpponentId only when turn just landed on you
  if (currTurn === next.you_id && prevTurn !== next.you_id && !state.dualOpponentIds) {
    state.focusedOpponentId = state.lastActiveOpponentId || oppIds[0];
  }
}

function getStagedOpponentIds(g, opponents) {
  const oppIds = opponents.map((o) => o.id);
  const isOpp = (id) => id != null && oppIds.includes(id);
  const eff = g.pending_effect;

  // 1. If YOU are currently viewing revealed card(s) (9/10 Spy, King decide), guarantee those opponent(s) are mounted!
  if (g.turn_subphase === 'effect' && eff && eff.actor_id === g.you_id && Array.isArray(eff.revealed) && eff.revealed.length > 0) {
    const revOpps = [...new Set(eff.revealed.map((r) => r.player_id).filter(isOpp))];
    if (revOpps.length === 2) return revOpps;
    if (revOpps.length === 1) return revOpps;
  }

  // 2. If YOU already selected 1 opponent card during a 2-card power and switched to another opponent, show both side-by-side!
  if (state.selectedTargets.length === 1 && isOpp(state.selectedTargets[0].player_id)) {
    const firstId = state.selectedTargets[0].player_id;
    const secondId = isOpp(state.focusedOpponentId) ? state.focusedOpponentId : firstId;
    if (firstId !== secondId) return [firstId, secondId];
    return [firstId];
  }

  // 3. Active auto dual-spotlight (e.g. 2-opponent Jack/Queen/King swap or opponent snap-give)
  if (state.dualOpponentIds && state.dualOpponentIds.length === 2 && state.dualOpponentIds.every(isOpp) && Date.now() < state.dualExpiresAt) {
    return state.dualOpponentIds;
  }

  // 4. Single spotlight: focused opponent (manual tap or acting opponent or last active opponent on your turn)
  const chosen = isOpp(state.focusedOpponentId)
    ? state.focusedOpponentId
    : (isOpp(state.lastActiveOpponentId) ? state.lastActiveOpponentId : oppIds[0]);
  return chosen ? [chosen] : [];
}

// ============================================================================
// Rendering
// ============================================================================

function render() {
  const g = state.game;
  const isHost = g && g.host_id === g.you_id;
  const hasBots = g && g.players.some((p) => p.is_bot);

  // Header
  els.roomBadgeWrap.hidden = !g;
  els.scoreboardBtn.hidden = !g || g.phase === 'lobby';
  if (g) {
    els.headerRoomCode.textContent = g.room_code;
    const targetLabel = g.config.target_score > 0 ? `Target ${g.config.target_score} pts` : 'Endless';
    els.headerSubtitle.textContent = g.phase === 'lobby'
      ? `Lobby · Table ${g.room_code} · ${g.players.length}/8 seated`
      : `Table ${g.room_code} · Round ${g.round_number} · ${targetLabel}`;

    els.headerBotSpeed.hidden = !(isHost && hasBots && g.phase !== 'lobby');
    els.headerBotSpeed.value = g.config.bot_speed || 'normal';
    els.menuBotSpeedRow.hidden = !(isHost && hasBots && g.phase !== 'lobby');
    els.menuBotSpeed.value = g.config.bot_speed || 'normal';

    // Enable/disable host-only menu options cleanly
    els.menuRestartRound.disabled = !isHost || g.phase === 'lobby';
    els.menuNewMatch.disabled = !isHost || g.phase === 'lobby';
    els.menuReturnLobby.disabled = !isHost || g.phase === 'lobby';
  } else {
    els.headerSubtitle.textContent = 'Memory, bluffing & fast-reflex cards';
  }

  els.viewHome.hidden = !!g;
  els.viewLobby.hidden = !(g && g.phase === 'lobby');
  els.viewTable.hidden = !(g && g.phase !== 'lobby');

  if (!g) {
    els.summaryModal.hidden = true;
    return;
  }

  if (g.phase === 'lobby') {
    els.summaryModal.hidden = true;
    renderLobby(g);
  } else {
    renderTable(g);
    renderSidebar(g);
    renderSummaryModal(g);
  }
  renderScoreboardModal(g);
}

function renderLobby(g) {
  const isHost = g.host_id === g.you_id;
  els.lobbyRoomCode.textContent = g.room_code;
  els.inviteLinkInput.value = inviteUrl(g.room_code);
  els.lobbyPlayerCount.textContent = String(g.players.length);

  els.addBotBtn.hidden = !isHost || g.players.length >= 8;
  els.startGameBtn.hidden = !isHost;
  els.startGameBtn.disabled = g.players.length < 2;
  els.startGameBtn.textContent = g.players.length < 2 ? 'Add a Friend or Bot (Min 2)' : 'Deal Cards & Start';
  els.waitingHostMsg.hidden = isHost;

  els.settingJokers.checked = !!g.config.include_jokers;
  els.settingJokers.disabled = !isHost;
  els.settingTargetScore.value = String(g.config.target_score);
  els.settingTargetScore.disabled = !isHost;
  els.settingBotSpeed.value = g.config.bot_speed || 'normal';
  els.settingBotSpeed.disabled = !isHost;

  els.lobbyPlayerList.innerHTML = '';
  g.players.forEach((p) => {
    const li = document.createElement('li');
    const left = document.createElement('div');
    left.className = 'seat-identity';

    const nameSpan = document.createElement('span');
    nameSpan.textContent = p.name + (p.id === g.you_id ? ' (You)' : '');
    left.appendChild(nameSpan);

    if (p.is_host) left.appendChild(makeBadge('HOST', 'badge-host'));
    if (p.is_bot) left.appendChild(makeBadge('BOT', 'badge-bot'));
    if (!p.connected && !p.is_bot) left.appendChild(makeBadge('OFFLINE', 'badge-offline'));
    li.appendChild(left);

    if (isHost && p.is_bot) {
      const rmBtn = document.createElement('button');
      rmBtn.className = 'btn btn-sm btn-ghost';
      rmBtn.textContent = 'Remove';
      rmBtn.addEventListener('click', () => send({ action: 'remove_bot', bot_id: p.id }));
      li.appendChild(rmBtn);
    }
    els.lobbyPlayerList.appendChild(li);
  });
}

function renderTable(g) {
  const me = g.players.find((p) => p.id === g.you_id);
  const opponents = orderOpponentsFromMe(g.players, g.you_id);
  const isMyTurn = g.current_player_id === g.you_id;
  const snap = g.snap_state;
  const eff = g.pending_effect;

  // 1. Status Banner
  els.statusBanner.classList.remove('snap-active', 'kaboo-active', 'effect-active');
  if (snap) {
    els.statusBanner.classList.add('snap-active');
    els.statusPill.textContent = '⚡ SNAP';
  } else if (g.turn_subphase === 'effect' && eff) {
    els.statusBanner.classList.add('effect-active');
    els.statusPill.textContent = 'POWER';
  } else if (g.phase === 'final_round') {
    els.statusBanner.classList.add('kaboo-active');
    els.statusPill.textContent = 'FINAL ROUND';
  } else if (g.phase === 'initial_peek') {
    els.statusPill.textContent = 'PEEK';
  } else if (g.phase === 'round_over' || g.phase === 'match_over') {
    els.statusPill.textContent = 'RESULTS';
  } else if (g.turn_subphase === 'turn_end') {
    els.statusPill.textContent = isMyTurn ? 'END TURN' : 'WAITING';
  } else {
    els.statusPill.textContent = isMyTurn ? 'YOUR TURN' : 'WAITING';
  }

  els.statusText.textContent = computeStatusText(g);
  updateCountdownPill();

  // 2. Opponents (Adaptive: Mobile Portrait 4+ players -> Seat Rail + Spotlight Stage; else all visible!)
  const targetingOpponents = !!snap || (
    isMyTurn && g.turn_subphase === 'effect' && eff && eff.stage === 'select' &&
    ['peek_opponent', 'jack_swap', 'queen_swap', 'king_peek_swap'].includes(eff.type)
  );
  const mobileRailMode = isMobileSpotlightMode(g);
  state.lastSpotlightMode = mobileRailMode;

  const spotlightOn = !mobileRailMode && (g.phase === 'playing' || g.phase === 'final_round') && !targetingOpponents && !isMyTurn;
  els.opponentsArea.classList.toggle('spotlight-active', spotlightOn);
  els.opponentsArea.classList.toggle('rail-mode', mobileRailMode);
  els.viewTable.classList.toggle('mobile-compact-stage', mobileRailMode);
  els.opponentsArea.dataset.oppCount = String(opponents.length);

  els.opponentsArea.innerHTML = '';
  if (mobileRailMode) {
    renderMobileSeatRailAndStage(g, opponents, targetingOpponents);
  } else {
    opponents.forEach((opp) => {
      els.opponentsArea.appendChild(buildOpponentSeatEl(g, opp, false));
    });
  }

  // 3. Center Felt Mat
  els.drawCount.textContent = String(g.draw_pile_count);
  els.discardCount.textContent = String(g.discard_count);

  const canDrawNow = (g.phase === 'playing' || g.phase === 'final_round') && isMyTurn && g.turn_subphase === 'turn_start' && !snap;
  els.drawPileBtn.disabled = !canDrawNow;
  els.drawPileBtn.classList.toggle('highlight-action', canDrawNow);
  els.drawPileBtn.classList.toggle('is-draggable', canDrawNow);
  els.drawHint.textContent = canDrawNow ? 'Drag or tap (blind)' : 'Blind deck';

  els.discardPileBtn.disabled = !(canDrawNow && g.top_discard);
  els.discardPileBtn.classList.toggle('highlight-action', canDrawNow && !!g.top_discard);
  els.discardPileBtn.classList.toggle('is-draggable', canDrawNow && !!g.top_discard);
  els.discardHint.textContent = (canDrawNow && g.top_discard) ? `Drag or tap ${cardLabel(g.top_discard)}` : 'Top discard';

  els.topDiscardMount.innerHTML = '';
  if (g.top_discard) {
    els.topDiscardMount.appendChild(renderCardFace(g.top_discard, false));
  } else {
    const empty = document.createElement('div');
    empty.className = 'card-empty';
    empty.textContent = 'Empty';
    els.topDiscardMount.appendChild(empty);
  }

  // Snap ("⚡ SNAP") Button
  els.snapBtn.hidden = !g.can_snap;
  if (g.top_discard) {
    els.snapBtn.textContent = `⚡ SNAP ${g.top_discard.rank}`;
  }

  // Drawn Staging (Blind deck card stays FACE DOWN!)
  if (g.drawn_card) {
    els.drawnStaging.hidden = false;
    const holder = g.players.find((p) => p.id === g.current_player_id);
    if (g.draw_source === 'deck') {
      els.drawnLabel.textContent = isMyTurn ? 'BLIND DECK CARD' : `${holder ? holder.name.toUpperCase() : 'PLAYER'} DREW BLIND`;
    } else {
      els.drawnLabel.textContent = isMyTurn ? 'TAKEN FROM DISCARD' : `${holder ? holder.name.toUpperCase() : 'PLAYER'} TOOK DISCARD`;
    }

    els.drawnCardMount.innerHTML = '';
    const stagedCardEl = g.drawn_card.hidden ? renderCardBack(false, '?') : renderCardFace(g.drawn_card, false);
    if (isMyTurn) {
      stagedCardEl.classList.add('is-draggable');
      stagedCardEl.addEventListener('pointerdown', (e) => {
        beginPointerDrag(e, {
          kind: g.draw_source === 'deck' ? 'staged_deck' : 'staged_discard',
          sourceEl: stagedCardEl,
          cardData: g.drawn_card.hidden ? null : g.drawn_card,
          emblem: '?'
        });
      });
    }
    els.drawnCardMount.appendChild(stagedCardEl);

    els.drawnActions.innerHTML = '';
    if (isMyTurn) {
      if (g.draw_source === 'deck') {
        const discardBtn = document.createElement('button');
        discardBtn.className = 'btn btn-sm btn-amber';
        discardBtn.textContent = 'Flip & Discard';
        discardBtn.addEventListener('click', () => send({ action: 'discard_drawn' }));
        els.drawnActions.appendChild(discardBtn);

        const hint = document.createElement('span');
        hint.className = 'drawn-subhint';
        hint.textContent = 'Drag or tap a card below to blind-swap';
        els.drawnActions.appendChild(hint);
      } else {
        const hint = document.createElement('span');
        hint.className = 'drawn-subhint';
        hint.textContent = 'Drag or tap one of your cards to swap';
        els.drawnActions.appendChild(hint);
      }
    }
  } else {
    els.drawnStaging.hidden = true;
  }

  // 4. Contextual Action Bar
  renderActionBar(g, me, isMyTurn, snap, eff);

  // 5. My Seat
  if (me) {
    els.mySeat.className = `my-seat${me.is_current_turn ? ' is-turn' : ''}${me.locked ? ' is-locked' : ''}`;
    els.myName.textContent = `${me.name} (You)`;
    els.myTotalScore.textContent = String(me.total_score);

    els.myBadges.innerHTML = '';
    if (me.is_current_turn) els.myBadges.appendChild(makeBadge('YOUR TURN', 'badge-ready'));
    if (me.is_kaboo_caller) els.myBadges.appendChild(makeBadge('KABOO', 'badge-kaboo'));
    if (me.is_counter_kaboo) els.myBadges.appendChild(makeBadge('COUNTER', 'badge-kaboo'));
    if (me.locked) els.myBadges.appendChild(makeBadge('LOCKED', 'badge-locked'));

    els.myCards.innerHTML = '';
    els.myCards.classList.toggle('has-extra', me.cards.length > 4);
    me.cards.forEach((card, slotIdx) => {
      els.myCards.appendChild(renderSlot(g, me, card, slotIdx, false));
    });
  }
}

function buildOpponentSeatEl(g, opp, isStageSingle) {
  const hasSlotHl = opp.cards.some((_c, i) => state.slotHighlights.has(`${opp.id}:${i}`));
  const seat = document.createElement('div');
  seat.className = `opponent-seat${opp.is_current_turn ? ' is-turn' : ''}${opp.locked ? ' is-locked' : ''}${hasSlotHl ? ' has-highlight' : ''}${isStageSingle ? ' is-stage-single' : ''}`;

  const top = document.createElement('div');
  top.className = 'seat-top';

  const nameEl = document.createElement('span');
  nameEl.className = 'seat-name';
  nameEl.textContent = opp.name;
  top.appendChild(nameEl);

  const ptsEl = document.createElement('span');
  ptsEl.className = 'seat-pts';
  ptsEl.textContent = `${opp.total_score} pts`;
  top.appendChild(ptsEl);
  seat.appendChild(top);

  const badges = document.createElement('div');
  badges.className = 'seat-badges';
  badges.style.marginBottom = '6px';
  if (opp.is_current_turn) badges.appendChild(makeBadge('ACTING', 'badge-ready'));
  if (opp.is_kaboo_caller) badges.appendChild(makeBadge('KABOO', 'badge-kaboo'));
  if (opp.is_counter_kaboo) badges.appendChild(makeBadge('COUNTER', 'badge-kaboo'));
  if (opp.locked) badges.appendChild(makeBadge('LOCKED', 'badge-locked'));
  if (g.phase === 'initial_peek' && opp.initial_peek_ready) badges.appendChild(makeBadge('READY', 'badge-ready'));
  if (!opp.connected && !opp.is_bot) badges.appendChild(makeBadge('OFFLINE', 'badge-offline'));
  if (badges.childNodes.length > 0) seat.appendChild(badges);

  const grid = document.createElement('div');
  grid.className = `card-grid opponent-card-grid${opp.cards.length > 4 ? ' has-extra' : ''}`;
  opp.cards.forEach((card, slotIdx) => {
    grid.appendChild(renderSlot(g, opp, card, slotIdx, true));
  });
  seat.appendChild(grid);
  return seat;
}

function renderMobileSeatRailAndStage(g, opponents, targetingOpponents) {
  const stagedIds = getStagedOpponentIds(g, opponents);
  const isDual = stagedIds.length === 2;

  // 1. Compact Seat Rail across top
  const rail = document.createElement('div');
  rail.className = `seat-rail${opponents.length >= 5 ? ' is-scrollable' : ''}`;
  rail.setAttribute('role', 'tablist');
  rail.setAttribute('aria-label', 'Opponents');

  let activeChipEl = null;

  opponents.forEach((opp) => {
    const isFocused = stagedIds.includes(opp.id);
    const hasSlotHl = opp.cards.some((_c, i) => state.slotHighlights.has(`${opp.id}:${i}`));
    const hasSelected = state.selectedTargets.some((t) => t.player_id === opp.id);
    const canTargetSeat = targetingOpponents && !opp.locked;

    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = `seat-chip${isFocused ? ' is-focused' : ''}${opp.is_current_turn ? ' is-turn' : ''}${opp.locked ? ' is-locked' : ''}${hasSlotHl ? ' has-highlight' : ''}${hasSelected ? ' has-selected' : ''}${canTargetSeat ? ' is-targeting' : ''}`;
    chip.setAttribute('role', 'tab');
    chip.setAttribute('aria-selected', String(isFocused));
    chip.setAttribute('aria-label', `View ${opp.name}, ${opp.card_count} cards, ${opp.total_score} points`);

    const rowTop = document.createElement('div');
    rowTop.className = 'seat-chip-top';
    if (opp.is_current_turn) {
      const dot = document.createElement('span');
      dot.className = 'seat-turn-dot';
      rowTop.appendChild(dot);
    }
    const label = document.createElement('span');
    label.className = 'seat-chip-name';
    label.textContent = shortSeatName(opp.name);
    rowTop.appendChild(label);
    if (opp.locked) {
      const lock = document.createElement('span');
      lock.className = 'seat-chip-lock';
      lock.textContent = '🔒';
      rowTop.appendChild(lock);
    }
    chip.appendChild(rowTop);

    const rowBot = document.createElement('div');
    rowBot.className = 'seat-chip-bot';

    // Mini 2x2 slot presence dots (instant glance at who shed cards / Auto-KABOO threat!)
    const miniDots = document.createElement('span');
    miniDots.className = 'mini-grid-dots';
    for (let i = 0; i < 4; i++) {
      const d = document.createElement('span');
      d.className = `mini-dot${opp.cards[i] ? ' filled' : ''}`;
      miniDots.appendChild(d);
    }
    rowBot.appendChild(miniDots);

    const extraCount = opp.cards.slice(4).filter(Boolean).length;
    if (extraCount > 0) {
      const extra = document.createElement('span');
      extra.className = 'mini-extra';
      extra.textContent = `+${extraCount}`;
      rowBot.appendChild(extra);
    }

    const pts = document.createElement('span');
    pts.className = 'seat-chip-pts';
    pts.textContent = `${opp.total_score}p`;
    rowBot.appendChild(pts);

    chip.appendChild(rowBot);

    chip.addEventListener('click', () => {
      state.focusedOpponentId = opp.id;
      // Clear auto dual timer when user explicitly picks a seat (1st-selected dual still works automatically!)
      state.dualOpponentIds = null;
      state.dualExpiresAt = 0;
      render();
    });

    if (isFocused && !activeChipEl) activeChipEl = chip;
    rail.appendChild(chip);
  });

  els.opponentsArea.appendChild(rail);

  if (targetingOpponents) {
    const hint = document.createElement('div');
    hint.className = 'rail-target-hint';
    hint.textContent = 'Tap any player chip above to switch view';
    els.opponentsArea.appendChild(hint);
  }

  // 2. Dynamic Spotlight Stage (1 enlarged opponent, or 2 side-by-side during swaps/King!)
  const stage = document.createElement('div');
  stage.className = `spotlight-stage${isDual ? ' is-dual' : ' is-single'}`;

  stagedIds.forEach((id, idx) => {
    const opp = opponents.find((o) => o.id === id);
    if (!opp) return;
    if (isDual && idx === 1) {
      const sep = document.createElement('div');
      sep.className = 'dual-swap-icon';
      sep.setAttribute('aria-hidden', 'true');
      sep.textContent = '⇄';
      stage.appendChild(sep);
    }
    const seatEl = buildOpponentSeatEl(g, opp, !isDual);
    seatEl.classList.add('in-spotlight-stage');
    if (g.current_player_id === g.you_id && opp.id === state.lastActiveOpponentId && !isDual && !targetingOpponents) {
      const topBar = seatEl.querySelector('.seat-top');
      if (topBar) {
        const lastTag = makeBadge('LAST ACTED', 'badge-last');
        topBar.insertBefore(lastTag, topBar.lastChild);
      }
    }
    stage.appendChild(seatEl);
  });

  els.opponentsArea.appendChild(stage);

  // Smoothly keep the focused chip visible if there are 5–7 opponents
  if (activeChipEl && opponents.length >= 5) {
    requestAnimationFrame(() => {
      activeChipEl.scrollIntoView({ inline: 'nearest', block: 'nearest' });
    });
  }
}

function renderSidebar(g) {
  // KPIs
  els.kpiRound.textContent = String(g.round_number);
  els.kpiTarget.textContent = g.config.target_score > 0 ? `Target: ${g.config.target_score} pts` : 'Mode: Endless';

  const sorted = [...g.players].sort((a, b) => a.total_score - b.total_score);
  if (sorted.length > 0) {
    els.kpiLeader.textContent = sorted[0].name.replace(' (Bot)', '');
    els.kpiLeaderPts.textContent = `${sorted[0].total_score} pts`;
  }

  // Mini Standings
  els.miniStandings.innerHTML = '';
  sorted.forEach((p) => {
    const li = document.createElement('li');
    if (p.is_current_turn) li.className = 'is-turn';
    const label = `${escapeHtml(p.name)}${p.id === g.you_id ? ' (You)' : ''}`;
    li.innerHTML = `
      <span>${label} <span class="muted-text" style="font-size:0.72rem">· ${p.card_count} cards</span></span>
      <span class="pts-pill">${p.total_score} pts</span>
    `;
    els.miniStandings.appendChild(li);
  });
}

function renderActionBar(g, me, isMyTurn, snap, eff) {
  els.actionBar.innerHTML = '';

  if (g.phase === 'initial_peek' && me) {
    if (!me.initial_peek_ready) {
      const btn = document.createElement('button');
      btn.className = 'btn btn-primary btn-lg';
      btn.textContent = "I've Memorized Them — Hide Cards";
      btn.addEventListener('click', () => send({ action: 'peek_ready' }));
      els.actionBar.appendChild(btn);
    } else {
      const span = document.createElement('span');
      span.className = 'muted-text';
      span.textContent = 'Ready! Waiting for others to hide their cards…';
      els.actionBar.appendChild(span);
    }
    return;
  }

  if (g.phase === 'round_over' || g.phase === 'match_over') {
    const viewBtn = document.createElement('button');
    viewBtn.className = 'btn btn-secondary';
    viewBtn.textContent = 'View Round Summary';
    viewBtn.addEventListener('click', () => {
      state.summaryDismissedForRound = null;
      renderSummaryModal(g);
    });
    els.actionBar.appendChild(viewBtn);

    if (g.host_id === g.you_id) {
      const nextBtn = document.createElement('button');
      nextBtn.className = 'btn btn-primary';
      nextBtn.textContent = g.phase === 'match_over' ? 'Play New Match' : 'Deal Next Round';
      nextBtn.addEventListener('click', () => {
        send({ action: g.phase === 'match_over' ? 'start_game' : 'next_round' });
      });
      els.actionBar.appendChild(nextBtn);
    }
    return;
  }

  if (snap && snap.claimer_id === g.you_id) {
    if (snap.step === 'pick_card') {
      const doneBtn = document.createElement('button');
      doneBtn.className = snap.matched_count > 0 ? 'btn btn-primary' : 'btn btn-ghost';
      doneBtn.textContent = snap.matched_count > 0
        ? `✅ Done Matching (${snap.matched_count} matched)`
        : 'Cancel Snap (+1 penalty)';
      doneBtn.addEventListener('click', () => send({ action: 'snap_finish' }));
      els.actionBar.appendChild(doneBtn);
    }
    return;
  }

  if (snap) return;

  if (isMyTurn && g.turn_subphase === 'turn_end') {
    const endBtn = document.createElement('button');
    endBtn.id = 'end-turn-btn';
    endBtn.className = 'btn btn-primary btn-lg';
    const sec = g.turn_end_remaining_ms != null ? Math.max(1, Math.ceil(g.turn_end_remaining_ms / 1000)) : 3;
    endBtn.textContent = `End Turn → (${sec}s)`;
    endBtn.addEventListener('click', () => send({ action: 'end_turn' }));
    els.actionBar.appendChild(endBtn);

    if (g.phase === 'playing' && !g.kaboo_caller_id) {
      const kabooBtn = document.createElement('button');
      kabooBtn.className = 'btn btn-kaboo btn-lg';
      kabooBtn.textContent = '🔔 Call KABOO!';
      kabooBtn.addEventListener('click', () => send({ action: 'call_kaboo' }));
      els.actionBar.appendChild(kabooBtn);
    }
    return;
  }

  if (isMyTurn && g.turn_subphase === 'turn_start') {
    if (g.phase === 'final_round' && me && !me.locked) {
      const counterBtn = document.createElement('button');
      counterBtn.className = 'btn btn-kaboo';
      counterBtn.textContent = '⚡ Counter-KABOO (Skip Turn & Lock)';
      counterBtn.addEventListener('click', () => send({ action: 'call_counter_kaboo' }));
      els.actionBar.appendChild(counterBtn);
    }
    return;
  }

  if (g.turn_subphase === 'effect' && eff && eff.actor_id === g.you_id) {
    if (eff.stage === 'select') {
      const skipBtn = document.createElement('button');
      skipBtn.className = 'btn btn-ghost';
      skipBtn.textContent = 'Skip Power';
      skipBtn.addEventListener('click', () => send({ action: 'effect_skip' }));
      els.actionBar.appendChild(skipBtn);
    } else if (eff.stage === 'reveal') {
      const doneBtn = document.createElement('button');
      doneBtn.className = 'btn btn-primary';
      doneBtn.textContent = 'Done — Hide Card';
      doneBtn.addEventListener('click', () => send({ action: 'effect_done' }));
      els.actionBar.appendChild(doneBtn);
    } else if (eff.stage === 'decide' && eff.type === 'king_peek_swap') {
      const swapBtn = document.createElement('button');
      swapBtn.className = 'btn btn-primary';
      swapBtn.textContent = '🔄 Swap Both Cards (Announce)';
      swapBtn.addEventListener('click', () => send({ action: 'effect_king_decide', do_swap: true }));

      const keepBtn = document.createElement('button');
      keepBtn.className = 'btn btn-ghost';
      keepBtn.textContent = '✋ Keep As Is (Announce)';
      keepBtn.addEventListener('click', () => send({ action: 'effect_king_decide', do_swap: false }));

      els.actionBar.appendChild(swapBtn);
      els.actionBar.appendChild(keepBtn);
    }
  }
}

function renderSlot(g, owner, card, slotIdx, isSmall) {
  const anchorVal = `slot:${owner.id}:${slotIdx}`;

  if (!card) {
    const empty = document.createElement('div');
    empty.className = `card-empty${isSmall ? ' small' : ''}`;
    empty.dataset.anchor = anchorVal;
    empty.textContent = `#${slotIdx + 1}`;
    return empty;
  }

  const selectable = isSlotSelectable(g, owner, slotIdx);
  const draggableSlot = selectable && isSlotDraggable(g, owner);
  const selected = state.selectedTargets.some((t) => t.player_id === owner.id && t.slot_index === slotIdx);
  const hl = state.slotHighlights.get(`${owner.id}:${slotIdx}`);

  const btn = document.createElement('button');
  btn.className = `card-slot-btn${selectable ? ' selectable' : ''}${draggableSlot ? ' is-draggable' : ''}${selected ? ' selected' : ''}${hl ? ` slot-hl-${hl.kind}` : ''}`;
  btn.dataset.anchor = anchorVal;
  btn.disabled = !selectable;
  btn.setAttribute('aria-label', `${owner.name} slot ${slotIdx + 1}`);

  // Slot number badge on both own and opponent cards so tracking "#1-#4" is effortless!
  const idxBadge = document.createElement('span');
  idxBadge.className = 'slot-index-badge';
  idxBadge.textContent = String(slotIdx + 1);
  btn.appendChild(idxBadge);

  btn.appendChild(card.hidden ? renderCardBack(isSmall) : renderCardFace(card, isSmall));

  if (hl) {
    const tag = document.createElement('span');
    tag.className = `slot-callout ${hl.color}`;
    tag.textContent = hl.label;
    btn.appendChild(tag);
  }

  if (selectable) {
    btn.addEventListener('click', () => {
      if (Date.now() < drag.suppressClickUntil) return;
      handleSlotClick(g, owner.id, slotIdx);
    });
  }

  if (draggableSlot) {
    btn.addEventListener('pointerdown', (e) => {
      beginPointerDrag(e, {
        kind: 'slot',
        sourceEl: btn,
        playerId: owner.id,
        slotIndex: slotIdx,
        cardData: card.hidden ? null : card
      });
    });
  }

  return btn;
}

function isSlotDraggable(g, owner) {
  const snap = g.snap_state;
  if (snap && snap.claimer_id === g.you_id) {
    return snap.step === 'pick_card' || (snap.step === 'give_card' && owner.id === g.you_id);
  }
  if (g.turn_subphase === 'effect' && g.pending_effect && g.pending_effect.actor_id === g.you_id && g.pending_effect.stage === 'select') {
    const t = g.pending_effect.type;
    return t === 'jack_swap' || t === 'queen_swap' || t === 'king_peek_swap';
  }
  return false;
}

function isSlotSelectable(g, owner, slotIdx) {
  if (!owner.cards[slotIdx]) return false;
  if (owner.locked) return false;

  const snap = g.snap_state;
  if (snap) {
    if (snap.claimer_id !== g.you_id) return false;
    if (snap.step === 'pick_card') return true;
    if (snap.step === 'give_card') return owner.id === g.you_id;
    return false;
  }

  if (g.current_player_id !== g.you_id) return false;

  if (g.turn_subphase === 'drawn_card') {
    return owner.id === g.you_id;
  }

  if (g.turn_subphase === 'effect' && g.pending_effect && g.pending_effect.actor_id === g.you_id && g.pending_effect.stage === 'select') {
    const t = g.pending_effect.type;
    if (t === 'peek_own') return owner.id === g.you_id;
    if (t === 'peek_opponent') return owner.id !== g.you_id;
    if (t === 'jack_swap' || t === 'king_peek_swap') return true;
    if (t === 'queen_swap') {
      if (state.selectedTargets.length === 0) return true;
      const firstIsMine = state.selectedTargets[0].player_id === g.you_id;
      if (state.selectedTargets[0].player_id === owner.id && state.selectedTargets[0].slot_index === slotIdx) return true;
      return firstIsMine ? owner.id !== g.you_id : owner.id === g.you_id;
    }
  }

  return false;
}

function handleSlotClick(g, targetPlayerId, slotIdx) {
  const snap = g.snap_state;
  if (snap && snap.claimer_id === g.you_id) {
    if (snap.step === 'pick_card') {
      send({ action: 'snap_pick', target_player_id: targetPlayerId, slot_index: slotIdx });
    } else if (snap.step === 'give_card') {
      send({ action: 'snap_give', slot_index: slotIdx });
    }
    return;
  }

  if (g.turn_subphase === 'drawn_card') {
    send({ action: 'swap_drawn', slot_index: slotIdx });
    return;
  }

  if (g.turn_subphase === 'effect' && g.pending_effect && g.pending_effect.stage === 'select') {
    const t = g.pending_effect.type;

    if (t === 'peek_own' || t === 'peek_opponent') {
      send({ action: 'effect_peek', target_player_id: targetPlayerId, slot_index: slotIdx });
      return;
    }

    const existingIdx = state.selectedTargets.findIndex(
      (x) => x.player_id === targetPlayerId && x.slot_index === slotIdx
    );
    if (existingIdx >= 0) {
      state.selectedTargets.splice(existingIdx, 1);
      render();
      return;
    }

    state.selectedTargets.push({ player_id: targetPlayerId, slot_index: slotIdx });
    if (state.selectedTargets.length < 2) {
      render();
      return;
    }

    const [first, second] = state.selectedTargets;
    state.selectedTargets = [];

    if (t === 'jack_swap') {
      send({ action: 'effect_jack_swap', target1: first, target2: second });
    } else if (t === 'king_peek_swap') {
      send({ action: 'effect_king_peek', target1: first, target2: second });
    } else if (t === 'queen_swap') {
      const own = first.player_id === g.you_id ? first : second;
      const opp = first.player_id === g.you_id ? second : first;
      send({
        action: 'effect_queen_swap',
        own_slot: own.slot_index,
        opp_player_id: opp.player_id,
        opp_slot: opp.slot_index
      });
    }
  }
}

function renderCardFace(card, isSmall) {
  const el = document.createElement('div');
  el.className = `card${isSmall ? ' small' : ''}${card.red ? ' red' : ''}`;

  const sym = SUIT_SYMBOLS[card.suit] || '';
  const rankText = card.rank === 'JOKER' ? 'JKR' : card.rank;

  const corner = document.createElement('div');
  corner.className = 'card-corner';
  corner.innerHTML = `<span>${rankText}</span><span>${sym}</span>`;
  el.appendChild(corner);

  if (!isSmall && card.effect) {
    const dot = document.createElement('span');
    dot.className = 'card-power-dot';
    dot.textContent = EFFECT_BADGE[card.effect];
    el.appendChild(dot);
  }

  const center = document.createElement('div');
  center.className = 'card-center-suit';
  center.textContent = card.rank === 'JOKER' ? '🃏' : sym;
  el.appendChild(center);

  const pts = document.createElement('span');
  pts.className = 'card-pts-tag';
  pts.textContent = `${card.points}pt`;
  el.appendChild(pts);

  return el;
}

function renderCardBack(isSmall, emblem = 'K') {
  const el = document.createElement('div');
  el.className = `card card-back${isSmall ? ' small' : ''}`;
  el.innerHTML = `<div class="card-back-pattern"><span>${emblem}</span></div>`;
  return el;
}

function computeStatusText(g) {
  const curr = g.players.find((p) => p.id === g.current_player_id);
  const isMyTurn = g.current_player_id === g.you_id;
  const snap = g.snap_state;
  const eff = g.pending_effect;

  if (g.phase === 'initial_peek') {
    return 'Memorize your bottom 2 cards (#3 & #4), then click Hide Cards.';
  }
  if (g.phase === 'round_over') {
    return `Round ${g.round_number} finished — all cards revealed!`;
  }
  if (g.phase === 'match_over') {
    return 'Match complete! Review standings or start a new game.';
  }

  if (snap) {
    const claimer = g.players.find((p) => p.id === snap.claimer_id);
    if (snap.claimer_id === g.you_id) {
      if (snap.step === 'give_card') {
        const opp = g.players.find((p) => p.id === snap.give_to_player_id);
        return `Give one of YOUR cards to fill ${opp ? opp.name : 'opponent'}'s empty slot.`;
      }
      return `Tap a matching ${snap.target_rank} anywhere on the table${snap.matched_count > 0 ? ' (or click Done Matching)' : ''}.`;
    }
    return `${claimer ? claimer.name : 'Someone'} tapped to match ${snap.target_rank}!`;
  }

  if (g.turn_subphase === 'effect' && eff) {
    const actor = g.players.find((p) => p.id === eff.actor_id);
    if (eff.actor_id === g.you_id) {
      if (eff.stage === 'reveal') return 'Memorize the revealed card, then click Done.';
      if (eff.stage === 'decide') return 'King Power: Inspect both revealed cards and choose Swap or Keep!';
      const count = state.selectedTargets.length;
      switch (eff.type) {
        case 'peek_own': return '7/8 Power: Tap 1 of YOUR cards to peek at it.';
        case 'peek_opponent': return "9/10 Power: Tap 1 OPPONENT's card to spy on it.";
        case 'jack_swap': return `Jack Power: Tap ${count === 0 ? 'any 2 cards' : '1 more card'} to blind-swap them.`;
        case 'queen_swap': return `Queen Power: Tap ${count === 0 ? '1 of YOUR cards & 1 OPPONENT card' : 'the matching card on the other side'} to swap & peek.`;
        case 'king_peek_swap': return `King Power: Tap ${count === 0 ? 'any 2 cards' : '1 more card'} to inspect & decide whether to swap.`;
      }
    }
    return `${actor ? actor.name : 'Player'} is resolving a card power…`;
  }

  if (g.turn_subphase === 'drawn_card') {
    if (isMyTurn) {
      return g.draw_source === 'deck'
        ? 'Blind card drawn! Tap one of YOUR cards to blind-swap it in, or click Flip & Discard.'
        : 'Tap one of YOUR cards to swap the discard card into your hand.';
    }
    return g.draw_source === 'deck'
      ? `${curr ? curr.name : 'Player'} drew a blind card from the deck…`
      : `${curr ? curr.name : 'Player'} picked up ${cardLabel(g.drawn_card)} from discard…`;
  }

  if (g.turn_subphase === 'turn_end') {
    if (isMyTurn) {
      return 'Turn complete! Call KABOO! now, or turn passes automatically in 3s.';
    }
    return `${curr ? curr.name : 'Player'} is deciding whether to call KABOO…`;
  }

  if (isMyTurn) {
    return g.phase === 'final_round'
      ? 'Your final turn! Draw blind from Deck, take top Discard, or Counter-KABOO.'
      : 'Your turn! Drag or tap Draw Pile (blind) or take the top Discard card.';
  }
  return `${curr ? curr.name : 'Player'}'s turn…`;
}

function updateCountdownPill() {
  const g = state.game;
  if (!g) return;
  const elapsed = Date.now() - state.timerBaseTime;
  let ms = null;

  if (g.phase === 'initial_peek' && g.initial_peek_remaining_ms != null) {
    ms = g.initial_peek_remaining_ms - elapsed;
  } else if (g.snap_state && g.snap_state.remaining_ms != null) {
    ms = g.snap_state.remaining_ms - elapsed;
  } else if (g.pending_effect && g.pending_effect.remaining_ms != null) {
    ms = g.pending_effect.remaining_ms - elapsed;
  } else if (g.turn_subphase === 'turn_end' && g.turn_end_remaining_ms != null) {
    ms = g.turn_end_remaining_ms - elapsed;
  }

  if (ms != null && ms > 0) {
    const secs = Math.ceil(ms / 1000);
    els.statusTimer.hidden = false;
    els.statusTimer.textContent = `${secs}s`;
    const endBtn = document.getElementById('end-turn-btn');
    if (endBtn && g.turn_subphase === 'turn_end') {
      endBtn.textContent = `End Turn → (${secs}s)`;
    }
  } else {
    els.statusTimer.hidden = true;
  }
}

function renderSummaryModal(g) {
  if ((g.phase !== 'round_over' && g.phase !== 'match_over') || !g.last_round_summary) {
    els.summaryModal.hidden = true;
    return;
  }
  if (state.summaryDismissedForRound === g.round_number) {
    els.summaryModal.hidden = true;
    return;
  }

  const s = g.last_round_summary;
  const isHost = g.host_id === g.you_id;
  els.summaryModal.hidden = false;
  els.summaryEyebrow.textContent = g.phase === 'match_over' ? 'MATCH COMPLETE' : `ROUND ${s.round_number} COMPLETE`;

  if (g.phase === 'match_over') {
    const champs = g.players.filter((p) => g.match_winner_ids.includes(p.id)).map((p) => p.name).join(' & ');
    els.summaryTitle.textContent = `🏆 ${champs} Won the Match!`;
  } else {
    const winners = s.results.filter((r) => r.status === 'won').map((r) => r.name).join(' & ');
    els.summaryTitle.textContent = `🎉 ${winners} Won Round ${s.round_number}!`;
  }

  const caller = s.kaboo_caller_id ? s.results.find((r) => r.player_id === s.kaboo_caller_id) : null;
  if (caller) {
    els.summarySubtitle.textContent = s.kaboo_caller_succeeded
      ? `${caller.name}'s KABOO succeeded with ${caller.hand_points} pts!`
      : `${caller.name}'s KABOO failed (${caller.hand_points} pts) — +20 penalty applied!`;
  } else {
    els.summarySubtitle.textContent = s.reason;
  }

  els.summaryTbody.innerHTML = '';
  const sorted = [...s.results].sort((a, b) => a.total_score - b.total_score);
  sorted.forEach((r) => {
    const tr = document.createElement('tr');
    if (r.status === 'won') tr.className = 'score-row-winner';
    else if (r.status === 'kaboo_failed' || r.status === 'counter_kaboo_failed') tr.className = 'score-row-failed';

    let tags = '';
    if (r.was_kaboo_caller) tags += ' 🔔';
    if (r.was_counter_kaboo) tags += ' ⚡';
    if (r.status === 'won') tags += ' 🏆';

    const roundPtsHtml = r.round_points < 0
      ? `<strong class="emerald-text">${r.round_points}</strong>`
      : `<strong>+${r.round_points}</strong>`;

    tr.innerHTML = `
      <td><strong>${escapeHtml(r.name)}</strong>${tags}</td>
      <td>${r.hand_points}</td>
      <td>${r.penalty > 0 ? `<span class="red-text">+${r.penalty}</span>` : '—'}</td>
      <td>${roundPtsHtml}</td>
      <td><strong>${r.total_score}</strong></td>
    `;
    els.summaryTbody.appendChild(tr);
  });

  els.nextRoundBtn.hidden = !isHost;
  els.nextRoundBtn.textContent = g.phase === 'match_over' ? 'Play New Match' : 'Deal Next Round';
  els.summaryWaitingHost.hidden = isHost;
}

function renderScoreboardModal(g) {
  if (!g) return;
  els.scoreboardTbody.innerHTML = '';
  const sorted = [...g.players].sort((a, b) => a.total_score - b.total_score);
  sorted.forEach((p) => {
    const tr = document.createElement('tr');
    tr.innerHTML = `
      <td><strong>${escapeHtml(p.name)}</strong>${p.id === g.you_id ? ' (You)' : ''}</td>
      <td>${p.card_count}</td>
      <td><strong>${p.total_score}</strong></td>
    `;
    els.scoreboardTbody.appendChild(tr);
  });
}

// ============================================================================
// Pointer-Events Drag & Drop Controller (Desktop + Touch Friendly)
// ============================================================================

function beginPointerDrag(e, spec) {
  if (e.pointerType === 'mouse' && e.button !== 0) return;
  if (!state.game) return;
  cancelActiveDrag();

  drag.pending = {
    ...spec,
    pointerId: e.pointerId,
    startX: e.clientX,
    startY: e.clientY
  };
}

function buildDropTargets(spec) {
  const g = state.game;
  if (!g) return [];
  const targets = [];
  const me = g.players.find((p) => p.id === g.you_id);

  if (spec.kind === 'deck' || spec.kind === 'staged_deck') {
    const discardEl = els.discardPileBtn;
    if (discardEl) {
      targets.push({
        el: discardEl,
        label: 'Drop to Flip & Discard',
        run: () => send({ action: spec.kind === 'deck' ? 'drag_deck_to_discard' : 'discard_drawn' })
      });
    }
    if (me) {
      me.cards.forEach((c, idx) => {
        if (!c) return;
        const el = document.querySelector(`[data-anchor="slot:${me.id}:${idx}"]`);
        if (el) {
          targets.push({
            el,
            label: `Drop to Blind-Swap #${idx + 1}`,
            run: () => send({
              action: spec.kind === 'deck' ? 'drag_deck_to_slot' : 'swap_drawn',
              slot_index: idx
            })
          });
        }
      });
    }
  } else if (spec.kind === 'discard' || spec.kind === 'staged_discard') {
    if (me) {
      me.cards.forEach((c, idx) => {
        if (!c) return;
        const el = document.querySelector(`[data-anchor="slot:${me.id}:${idx}"]`);
        if (el) {
          targets.push({
            el,
            label: `Drop to Swap #${idx + 1}`,
            run: () => send({
              action: spec.kind === 'discard' ? 'drag_discard_to_slot' : 'swap_drawn',
              slot_index: idx
            })
          });
        }
      });
    }
  } else if (spec.kind === 'slot') {
    const snap = g.snap_state;
    if (snap && snap.claimer_id === g.you_id) {
      if (snap.step === 'pick_card') {
        targets.push({
          el: els.discardPileBtn,
          label: `Drop to Match ${snap.target_rank}!`,
          run: () => send({ action: 'snap_pick', target_player_id: spec.playerId, slot_index: spec.slotIndex })
        });
      } else if (snap.step === 'give_card' && snap.give_to_player_id != null) {
        const oppSlotEl = document.querySelector(`[data-anchor="slot:${snap.give_to_player_id}:${snap.give_to_slot}"]`);
        if (oppSlotEl) {
          targets.push({
            el: oppSlotEl,
            label: 'Drop to Give Card',
            run: () => send({ action: 'snap_give', slot_index: spec.slotIndex })
          });
        }
      }
    } else if (g.turn_subphase === 'effect' && g.pending_effect && g.pending_effect.actor_id === g.you_id && g.pending_effect.stage === 'select') {
      const t = g.pending_effect.type;
      g.players.forEach((p) => {
        if (p.locked) return;
        p.cards.forEach((c, idx) => {
          if (!c) return;
          if (p.id === spec.playerId && idx === spec.slotIndex) return;
          if (t === 'queen_swap') {
            const srcIsMine = spec.playerId === g.you_id;
            if (srcIsMine && p.id === g.you_id) return;
            if (!srcIsMine && p.id !== g.you_id) return;
          }
          const el = document.querySelector(`[data-anchor="slot:${p.id}:${idx}"]`);
          if (!el) return;
          targets.push({
            el,
            label: t === 'king_peek_swap' ? 'Drop to Inspect Pair' : 'Drop to Swap',
            run: () => {
              const first = { player_id: spec.playerId, slot_index: spec.slotIndex };
              const second = { player_id: p.id, slot_index: idx };
              if (t === 'jack_swap') {
                send({ action: 'effect_jack_swap', target1: first, target2: second });
              } else if (t === 'king_peek_swap') {
                send({ action: 'effect_king_peek', target1: first, target2: second });
              } else if (t === 'queen_swap') {
                const own = first.player_id === g.you_id ? first : second;
                const opp = first.player_id === g.you_id ? second : first;
                send({ action: 'effect_queen_swap', own_slot: own.slot_index, opp_player_id: opp.player_id, opp_slot: opp.slot_index });
              }
            }
          });
        });
      });
    }
  }

  return targets;
}

function activateDrag(spec, clientX, clientY) {
  drag.active = true;
  drag.sourceEl = spec.sourceEl;
  drag.targets = buildDropTargets(spec);
  if (drag.sourceEl) drag.sourceEl.classList.add('dragging-source');
  drag.targets.forEach((t) => t.el.classList.add('drop-target-eligible'));

  const ghost = spec.cardData ? renderCardFace(spec.cardData, false) : renderCardBack(false, spec.emblem || 'K');
  ghost.classList.add('drag-ghost');
  els.fxLayer.appendChild(ghost);
  drag.ghostEl = ghost;

  const hint = document.createElement('div');
  hint.className = 'drop-hint-pill';
  hint.hidden = true;
  els.fxLayer.appendChild(hint);
  drag.hintEl = hint;

  updateDragPosition(clientX, clientY);
}

function updateDragPosition(clientX, clientY) {
  if (!drag.active || !drag.ghostEl) return;
  const w = drag.ghostEl.offsetWidth || 76;
  const h = drag.ghostEl.offsetHeight || 108;
  drag.ghostEl.style.transform = `translate(${clientX - w / 2}px, ${clientY - h / 2}px) rotate(-3deg) scale(1.06)`;

  // Magnetic hit-testing (24px forgiving halo around eligible drop zones)
  const HALO = 24;
  let best = null;
  let bestDist = Infinity;

  for (const t of drag.targets) {
    const r = t.el.getBoundingClientRect();
    if (
      clientX >= r.left - HALO &&
      clientX <= r.right + HALO &&
      clientY >= r.top - HALO &&
      clientY <= r.bottom + HALO
    ) {
      const cx = (r.left + r.right) / 2;
      const cy = (r.top + r.bottom) / 2;
      const dist = Math.hypot(clientX - cx, clientY - cy);
      if (dist < bestDist) {
        bestDist = dist;
        best = { target: t, rect: r };
      }
    }
  }

  if (drag.hovered && (!best || drag.hovered.target !== best.target)) {
    drag.hovered.target.el.classList.remove('drop-target-hover');
  }

  drag.hovered = best;
  if (best) {
    best.target.el.classList.add('drop-target-hover');
    drag.hintEl.textContent = best.target.label;
    drag.hintEl.style.left = `${(best.rect.left + best.rect.right) / 2}px`;
    drag.hintEl.style.top = `${Math.max(best.rect.top - 10, 40)}px`;
    drag.hintEl.hidden = false;
  } else {
    drag.hintEl.hidden = true;
  }
}

function finishActiveDrag(commit) {
  const chosen = commit && drag.hovered ? drag.hovered.target : null;
  if (drag.active) {
    drag.suppressClickUntil = Date.now() + 260;
  }
  cancelActiveDrag();
  if (chosen) {
    chosen.run();
  }
}

function cancelActiveDrag() {
  if (drag.sourceEl) drag.sourceEl.classList.remove('dragging-source');
  drag.targets.forEach((t) => {
    t.el.classList.remove('drop-target-eligible', 'drop-target-hover');
  });
  if (drag.ghostEl) drag.ghostEl.remove();
  if (drag.hintEl) drag.hintEl.remove();
  drag.pending = null;
  drag.active = false;
  drag.ghostEl = null;
  drag.hintEl = null;
  drag.sourceEl = null;
  drag.targets = [];
  drag.hovered = null;
}

function orderOpponentsFromMe(players, myId) {
  const idx = players.findIndex((p) => p.id === myId);
  if (idx < 0) return players;
  const ordered = [];
  for (let i = 1; i < players.length; i++) {
    ordered.push(players[(idx + i) % players.length]);
  }
  return ordered;
}

function makeBadge(text, extraClass) {
  const s = document.createElement('span');
  s.className = `badge ${extraClass || ''}`;
  s.textContent = text;
  return s;
}

function escapeHtml(str) {
  return String(str).replace(/[&<>"']/g, (ch) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  }[ch]));
}

// ============================================================================
// Event Bindings & Bootstrap
// ============================================================================

function getValidNameOrWarn() {
  const name = els.playerNameInput.value.trim();
  if (!name) {
    showToast('Enter a nickname first!', true);
    els.playerNameInput.focus();
    return null;
  }
  return name;
}

function bindEvents() {
  // Home Actions
  els.quickSoloBtn.addEventListener('click', () => {
    const name = getValidNameOrWarn();
    if (!name) return;
    send({ action: 'quick_solo', name, bot_count: 2 });
  });

  els.createRoomBtn.addEventListener('click', () => {
    const name = getValidNameOrWarn();
    if (!name) return;
    send({ action: 'create_room', name });
  });

  els.joinRoomBtn.addEventListener('click', () => {
    const name = getValidNameOrWarn();
    if (!name) return;
    const code = els.joinCodeInput.value.trim().toUpperCase();
    if (code.length < 4) {
      showToast('Enter a valid 4-letter room code.', true);
      els.joinCodeInput.focus();
      return;
    }
    const saved = loadSession(code);
    send({ action: 'join_room', room_code: code, name, session_token: saved ? saved.token : '' });
  });

  els.joinCodeInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') els.joinRoomBtn.click();
  });

  els.playerNameInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      if (els.joinCodeInput.value.trim().length >= 4) els.joinRoomBtn.click();
      else els.quickSoloBtn.click();
    }
  });

  // Top Bar & Game Dropdown Menu
  els.copyLinkBtn.addEventListener('click', copyInviteLink);
  els.lobbyCopyBtn.addEventListener('click', copyInviteLink);

  els.headerBotSpeed.addEventListener('change', () => {
    send({ action: 'update_config', config: { bot_speed: els.headerBotSpeed.value } });
    showToast(`Bot pace set to ${els.headerBotSpeed.value}`);
  });

  els.menuBotSpeed.addEventListener('change', () => {
    send({ action: 'update_config', config: { bot_speed: els.menuBotSpeed.value } });
    showToast(`Bot pace set to ${els.menuBotSpeed.value}`);
  });

  els.tableMenuBtn.addEventListener('click', (e) => {
    e.stopPropagation();
    els.tableMenuDropdown.hidden = !els.tableMenuDropdown.hidden;
  });

  document.addEventListener('click', (e) => {
    if (!els.tableMenuDropdown.hidden && !els.tableMenuDropdown.contains(e.target) && e.target !== els.tableMenuBtn) {
      els.tableMenuDropdown.hidden = true;
    }
  });

  els.menuRestartRound.addEventListener('click', () => {
    els.tableMenuDropdown.hidden = true;
    send({ action: 'restart_round' });
  });

  els.menuNewMatch.addEventListener('click', () => {
    els.tableMenuDropdown.hidden = true;
    send({ action: 'new_match' });
  });

  els.menuReturnLobby.addEventListener('click', () => {
    els.tableMenuDropdown.hidden = true;
    send({ action: 'return_to_lobby' });
  });

  els.menuLeaveTable.addEventListener('click', () => {
    els.tableMenuDropdown.hidden = true;
    send({ action: 'leave_room' });
  });

  // Lobby Controls
  els.addBotBtn.addEventListener('click', () => send({ action: 'add_bot' }));
  els.leaveLobbyBtn.addEventListener('click', () => send({ action: 'leave_room' }));
  els.startGameBtn.addEventListener('click', () => send({ action: 'start_game' }));

  els.settingJokers.addEventListener('change', () => {
    send({ action: 'update_config', config: { include_jokers: els.settingJokers.checked } });
  });
  els.settingTargetScore.addEventListener('change', () => {
    send({ action: 'update_config', config: { target_score: Number(els.settingTargetScore.value) } });
  });
  els.settingBotSpeed.addEventListener('change', () => {
    send({ action: 'update_config', config: { bot_speed: els.settingBotSpeed.value } });
  });

  // Table Center Piles (support BOTH click/tap AND drag-and-drop!)
  els.drawPileBtn.addEventListener('click', () => {
    if (Date.now() < drag.suppressClickUntil) return;
    send({ action: 'draw_deck' });
  });
  els.drawPileBtn.addEventListener('pointerdown', (e) => {
    if (els.drawPileBtn.disabled) return;
    beginPointerDrag(e, {
      kind: 'deck',
      sourceEl: els.drawPileBtn,
      cardData: null,
      emblem: '?'
    });
  });

  els.discardPileBtn.addEventListener('click', () => {
    if (Date.now() < drag.suppressClickUntil) return;
    send({ action: 'draw_discard' });
  });
  els.discardPileBtn.addEventListener('pointerdown', (e) => {
    if (els.discardPileBtn.disabled || !state.game || !state.game.top_discard) return;
    beginPointerDrag(e, {
      kind: 'discard',
      sourceEl: els.discardPileBtn,
      cardData: state.game.top_discard
    });
  });

  els.snapBtn.addEventListener('click', () => send({ action: 'snap_claim' }));

  // Global Pointer Listeners for Drag & Drop
  window.addEventListener('pointermove', (e) => {
    if (!drag.pending && !drag.active) return;
    if (drag.pending && !drag.active) {
      if (Math.hypot(e.clientX - drag.pending.startX, e.clientY - drag.pending.startY) >= 8) {
        activateDrag(drag.pending, e.clientX, e.clientY);
      }
    }
    if (drag.active) {
      e.preventDefault();
      updateDragPosition(e.clientX, e.clientY);
    }
  }, { passive: false });

  window.addEventListener('pointerup', () => {
    if (drag.active) finishActiveDrag(true);
    else drag.pending = null;
  });

  window.addEventListener('pointercancel', () => {
    cancelActiveDrag();
  });

  // Modals & Sound
  els.rulesBtn.addEventListener('click', () => { els.rulesModal.hidden = false; });
  els.scoreboardBtn.addEventListener('click', () => { els.scoreboardModal.hidden = false; });

  els.soundBtn.addEventListener('click', () => {
    const on = sound.toggle();
    els.soundBtn.textContent = on ? '🔊' : '🔇';
    showToast(on ? 'Sound effects enabled' : 'Sound muted');
  });

  document.querySelectorAll('[data-close-modal]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = $(btn.getAttribute('data-close-modal'));
      if (target) target.hidden = true;
    });
  });

  const dismissSummary = () => {
    if (state.game) state.summaryDismissedForRound = state.game.round_number;
    els.summaryModal.hidden = true;
  };
  els.closeSummaryBtn.addEventListener('click', dismissSummary);
  els.inspectTableBtn.addEventListener('click', dismissSummary);

  els.nextRoundBtn.addEventListener('click', () => {
    if (!state.game) return;
    send({ action: state.game.phase === 'match_over' ? 'start_game' : 'next_round' });
  });

  [els.rulesModal, els.scoreboardModal].forEach((modal) => {
    modal.addEventListener('click', (e) => {
      if (e.target === modal) modal.hidden = true;
    });
  });

  // Keyboard shortcuts (Desktop quality-of-life!)
  document.addEventListener('keydown', (e) => {
    const tag = (e.target && e.target.tagName || '').toLowerCase();
    if (tag === 'input' || tag === 'textarea' || tag === 'select') return;

    if (e.key === 'Escape') {
      els.tableMenuDropdown.hidden = true;
      els.rulesModal.hidden = true;
      els.scoreboardModal.hidden = true;
    } else if (e.code === 'Space' && state.game && state.game.can_snap) {
      e.preventDefault();
      send({ action: 'snap_claim' });
    } else if (
      e.key === 'Enter' &&
      state.game &&
      state.game.current_player_id === state.game.you_id &&
      state.game.turn_subphase === 'turn_end' &&
      !state.game.snap_state
    ) {
      e.preventDefault();
      send({ action: 'end_turn' });
    }
  });
}

function init() {
  bindEvents();

  try {
    const savedName = localStorage.getItem('kabooz_name');
    if (savedName) els.playerNameInput.value = savedName;
  } catch {
    // ignore
  }

  const urlCode = getRoomCodeFromUrl();
  if (urlCode) {
    els.joinCodeInput.value = urlCode;
  }

  connectWs();
  // Keepalive ping every 25s so cloud reverse proxies (Render / Fly.io) never drop idle WebSockets
  setInterval(() => {
    if (state.ws && state.ws.readyState === WebSocket.OPEN) {
      state.ws.send(JSON.stringify({ action: 'ping' }));
    }
  }, 25000);
  window.addEventListener('resize', () => {
    if (!state.game || state.game.phase === 'lobby') return;
    const nowMode = isMobileSpotlightMode(state.game);
    if (nowMode !== state.lastSpotlightMode) {
      cancelActiveDrag();
      render();
    }
  });

  setInterval(() => {
    updateCountdownPill();
    let needsRender = pruneSlotHighlights();
    if (state.dualOpponentIds && Date.now() >= state.dualExpiresAt) {
      state.dualOpponentIds = null;
      state.dualExpiresAt = 0;
      needsRender = true;
    }
    if (needsRender && state.game && state.game.phase !== 'lobby') {
      render();
    }
  }, 250);
}

init();
