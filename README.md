# Kabooz — Real-Time Multiplayer Card Game

A responsive web app for playing **Kabooz** (2–8 players) on laptops and phones, featuring shareable room links, memory-based AI bots, anti-cheat server-side card privacy, real-time tap-to-match snapping, and seamless reconnects.

## Quick Start (Local Laptop)

No external dependencies or package installs required on macOS (uses built-in Ruby stdlib + zero-build browser ES Modules):

```bash
./start.sh
```

Then open **http://localhost:3000** in your browser!
- To test multiplayer locally, open a second tab/incognito window and paste the invite link (`/room/XXXX`), or click **+ Add AI Bot** in the lobby.
- To play with friends on the **same Wi-Fi**, find your laptop's local IP (`ipconfig getifaddr en0`) and share `http://<YOUR_IP>:3000`.

### Run Automated Engine Tests

```bash
ruby test/engine_test.rb
```

## Deploy for Free (Always-On Public Link)

Because the backend is a single self-contained Ruby HTTP + WebSocket server packaged in a `Dockerfile`, you can deploy it for **\$0/month** on free cloud tiers:

### Option A: Render (Recommended — 1-Click Blueprint)
1. Push this folder to a GitHub repository.
2. Go to [render.com](https://render.com) → **New +** → **Blueprint** (or **Web Service** → Docker).
3. Connect your repo — Render reads `render.yaml` automatically and deploys your app to `https://<your-app>.onrender.com`.
4. Share `https://<your-app>.onrender.com/room/<CODE>` with friends on any laptop or phone!

### Option B: Fly.io
1. Install `flyctl` and run `fly auth login`.
2. Edit `app = "..."` in `fly.toml` to a unique app name.
3. Run `fly deploy` to get an HTTPS/WSS URL at `https://<your-app>.fly.dev`.

## Implemented Rules Summary
- **Card Values:** Joker (optional, on by default) = `-2`, Red King (`♥`/`♦`) = `-1`, Ace = `1`, `2–10` = face value, `J`, `Q`, Black King (`♠`/`♣`) = `10`.
- **Setup:** 4 face-down cards in a 2×2 grid; peek once at your bottom 2 cards (`#3` & `#4`).
- **Blind Draw Pile & Powers (`7–K`):** Cards drawn from the Draw Pile stay **face-down (blind)**—you decide whether to blind-swap it into your grid or flip & discard it directly. Powers trigger whenever a `7–K` hits the discard pile from a **draw-pile** turn (flipped straight to discard *or* flipped out of your hand during a blind swap). Drawing from the visible discard pile must swap and does not trigger powers.
  - `7`, `8`: Peek 1 of your own cards
  - `9`, `10`: Peek 1 opponent's card
  - `J`: Blind-swap any 2 cards
  - `Q`: Swap 1 of your cards with 1 opponent's card & peek at the card you receive
  - `K` (all 4 Kings): Peek any 2 cards, decide whether to swap, and announce your decision
- **Live Move Tracking & Mid-Game Controls:** Flying card animations, temporary slot callout tags (`TOOK 2♥`, `BLIND IN`, `⇄ SWAPPED`, `👀 PEEKED`), a structured **Live Move Tracker** sidebar, adjustable AI bot pace (`Chill / Normal / Fast`), and a `↻ Game` menu to restart rounds, reset scores, or return to the lobby anytime.
- **Tap-to-Match (Snap):** Anytime a table card matches the top discard rank, click **⚡ TAP MATCH**! First tapper must match ≥ 1 card (own or opponent's). Matching an opponent's card lets you slide one of your cards into their empty slot. Wrong guess or 0 matches = `+1` blind penalty card. Clearing all cards triggers **Auto-KABOO**.
- **KABOO & Counter-KABOO:** Call **KABOO** anytime at the start of your turn to lock your cards and trigger the final round. Opponents get 1 final turn or can skip it to **Counter-KABOO**. Caller wins (`0` pts) only with `≤ 3` pts and strictly the lowest score (caller loses ties). Failed callers take `hand points + 20` penalty.
