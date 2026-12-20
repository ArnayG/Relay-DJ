# Song requests

Press **⌘R** or choose **Relay → Song Requests…** on the Mac. The DJ booth and iPad controller work independently of this feature. Opening the panel does not open a network port.

1. Connect the Mac and phones to the same trusted private network. Choose your Mac’s Wi-Fi address in the panel. If the menu is empty, join a private Wi-Fi network and press **Refresh Wi-Fi**.
2. Press **Start requests** and allow local network and incoming connection access for Relay if macOS prompts. **Enlarge QR** shows a scannable code you can put on a second display without revealing the queue. **Copy guest link** also works. Only share it with the party.
3. Guests scan with a phone camera and enter a song title and optional artist in the browser. No app, account or name is needed. Guests get a receipt. They cannot browse the Mac’s music, see other requests or change playback.
4. Choose **Show requests** to moderate. Repeat titles with the same artist are tallied together after punctuation, spacing, case and accent normalization. **Pin** moves a request to the top. **Dismiss** removes it. **Find** searches the Mac library when a unique match is available. You still choose when to load a deck or start a transition. If you import more music, reopen the panel with **⌘R** to refresh its library matches.
5. Minimize to keep the link open. **Stop requests**, closing the panel, quitting Relay or reaching three hours ends access. Starting again makes a new QR code. The queue stays in Mac memory until dismissed or Relay quits.

## Put a request into a prepared set

1. Check the **Library** line on the Mac and click **Approve** for the recording you want. Pinning only sorts the queue. Approval stays on the Mac until revoked, dismissed, invalidated by a changed match or cleared when the app quits.
2. Stop playback and previews, open a prepared set, then right-click the track you want to replace. Choose **Replace with approved request** and the local song. A label identifies a song outside your current genre or Party filters. Choosing it makes a one-song exception.
3. The app checks timing, cue points, tempo and neighboring transitions. It keeps every slot’s start and length, renders the affected handoffs and saves a new copy. Listen to the previous and replacement rows with **Listen** before starting the set.

The original remains available. Hidden songs, duplicate editions and tracks excluded by the fresh-play setting stay unavailable. If a song is too short or has no suitable phrase, try a different slot. **Revoke** or **Dismiss** before the edit finishes to prevent the change. Existing saved copies stay intact. A guest cannot approve a recording, start playback, view the set or see the DJ’s decisions.

## Before guests arrive

Try one real request from a phone connected to the party network. Campus and guest networks often isolate connected devices. If phones cannot reach the Mac, use a private router or a hotspot that permits communication among its clients. Start a fresh session after changing networks. The current version supports private IPv4 on the selected Mac interface. It has no remote service, cellular fallback or public URL.

The guest form uses unencrypted local HTTP. Anyone with network access and the current link can request songs. Keep private information out of the form. The Mac limits input to 96 characters per field, keeps a short-lived hash of a device address for throttling, and discards that data when the listener stops. A device can submit one song per 30 seconds and must wait three minutes to repeat its most recent request. The room allows 60 accepted requests per minute and 100 distinct pending songs. Counts describe submissions, not verified individual people.

## Verification

The standalone test exercises parsing, limits, library matching, pinning, removal, duplicate tallying and approval revocation. Run the native app with `--check --request-edit` to rehearse an edit with five analyzed recordings and no listener. Add `--isolated` to check the staged save and compare reopened audio in the test directory. The local transport test binds only to the Mac’s loopback interface. The preview renders the real SwiftUI and WebKit screens with sample data and a placeholder code.

Run these commands from the project root.

```sh
swiftc -module-cache-path .build -D REQUEST_PREVIEW Requests/*.swift Requests/Tests/main.swift -o Requests/Tests/verify
Requests/Tests/verify --local
Requests/Tests/verify --preview
```

Loopback GET, valid submission, invalid token and throttled retry passed. A physical phone on the party Wi-Fi was unavailable for testing.
