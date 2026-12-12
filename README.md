UglyNotch

A Dynamic Island for the MacBook notch. Hover the notch and it opens into music, timers, a file shelf, your school timetable, maps, sports and more, all without anything sitting under the notch itself.

Made by Sully and Claude.

Features
Music: Spotify and Apple Music with album art, synced lyrics, a draggable progress bar, like, shuffle and repeat, and one-click playlists. With Spotify connected it also shows what's playing on your iPhone.
Lock screen player: song, controls and lyrics in the middle of the lock screen. Click the cover for a full-screen view with the blurred cover behind and scrolling lyrics.
Volume and brightness: replaces the macOS pop-ups with a smooth bar in the island or on the edge of the screen.
Activities: charging (with time to 80%), low battery, AirPods connecting, unlocking, calls, timers and screen-time breaks.
Notifications and calls: notifications appear in the island with the sender's photo; incoming FaceTime and iPhone calls get Accept and Decline.
Clock: timer, stopwatch and alarms on one page.
Shelf: drop files on the notch to keep them; new screenshots and copied items land there too. Convert, AirDrop or bin from the right-click menu. Drag a window onto the notch to tuck it away.
Windows: snap windows to screen edges, corners or layouts shown in the island.
Weather: today and the week ahead.
Schedule: a two-week timetable and your Compass calendar together, with a month calendar and reminders before each class.
Ask: type commands like timer 10 min, message Mum on my way or open Safari.
Contacts: read and reply to your messages, call, FaceTime or use the keypad.
Map: search places and get directions, then hand them to Apple Maps.
Sports: official NBA Fantasy and Fantasy Premier League: your team, league, live games and player stats.
Students: a panic key that jumps to Classroom and mutes sound, and a key to jump back.
Customise: solid, Liquid Glass or album-colour styles, sizes, and where every page sits.
Requirements
A Mac with a notch (it also works on other Macs as a floating island)
macOS 14 or later (Liquid Glass needs macOS 26)
Xcode or the Command Line Tools: xcode-select --install
Build and run
git clone https://github.com/YOUR-USERNAME/UglyNotch.git
cd UglyNotch
./make-app.sh

Drag UglyNotch.app into Applications and open it. There's no Dock icon: look for the island at the notch and the capsule icon in the menu bar.

Permissions

macOS asks for these the first time they're needed. Each one is optional and only turns on the features listed.

Permission	Used for
Accessibility	Volume and brightness keys, window snapping, notifications and calls
Automation (Spotify, Music, Messages)	Showing and controlling music, sending messages
Contacts	The Contacts page
Full Disk Access	Reading your message history
Location	Your position on the map
Bluetooth	AirPods battery

After each rebuild macOS forgets the Accessibility permission. Remove UglyNotch from the list in System Settings → Privacy & Security → Accessibility, then allow the new one.

Setup

Everything is in the menu bar icon → Settings.

Spotify: create an app at developer.spotify.com, add the redirect URI shown in Settings → Spotify, then paste your Client ID and connect.
Weather: add your city in Tools.
Compass: in Compass open Tools → Sync My Schedule, copy your calendar link and paste it in Students.
Sports: add your NBA Fantasy or FPL team ID in Extras (the number after /entry/ on your Points page).
Notes
The lock screen player, brightness control and call detection use private or undocumented macOS features, so a macOS update could break them.
Sports data comes from the fantasy sites' public data feeds, which aren't official APIs.
Your settings, Spotify connection and calendar link stay on your Mac and are never uploaded.
