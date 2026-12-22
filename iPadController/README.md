# Relay Pad

**Development branch.** On a newer host that provides the Pitch Play part selector, tap **PITCH** to open the bank. The same key then reads **RIFF** or **BASS**. Tap it to choose the part for the next mix. During automatic playback the pads show the performance and ignore taps. **CUE** marks the source at its original pitch. The last released host continues to show **PITCH**.


Relay Pad is a separate landscape iPad app. The Mac hosts the music library, analyzes tracks, runs transitions and visuals, and plays all audio. The iPad pairs over an encrypted local Multipeer Connectivity session and upgrades to an authenticated USB link when available. You can keep using the Mac controls while connected.

The layout follows [Pioneer DJ’s DDJ-FLX4](https://www.pioneerdj.com/en/product/dj-controllers/ddj-flx4/). The [hardware photo](https://www.pioneerdj.com/product-images/557/7d1a9b8f-5d35-4ab0-9b49-1e7d0d98007d/ddj-flx4_2.png) informed the wheel, mixer, pad and transport positions. The controls are drawn in SwiftUI. The preview uses the same drawing code with sample readings.

## Full Auto

Pair Relay Pad 1.2 with Relay 0.7.0 or newer. Choose the crate on the Mac and enable **Assist**. Tap **Full Auto** in the top row. **Auto On** and its amber light indicate the Mac is choosing and arming each next song. The incoming title appears on the idle deck. Press **Mix Now** to move ahead. Tap **Auto On** to stop automatic selection without cutting an audible crossfade. A slide off the button cancels your tap. Older Mac builds omit this switch.

Relay Pad 1.3 and Relay 0.7.1 add a pace key beside **Full Auto**. Tap the current pace and choose **Fast** (about 25–40 seconds), **Medium** (50–75 seconds) or **Near End** (last strong phrase). You can change it from either screen. The Mac keeps the existing plan ready until it can safely replace it. An imminent or active transition will finish first. Use the Mac menu if you still have Pad 1.2.

## Install once from the Mac

1. Plug in an iPad running iPadOS 16 or later. Unlock it and trust the Mac if prompted.
2. Open [RelayPad.xcodeproj](RelayPad.xcodeproj) in Xcode. Under **RelayPad → Signing & Capabilities**, choose your development team. If Xcode requests a unique bundle ID, change the iPad target’s ID to a name you own.
3. From Xcode’s **Product → Destination** menu choose your named iPad. If it is missing, open **Window → Devices and Simulators → Devices** and check pairing. Enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) on the iPad if Xcode requests it, then press **⌘R**. Apple’s [device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) covers signing and provisioning. The app has to be signed for your device.
4. If the iPad shows **Untrusted Developer**, open **Settings → General → VPN & Device Management → Developer App**. Verify your own Xcode account and Relay Pad are listed. Tap **Trust** for that account and confirm. Stay online for verification. [Device certificate instructions](https://docs.flutter.dev/platform-integration/ios/setup) cover this iOS prompt.
5. Once installed, launch **Relay Pad** on the iPad. No cable is required for local control. In the VJ toolbar tap **SCRIPT** to switch between LATIN and ORIG on the Mac.

## Update an installed iPad

Keep your current signing team and bundle ID. Plug in and unlock the iPad, open [RelayPad.xcodeproj](RelayPad.xcodeproj) on the Mac, and select your named iPad under **Product → Destination**. If an earlier run is active, press **⌘.** in Xcode. Press **⌘R** to replace the old build. Keep the existing app installed. If Xcode asks about a project changed on disk, reopen the project to load the new files. Wait for a break in playback before quitting and reopening Relay on the Mac.

## Use the cable

Pair over the local network first. With both apps updated, plug one trusted iPad directly into the Mac with a data cable. The Link key turns green and reads **USB** only after the two apps have authenticated their cable connection. The Mac menu shows the same route. An iPad that only charges will continue to say **WI-FI**. Try another data cable or USB port, keep the iPad unlocked, and confirm the trust prompt if one appears.

The Mac normally sends board updates 40 times per second over USB. A tap can now trigger a reply between updates. Both devices process cable data away from the screen drawing thread. Unplugging falls back to the existing wireless session if it is still available. The iPad resends unconfirmed controls and the Mac ignores duplicates. If both paths drop, press **⌘I** to pair again. Keep Wi-Fi enabled for discovery and fallback. The audio always comes from the Mac.

## Select a track on the iPad

Turn **ASSIST ON** and tap **PICKS** beside Link. The idle deck shows six **Suggested Next** rows at a time. The other deck and both mixer channels stay live.

- **NEXT** reveals the other six slots. **NEW PICKS** and **BACK** turn the page on both devices. A gold stripe marks a custom routine. Each row shows the technique, reason, tempo, key and time to an available cue.
- For a private audition, select a separate headphone output under **OUT** on the Mac. Tap **CUE** beside any suggestion to hear the transition. Tap **STOP** to end the preview. The deck stays loaded with its original recording. Disconnecting the headphone output removes the buttons and cancels the preview.
- The transition menu marks suggested techniques for the two loaded tracks with a mint star. The check mark shows the selected technique. A blank star column means the Mac has no current recommendation for that move.
- Tap a row to load the indicated deck. Loading leaves the current song playing. Tap **ARM IN** to queue the proposed phrase when available, or use **MIX NOW** or **MIX LATER**. Tap **DECK A**, **DECK B** or **PICKS** to return to the platter.
- When both decks are playing, a cue is held, a mix is armed or a file is loading, the list locks. Expired taps are ignored. A change of lead deck closes the list.
- An early adjustment to the EQ, filter, FX amount or level glides back to the setup for an armed mix. The last moments of the handoff are protected. Use **Cancel** or **Take Over** for full manual control.

## Pair before a set

1. Launch the updated Relay app on the Mac. Press **⌘I** or choose **Relay → iPad Controller**.
2. Keep both devices close, turn on Wi-Fi, and allow Local Network access on each device. Open Relay Pad and tap your Mac’s name.
3. Compare the **Relay iPad** number on the two screens and accept the matching invitation on your Mac. Wait until both titles and live BPM appear on the iPad.
4. Load tracks and select audio outputs on the Mac. Test with the master low. Start deck A, move its filter, double-tap to center it and check the Mac follows. Drag the crossfader and check the meters. Try a loop, then release a held roll and confirm the track catches up.
5. Tap Link or the Mac name on the iPad to disconnect, or turn off the controller from the Mac. After disconnecting or returning from the background, press **⌘I** on the Mac to enable pairing again and select it on the iPad. Keep the Mac available for precise timing when local wireless latency varies.

If no Mac appears, check that both apps came from the same build, controller mode is enabled and local network access is allowed. Try **Search again**. A trusted private Wi-Fi network can help when school Wi-Fi isolates devices. Only approve a connection you initiated.

## Play

- **Decks** — Tap play/pause. Hold CUE at the cue point to audition. Touch and turn a platter in VINYL to scratch. In CD mode, turn while playing for a temporary nudge. SLIP keeps the underlying playhead moving during a scratch.
- **Mixer** — Drag knobs up or down. Grab fader caps and drag in their travel direction. Double-tap any dial or slider to reset it. The crossfader returns to center, channel levels to 85%, master to 45%, tempo to native, and EQ, filter and FX amount to neutral.
- **Headphone cue** — On the Mac, choose a separate headphone output using **OUT** in Assist or **CUE OUT** in Manual. Until then, the iPad shows which menu to open and keeps both cue buttons dim. Tap **PFL A** or **PFL B** above a channel fader to listen to that deck privately. The gold light shows which deck is in your headphones. Tap the other deck to switch, or tap the lit button to stop monitoring.
- **Headphone level** — Drag **PHONES** under MASTER to change the headphone volume independently of the room volume. Double-tap PHONES to return to 35%. The headphones connect to the Mac. If the private output disappears, select it again on the Mac and start a fresh drag.
- **Headphone mix** — While listening through **PFL A** or **PFL B**, drag **CUE ↔ MAIN** up to hear the room mix alongside the selected deck. Try 25% MAIN to line up the next kick, then turn all the way to MAIN to check what the crowd hears. The room volume stays put. Drag down or double-tap to hear just the selected deck again. Both headphone dials stop responding if the private output disconnects.
- **Beat matching** — Each deck shows its current BPM and original tempo. The four lights follow the beat grid. Drag TEMPO for a coarse change, then tap **−** or **+** next to the wheel for 0.02 percentage point steps. **QUANT** snaps new cue and loop positions to the grid. EQ and filter labels show the Mac’s gain and cutoff values as you mix.
- **Beat FX** — Tap **FX** beside either jog to cycle through ECHO, DUB, JET, GATE, PAN, SPACE and CRUSH. Use the key below it to step through beat lengths, room sizes for SPACE or bit depths for CRUSH. Drag the knob to dial in up to 75%. **FX ON** switches between 40% and dry. Double-tap the knob for dry. Try DUB at ¾ beat on the last vocal of a phrase.
- **Pads** — Choose CUE, JUMP, LOOP, ROLL or C-LOOP above each bank. Hold a ROLL pad and lift to release it. A detected drop may be marked on a cue pad. The upper 4 LOOP button toggles a four-beat loop.
- **Pitch Play** — Load both decks. On the deck with the sound you want to sample, tap PITCH. Tap the beat count to cycle through ½, 1, 2 and 4 beats, then tap CAPTURE at the sound. When the pads light up, play the sampled sound in semitone steps. The upper display shows the target key and the suggested pad numbers. Gold marks the next note. The deck color marks the note playing now. Tap DEMO to hear a measured pattern when available or STOP to silence it. If no line fits, you can still play the pads by hand. Keep the other deck playing while you try it.
- **Stems** — In either mode, tap VOCALS, DRUMS, BASS or INSTR. to mute or restore that part. INSTR. covers the remaining instruments. Tap the SOLO key under a part to hear it alone. Tap NO VOX for the whole backing track or FULL MIX to restore every part. Each colored strip shows the level of its part. Dim controls mean the Mac hasn’t supplied the parts yet. Use **Performance → Prepare Library** on the Mac to process local files.
- **Assist** — Tap MANUAL to enable assist. Choose the transition name to open the full list, or move one step with the arrows. **MIX NOW** triggers the selected transition. **MIX LATER** asks the Mac to time the handoff during the playing track’s last substantial section. Tap the countdown to cancel or tap MIX NOW to move it forward. The gold key also follows the Mac’s START, CANCEL and TAKE OVER actions.
- **Hold a phrase** — After MIX LATER, the Mac checks whether the current track can play another eight or four bars. If it can, tap **HOLD +8 BARS** or **HOLD +4 BARS** in the MASHUP position. The countdown updates and the display confirms the extension. You can extend each queue once. For fixed cues or a track with too little music left, this spot shows why Hold is unavailable. When the Mac schedules the transition, the same spot shows seconds to the start and then the time remaining.
- **Mashup** — With two prepared tracks loaded and assist on, tap MASHUP when it lights green. Follow the active parts on the upper display and the stem level strips. Tap **TO A** or **TO B** to finish on that deck. Tap **TAKE OVER** to handle the controls yourself.

## Run the visuals from the iPad

Tap **VJ** next to the Mac name. The left side of the top row becomes a set of projector controls. The decks, faders, pads, queued transition and takeover keys stay in place. The Mac supplies the catalog and settings over the same paired connection. All pictures and audio come from the Mac.

The updated controller with Mac 0.8.3 or later offers **VJ → OUTPUT → LOOKS**. Choose **CLEAR**, **DREAM** or **SOFT** for the film. Choose **AUTO** for music-directed lighting or hold **MATRIX**, **THREAD**, **GANTRY** or **ECLIPSE**. **BACK** returns to routing. The Mac keeps these settings if you disconnect. Run the updated source once from Xcode to add these keys to an existing iPad. Older Macs omit the page.

With Mac 0.8.4 or later, **CURTAIN** follows highlights and movement from the video and lights lyrics word by word. Use **LED OUT** to show it on the second display. Choose **LYRIC LED** for the main display. The Mac still runs both outputs and all audio.

With Mac 0.8.9 and the updated controller, tap **VJ → OUTPUT → LOOKS → GLASS**. Glass follows the shot colours, the music and the handoff. Use **BACK** and enable **LED OUT** to send it to a second display. On the Mac, **Visuals → Outputs → Arrange film + LED wall** positions both windows. The existing iPad app still controls the decks. An older iPad build shows **AUTO** when Glass is selected on the Mac.

1. Tap **OUTPUT** to choose the main screen treatment. **VIDEO + LED** mixes footage with light and lyric breaks, **FOLLOW VIDEO** stays with available footage and **LYRIC LED** uses words and lights. **MAIN OUT** and **LED OUT** show or hide separate Mac windows. Slide off before releasing to cancel. You can set up the look with both windows closed. Tap **‹ VJ** to return to the scene controls. On an older Mac build, **SCREEN** operates the single window.
2. Tap the arrows beside **Scenes** to step through the Mac’s menu. Tap the scene name for five direct scene keys. The side arrows now page through banks. Choosing a scene switches the main screen from **LYRIC LED** to **VIDEO + LED**. The separate LED output keeps its setting. Tap **‹ VJ** to return.
3. **Auto** returns to automatic visuals. Tap it again to cycle the available scene groups. The Mac remembers your group while you pin a scene.
4. **Lyrics** switches the words on or off. **Timed** limits the audience screen to timed sources. **All** appears only if you already allowed local recognition on the Mac. **Motion** turns on the words and cycles through the Mac’s lettering styles.
5. Tap **‹ DJ** to restore the usual toolbar. This leaves the visuals running.

Older Mac versions retain their original controls. **VJ** appears only with a compatible scene catalog. A Mac without the Beat FX selectors keeps the original ECHO dial and VINYL placement. **CUE ↔ MAIN** appears when the Mac provides a master feed for private monitoring. A Mac that supports only Manual headphone cueing shows PFL only in Manual and omits both headphone dials.

## Developer checks

Run from this folder. The Xcode command builds an unsigned iPad app. The Swift command compiles an offscreen preview that checks control geometry, Beat FX selection, headphone routes, conflicting touches, double-tap resets, jog direction, stem banks, Pitch Play, queue controls, mashup states and JSON compatibility before rendering the sample images.

```sh
mkdir -p .build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project RelayPad.xcodeproj -scheme RelayPad -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath .build/ipad CODE_SIGNING_ALLOWED=NO build
swiftc -module-cache-path .build -D PAD_WALL_CATALOG Shared.swift Panel.swift Face.swift ../Native/WallScenes.swift Preview/main.swift -o .build/show && .build/show
```

The Mac build also compiles **Shared.swift** from this directory. Keep this source file with the project when rebuilding the Mac. An installed Mac app runs by itself.

Use `.build/show --checks-only` for headless checks at four landscape sizes. To test a different scene order and a partial final bank, compile again without `-D PAD_WALL_CATALOG` and `../Native/WallScenes.swift` and run with `--checks-only`. The `--manual-preview` and `--timing-preview` flags render individual sample screens without a window.
