# Terminator Companion extension

A small Manifest V3 extension that lets the Terminator Mac app list, close and measure browser tabs.
It works in any Chromium browser (Chrome, Brave, Edge, Arc). It has no host permissions and no content
scripts; it only requests `tabs`, `debugger` and `alarms`.

## How it works

- The background service worker connects to `ws://127.0.0.1:47615` (the app's local bridge) and reconnects
  with a 1 to 30 second backoff. A keepalive ping every 20 seconds keeps the service worker alive.
- It sends the tab list on connect and whenever tabs are created, removed, activated or updated.
- On `close` it removes that tab. On `measure` it attaches `chrome.debugger` to each http(s) tab (four at a
  time), reads `Performance.getMetrics` twice one second apart (JS heap, DOM nodes, CPU%), and detaches in a
  `finally` block. Discarded tabs and `chrome://` style pages get an error instead of being attached.
- Several browsers can be connected at once. Each sends a random per-install id (stored in the extension's
  own IndexedDB, no extra permission) and its brand in `hello`; the app keeps one session per browser and
  shows all their tabs together.
- The browser shows its "is debugging this browser" bar only while a measurement is running.
- If the app is not running, the extension retries with a backoff; an `alarms` alarm also wakes it every 30 s,
  since the browser stops an idle service worker and its timers with it. While connected the alarm does nothing.

The app only accepts the connection from this extension: the WebSocket upgrade must carry
`Origin: chrome-extension://gklcaoljioijakmfijegnoeldojflapi`. That ID is fixed by the public `key` in
`manifest.json`, so it is the same for everyone who loads the extension unpacked. The matching private key
was discarded and is not in this repository.

## Install (unpacked)

1. Open `chrome://extensions` (or `brave://extensions`, `edge://extensions`).
2. Turn on Developer mode, choose "Load unpacked", and select this `extension/` folder.
3. Check that the extension ID shown is `gklcaoljioijakmfijegnoeldojflapi`.

## How to verify it works

Try this in a throwaway browser profile first, then in your daily browser. Start the app so port 47615 is
listening.

- [ ] The extension loads without errors, and its ID matches the one above.
- [ ] With the app running, the tab list appears in the app within a second or two; opening, closing,
      retitling and switching tabs updates it.
- [ ] Quit the app, wait, start it again: the extension reconnects on its own (backoff up to 30 seconds).
- [ ] Leave the browser idle for a few minutes with the app running: the connection stays up (the service
      worker is not suspended).
- [ ] "Close" in the app closes exactly the chosen tab, including a tab in another window.
- [ ] "Measure" fills JS heap, DOM nodes and CPU% for normal http(s) tabs; busy tabs show higher CPU.
- [ ] While measuring, the debugging bar appears; afterwards it disappears and no tab stays attached
      (check `chrome://inspect/#pages` shows nothing attached).
- [ ] `chrome://` pages, the New Tab page and discarded tabs show an error rather than numbers, and do not
      stop the other tabs from being measured.
- [ ] Closing a tab in the middle of a measurement does not hang it or leave the bar up.
- [ ] A normal web page cannot talk to the bridge: in a page's DevTools console,
      `new WebSocket("ws://127.0.0.1:47615")` fails (the app rejects its Origin).
- [ ] Load the extension in a second Chromium browser (for example Brave or Edge) while the first is still
      running: tabs from both browsers appear, "Close" closes the tab in the right browser, and neither
      connection drops the other.
