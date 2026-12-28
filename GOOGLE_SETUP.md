# Connect YouTube to U_player

Use the Google account that owns your YouTube playlists. Read-only sync is the default. Two-way sync lets you approve individual song additions and removals.

## Version 2.0

A distributor can set the public iOS OAuth client ID using GIDClientID in the built Info.plist and project.yml. The client must match the installed bundle ID. No shared ID ships in this build. A distribution project needs a suitable audience, the correct permissions, and any required verification. Never embed a client secret.

Choose an optional account label before connecting. **Add account** creates a separate Keychain entry. Tap a saved account to switch and refresh. Only the active account syncs. Signing out removes its credentials. All imported data stays in the shared local library.

**Manage playlist sync** lets you pause an imported playlist. With two-way permission, create a private playlist from a local list, refresh and approve its song additions. Rename or reorder locally, then confirm publishing the changes. Reordering requires matching membership, no duplicates, and a fresh remote order. A remote playlist must allow manual ordering. Review the current online state after any failed operation. Only reads retry automatically.

**Import liked music on refresh** imports YouTube likes in the Music category. This list can differ from YouTube Music’s Liked Music. Tapping the local heart never rates a video online.

## One-time setup

1. Open [Personal mode onboarding](https://console.cloud.google.com/auth/overview/personal). Create or choose a personal project. Google limits this project to its creator. See [Google Auth Platform setup](https://support.google.com/cloud/answer/15544987).
2. Choose **iOS** and name the client **U_player**. Enter the bundle ID `com.jawedhakimi.UPlayerResearch`. If asked for the Apple Team ID use `3JYMB83B59`. Leave App Store ID blank for this personal build.
3. Save the client and copy the public client ID ending in `.apps.googleusercontent.com`. It is also available under [Clients](https://console.cloud.google.com/auth/clients). Use the same project throughout.
4. Open [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) and enable it. Under Data Access use `https://www.googleapis.com/auth/youtube.readonly` for import or `https://www.googleapis.com/auth/youtube.force-ssl` for two-way sync.
5. On the iPhone, tap the account icon in the top right. In Classic, tap **Sync**. Open **How to get a Google client ID and sync** for the step-by-step guide. Choose the sync mode before signing in. Paste the client ID. Tap **Sign in with Google** and approve the selected YouTube permission in the system browser. The refresh credential stays in the iPhone Keychain. No API key, password or client secret goes into U_player.
6. Open **Library → Playlists**. Compare one imported list with YouTube. Add one song in U_player and another on YouTube. Tap **Library → YouTube sync → Sync now** and confirm both appear on the iPhone and only the YouTube addition appears online.

Already started an External project? Use [Audience](https://console.cloud.google.com/auth/audience) to add your account under Test users, [Data Access](https://console.cloud.google.com/auth/scopes) to add the read-only scope, and [Clients](https://console.cloud.google.com/auth/clients) to create the iOS client. [Google testing rules](https://support.google.com/cloud/answer/15549945) expire this authorization after seven days. Switching to Personal mode requires a new project.

## What sync does

- Import uses [playlists.list](https://developers.google.com/youtube/v3/docs/playlists/list) with mine=true and [playlistItems.list](https://developers.google.com/youtube/v3/docs/playlistItems/list). It imports owned playlists, not every saved playlist, Watch Later or listening history. Unavailable entries are skipped and duplicate video IDs collapse to one track.
- Sync runs on connection and when the app becomes active after a day. Sync now forces a refresh. All pages are fetched before updating the local lists. Keep the app open during the first import.
- A local playlist of the same name stays separate. Remote-only tracks removed from YouTube disappear on refresh. Local additions, hidden tracks, renamed lists and custom ordering are preserved. Entire lists missing from YouTube remain local. Deleting a linked list locally does not remove it online, and the next sync can restore it.
- Use the plus menu beside a song to copy it to another local list. Search and Now Playing also offer Add to playlist.
- Sign out removes the app login. To revoke account access use [Google connections](https://myaccount.google.com/connections). Local copies remain until deleted.

## Send edits to YouTube

If already signed in read-only, sign out, turn on **Two-way playlist sync**, and reconnect. This requests broader YouTube management permission. Test with a private playlist first. After adding or removing a song in an imported playlist, tap **Sync now**. Under **Review local edits**, tap an edit and confirm or cancel it. A removal deletes every matching entry shown in the confirmation. Prior local edits can also appear. Daily refresh only reads. No audio files are uploaded. Whole-playlist deletions and local likes are never published. Renaming and reordering require separate confirmation.

If a write is interrupted, refresh before retrying. YouTube may have applied some edits. For duplicate entries, U Player stores one song locally but checks the individual YouTube playlist item IDs before removing them.

## Export a local playlist

Open **Library → Playlists → a playlist → Export CSV** and save it in Files. Export each playlist separately. The UTF-8 file lists title, artist, YouTube video ID and YouTube Music URL in playback order. No audio or credentials are included.

[YouTube Music transfer guidance](https://support.google.com/youtubemusic/answer/14729358) lists third-party tools. In Soundiiz, select **Playlists → Import Playlist → From File**, choose the CSV, review matches, and select YouTube Music as the destination. [Soundiiz CSV fields](https://support.soundiiz.com/hc/en-us/articles/360010006793-What-is-the-CSV-format-to-import-playlists-and-favorites) include title and artist. Matching can differ, especially for live recordings and remixes. The extra IDs and URLs let you check versions. The transfer service needs separate permission to create playlists. U_player does not upload the file.

## Troubleshooting

If Google says the client is invalid, check the selected project, iOS client type and bundle ID. If the API is disabled, enable it for that same project and retry. If access expires, sign in again. A successful connection with no lists may indicate a different channel or playlists saved from another account.
