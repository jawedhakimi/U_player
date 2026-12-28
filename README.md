# U Player 2.0 · build 3

The default interface is SwiftUI. Existing explicit interface preferences are respected. Library → YouTube Music interface opens the optional web catalog. Search and online playback still use WebKit, so this build needs a connection for online content. Files imported through Downloads can play offline.

## New in 2.0

- **Settings** opens from the sliders in the native header or Options in the web catalog. Select a sleep timer, next-track preparation, autoplay, discovery preferences and queue restoration. Settings → Playback diagnostics shows session timing, buffer and interruption information. Export shares a text summary without track names or tokens.
- **Now Playing** supports horizontal swipes over the artwork for previous and next. Double-tap there to favorite a song. Use the track menu for sleep and settings.
- **Resume** restores the queue paused. Tap Play to continue. Position is saved periodically, on pause and on backgrounding. Turning restoration off removes the saved checkpoint.
- **Saved audio** supports off, continuous and 2–8 second crossfade transitions. Consecutive files must be present. Timing depends on decoding, available buffering and iOS scheduling. The three-band equalizer processes compatible mono/stereo float PCM. It takes effect on the next file prepared.
- **Music only** uses classified YouTube Music radio entries for automatic suggestions. Music + videos enables broader recommendations. User-selected playlists, search and Discovery radio can include other content. Genre and language preferences influence discovery queries. Daily Mix rotates local and suggested picks.
- **Sync** supports separate account credentials, opt-in import of liked music, selective playlist refresh, and reviewed changes. See [Google setup](GOOGLE_SETUP.md). Local data is shared across profiles. Switch only between accounts that may share this library.
- **CarPlay** includes a saved-audio list and Now Playing scene. The entitlement is intentionally absent from the ordinary signing configuration. Before device testing obtain Apple's audio approval, enable com.apple.developer.carplay-audio for the registered app and sign with the corresponding entitlement and provisioning profile.

Personal iPhone experiment using the YouTube mobile site inside WKWebView. No subscription, backend or API key is configured. YouTube receives normal web requests and may set cookies. This is independent of Brave.

## Hybrid interface

The optional hybrid interface opens the YouTube Music site for search, public playlists and recommendations. Choose your cookie settings on the site. U_player requests the desktop Safari layout and suspends the site's media playback. Selecting a track sends its video ID, title and artist to the existing native player. Playlist and shelf selections keep the tapped item and queue up to 500 loaded rows in page order. Automatic neighbors must carry an ATV or OMV type. Unclassified items can still be selected manually. Scroll to load more before picking a track. Autoplay uses YouTube Music radio entries marked as audio tracks or official music videos. If no eligible tracks are available, playback stops at the end of the queue. Shuffle randomizes upcoming tracks. Repeat cycles through all, one, and off. Search filters apply to loaded rows with published metadata.

U_player provides the full and minimized native players in hybrid mode. Tap Home to return to the catalog root. Use the Options menu beside Home for local playlists, YouTube Music Library or **Classic interface**. From Classic, choose **Library → YouTube Music interface** to return. Tap **Sign in** on YouTube Music to open the Google site in a separate WebKit view without injected scripts. WebKit shares persistent site data with the music page. Google may reject embedded sign-in. Tap the top-right account icon (Sync in Classic) for the [playlist sync settings](GOOGLE_SETUP.md), which is independent of website login. The site can change its layout or availability. Ad filtering is best effort. Web fallback may pause on lock, and advancing while locked depends on WebKit availability.

Run `node Tests/hybrid.cjs` to check selection and queue handoff. To restore the original build, switch to `codex/pre-hybrid` and rebuild in Xcode.

## Downloads

Use **Download this song** in the player or **Download playlist** in Up Next or a saved playlist. Only save music you have permission to download. The queue prefers linked files, then checks for a direct, unprotected audio file for the selected song. Some tracks have no compatible file. Tap the failure label for details or retry. Keep the app open during transfers. Manual downloads can use cellular data.

Open **Downloads** below YouTube Music or in Classic’s Library. Choose **New local song** for a standalone track, or pick a song to associate it with an existing playlist entry. Import from Files or paste a direct HTTPS audio link ending in MP3, M4A, AAC, WAV, AIFF, FLAC or CAF. Use files you have permission to save. YouTube watch links and streaming pages do not provide downloadable files here.

Saved audio appears in **Files → On My iPhone → U_player → Music**. Tap a saved song in Downloads to play the offline queue. Hold a row to share it. Deleting a download also forgets its link. Keep a separate copy before uninstalling the app.

To automate downloads, attach a link with **Save link for automatic download** and enable a U_player playlist or **U_player favorites**. These options start off disabled. The app checks linked tracks on activation and when selections or library contents change. Automatic requests exclude cellular, expensive and constrained connections. Keep the app open to finish transfers. Website likes are separate. Links are stored privately in the app, and expired links need to be replaced.

## Run on your phone

1. Install full Xcode with iOS support on the Mac. Open U_player.xcodeproj.
2. Select the U_player target under Signing & Capabilities. Enable automatic signing and select your Apple ID's Personal Team. If the identifier is taken, change it to a unique one.
3. Connect and trust an iPhone running iOS 17 or later. Enable Developer Mode if prompted. Choose the iPhone as the run destination and press Command-R.
4. Search for a song or artist and select a result. A single search pick starts a new queue. Open Up Next to select another track. In Classic, use the menu beside a search result to play it next or append it.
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

Home shows Quick Picks until the first song plays. Home shows recent distinct tracks. Library → Play History keeps the last 500 playback starts on this iPhone, including repeats. Clear removes the history without deleting playlists. Older entries from before the update have no timestamp. Starter mixes and stations open YouTube searches. Your Essentials uses listening history and playlists once available.

Native playback publishes artwork, queue position, title, artist and timeline to iOS Now Playing. Start a track, wait for Native audio, then swipe Home. On a compatible iPhone, touch and hold the Dynamic Island for playback controls. Web playback and the visibility of system controls depend on iOS.


Swipe down on Now Playing to minimize without stopping audio. Horizontal gestures still control seeking. In Up Next, Autoplay suggestions is enabled by default. Queued songs play first. At the end, U_player chooses an unqueued track from related results, the local library, recent songs, or cached searches. Artist matches, favorites and title similarity raise the ranking. Recent plays lower it. The queue stops if there are no candidates. Opening the next stream requires a network connection and may require unlocking if iOS suspends WebKit.

## Playlist navigation and recommendations

Tap anywhere on a playlist row in Library, or its card on Home, to browse its tracks. Choose a song or Play all to start playback. Playlists keep their chosen order. With Autoplay enabled, selecting an individual search result starts a mix around that song. Turning Autoplay off retains search-result order.

Recommended for You ranks related songs and local candidates by artist, title, shared playlists, favorites and listening history. The app learns from quick skips, sustained listening and tracks frequently enjoyed in sequence. It reduces repeats and mixes in other artists. These preferences stay on the device and are removed with Play History.

## Discovery

Tap **Play Discovery** on Home or Radio. The refresh button rotates the current picks and runs new YouTube searches. Tap the menu on a track for **Not for me**, **Don’t recommend this artist**, or to use that track as a radio seed. The radio options menu can reset feedback. Use Up Next to stop automatic recommendations.

U_player remembers played video IDs and normalized artist/title pairs locally, including prior history available at the time of this update. It cannot know your entire listening history outside the app. Clear Play History also clears the heard-track filter. The mix targets 60% similar discoveries, 25% familiar artists, and 15% exploration when enough candidates exist. Recommendations and the weekly list are generated locally from YouTube results, related tracks, search cache, and saved songs. Discovery sends artist-based queries to YouTube. When there is no listening history it starts with general music searches. Discover Weekly collects up to 30 unique picks per ISO week. The app displays New Releases and Hidden Gems when it can read upload age and view counts. Upload age is a proxy for release date. These sections may be absent on some searches. WebKit suspension can prevent the next track from loading while locked.

In Music + videos mode, Up Next requests a public YouTube Mix using the current video ID. It prefers unheard tracks in YouTube order, then watch-page suggestions and local picks. It does not import a signed-in YouTube Music queue. Run `sh Tests/discovery.sh` to check ranking and filtering.
