# How it treats your files

**Your folder on the Mac is the original, the card is the copy.** Nothing that is changed on the card flows back, except favorites.

## In the music folder

- Files keep their names. When you change a title or an artist that is part of the file name, that part changes too.
- Only the description inside a file is rewritten. The sound stays the same, byte for byte, and so does everything in the description that the app doesn't show.
- Every changed file is written next to the old one, read back, and only then put in its place.
- The app keeps its notes in one hidden folder, `.echo-library`. Deleted songs wait there under `removed` until you move them to the Trash. If you throw this folder away, you lose the deleted songs, the undo list and your stars, but none of your music.
- If the app or the Mac stops in the middle of a change, the next start finishes it.
- Files that can't be read are listed and never copied.

## On the card

- A card is only recognized when Podium has used it before: it then has a hidden folder `.echo`. Podium's own folder is never touched.
- Songs are matched by their sound, so a card that is full already isn't copied again.
- Files that the app didn't put there stay. They are listed before each update, and you can choose to remove them. The only exception is a file in the place of one of your songs that is a damaged or different copy of the same song. The list shows it as "replaced".
- The first update of a card that is full already compares only parts of each song, to save time. **Compare every byte** on the Echo page checks everything.
- After an update, the Echo needs **Settings > Rescan Library** to find the changes.
- Stars from both sides are merged into `Playlists/Favorite Tracks.m3u`. A star you give while the card is connected is written there at once, without an update. In your own playlists on the card, songs that move get their new place. Nothing else in them changes.
- An update can be stopped at any time. Stopping or unplugging in the middle leaves whole songs, and the next update does the rest.

## Listening from the card

- **Listen from the card** shows and plays the songs that are on the card. It works without a music folder.
- It only reads the songs. No song on the card is written, renamed or deleted, and editing, moving, deleting and card updates are switched off until you go back to your music folder.
- The stars are the ones from the Echo's own list, `Favorite Tracks.m3u`. **☆ Favorite** adds a song to that list or takes it out, and that list is the only file on the card that changes.
- To be quick the next time, the app remembers what it read from each card: one small file per card in `~/Library/Caches/io.github.farhads08.echo-library`, on your Mac. A song is opened again only when its size or date has changed. You can delete that folder at any time. Nothing else is lost.
- The choice of your music folder stays as it was. The card never becomes the music folder.

## Limits

- Playlists and `.cue` files in the music folder are not copied.
- FAT32 cards can't hold files of 4 GB or more.
- Covers are saved as JPEG with at most 500 × 500 pixels.
- WAV, OGG, Opus, WMA, APE, DSF and DFF files are shown, moved and copied, but their details can't be changed.
- The Mac itself can't play OGG, Opus, WMA, APE, DSF and DFF files. The app says so and goes on with the next song. The Echo plays them.
- The older kind of MP3 details (ID3v1) has room for a year only, so a longer date is cut to its year.
