# U_player

Personal iPhone experiment using the YouTube mobile site inside WKWebView. No subscription, backend or API key is configured. YouTube receives normal web requests and may set cookies. This is independent of Brave.

## Run on your phone

1. Install full Xcode with iOS support on the Mac. Open U_player.xcodeproj.
2. Select the U_player target under Signing & Capabilities. Enable automatic signing and select your Apple ID's Personal Team. If the identifier is taken, change it to a unique one.
3. Connect and trust an iPhone running iOS 17 or later. Enable Developer Mode if prompted. Choose the iPhone as the run destination and press Command-R.
4. Search for a song or artist and select a result. The search results become the queue. Open Up Next to select another track. Use the menu beside a search result to play it next or append it.
5. Check previous, next and automatic advance at the end of a song. Minimize Now Playing and search again while listening.
6. When Native audio appears, lock for 60 seconds and test pause, resume and next. Repeat away from the Xcode debugger. Web playback can stop when iOS suspends WebKit. Loading another song needs web access even when the current song is playing natively.

## Limits

The interface is music only. The underlying mobile site can still transfer video data. Search depends on the page layout and may include non-music results. Ad filtering is experimental. Ads and sponsorships can still play. YouTube can change its site or restrict playback. Review its terms before use.

Run `node Tests/filter.cjs` and `node Tests/playback.cjs` for simulated checks. Filter the Xcode console for U_player to diagnose playback.

## Local library

Use the menu beside any result or in Now Playing to add a song to a playlist. Open Playlists to play, edit, or create lists. Swipe a playlist to rename or delete it. Your lists are stored in Application Support and survive relaunches. Deleting the app removes its local data. No Google account is required.

The last 20 searches are cached for repeat queries. The artwork cache uses up to 64 MB of disk space subject to HTTP caching rules. iOS may evict cached data. Audio still streams over the network.

Run `node Tests/search.cjs` and `sh Tests/library.sh` to check search parsing, playlist serialization, and cache eviction.

## Home and Now Playing

Home shows Quick Picks until the first song plays. Home shows recent distinct tracks. Library → Play History keeps the last 500 playback starts on this iPhone, including repeats. Clear removes the history without deleting playlists. Older entries from before the update have no timestamp. Starter mixes and stations open YouTube searches. Your Essentials uses listening history and playlists once available. The profile button changes the initials.

Native playback publishes artwork, queue position, title, artist and timeline to iOS Now Playing. Start a track, wait for Native audio, then swipe Home. On a compatible iPhone, touch and hold the Dynamic Island for playback controls. Web playback and the visibility of system controls depend on iOS.


Swipe down on Now Playing to minimize without stopping audio. Horizontal gestures still control seeking. In Up Next, Autoplay suggestions is enabled by default. Queued songs play first. At the end, U_player chooses an unqueued track from related results, the local library, recent songs, or cached searches. Artist matches, favorites and title similarity raise the ranking. Recent plays lower it. The queue stops if there are no candidates. Opening the next stream requires a network connection and may require unlocking if iOS suspends WebKit.
