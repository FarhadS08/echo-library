<p align="center">
  <img src="docs/pictures/icon.png" width="112" alt="">
</p>

<h1 align="center">Echo Library</h1>

<p align="center">
  A Mac app for the music on a FiiO / Snowsky Echo that runs <a href="https://podium-echo.online">Podium</a>.<br>
  Tidy up your songs on the big screen, then update the card with one button.
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download for Mac</b></a> &nbsp;|&nbsp;
  <a href="#getting-started">Getting started</a> &nbsp;|&nbsp;
  <a href="#is-my-music-safe">Is my music safe?</a> &nbsp;|&nbsp;
  <a href="docs/development.md">Build it yourself</a>
</p>

![Cover Flow with the songs of an album below it](docs/pictures/cover-flow.png)

## What you can do

| | |
| --- | --- |
| **Look around** | Browse by folder, artist, album or song, flip through covers, search, and play. |
| **Fix the details** | Change title, artist, album, year and cover, for one song or for many at once. |
| **Tidy up** | Move songs to other folders, delete them, put them back, undo. |
| **Turn videos into songs** | The Echo plays only sound. Put a video into your music folder, press **Make song**, and its sound becomes the next part of the album next to it. |
| **Update the card** | See what will change first. Only the differences are copied, and every copy is checked. |
| **Listen from the card** | Plug in the Echo and play what is on its card, also when your music folder isn't connected. |
| **Set up the Echo** | Add or remove themes, start-up screens, equalizer curves and menus. |

It works with the music folder you already have. Nothing has to be imported or sorted first.

## Getting started

**You need** a Mac with macOS 14 or newer (Apple or Intel chip) and an Echo with Podium. The app was made for Podium 4.6.7.

1. **Download** the app from [Releases](../../releases/latest), unzip it, and drag it into your Applications folder.
2. **Open it.** The first time, macOS says that it can't check the app, because it isn't registered with Apple. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once.
3. **Choose your music folder.** It can be anywhere, also on an external drive.
4. **Connect the Echo** with the cable and choose **Drive** on its screen, or put the card into your Mac.
5. **Press Update card**, read the list, and confirm. When it is done, press **Eject** and unplug.
6. **On the Echo**, open **Settings > Rescan Library**, so that it finds the changes.

A brand-new card has to be in the Echo once before the app recognizes it.

**Only want to listen?** Connect the Echo, choose **Drive** on its screen, and press **Listen from the card**. The Echo charges while it plays through your Mac, and you don't need a music folder for it. Press **Eject** before you unplug.

## Screenshots

**Edit one song or a whole album.** The sound itself is never touched.

![The list of songs with the editor open](docs/pictures/edit-songs.png)

**See what an update will do before it does it.**

![The list of changes before the card is updated](docs/pictures/update-card.png)

**Manage the Echo's own drive** without clicking through its small screen.

![The Echo page with card, drive, themes and other files](docs/pictures/manage-echo.png)

**Pick a theme.** There are 102: the ones built into Podium and those from its public gallery. The app can put them on the Echo too.

![The gallery of themes](docs/pictures/themes.png)

<sub>The artists, albums and covers in these pictures are invented.</sub>

## Is my music safe?

- **Your folder on the Mac is the original.** The card is a copy. Nothing that happens on the card can change your folder, except that favorites from the Echo are taken over.
- **Deleted songs are kept.** They wait under **Removed** until you move them to the Trash yourself.
- **The sound stays the same, byte for byte.** An edit only rewrites the description inside the file, and the result is read back before it replaces the old file.
- **Interruptions are fine.** If the power goes or the card is pulled out, every song is still whole, and the next start or update finishes the job.
- **Other files on the card stay.** The app lists them, and removes them only if you say so.
- **Listening only reads.** While you play songs from the card, nothing on it is changed, and nothing that could change it is offered.
- **It stays inside your folders.** A music folder or a card that somebody else prepared can't make the app change other files on your Mac: notes that point elsewhere are ignored, and links are never written through.
- **It never goes online.** No account, no tracking, no updates behind your back.

The full rules, including the limits, are in [How it treats your files](docs/files.md).

## Which files work?

| | Show, play on the Echo, copy | Change details |
| --- | :---: | :---: |
| MP3, FLAC, M4A, M4B | yes | yes |
| WAV, OGG, Opus, WMA, APE, DSF, DFF | yes | no |

MP4, M4V and MOV videos are listed under **Videos**, where you can make songs from them.

## Questions

**The Echo doesn't show my new songs.** Open **Settings > Rescan Library** on the Echo. If that doesn't help, restart it with the card in.

**The first update takes long.** On an empty card everything has to be copied. Songs that are on the card already are recognized by their sound and not copied again, and later updates only copy what changed.

**Reading the card takes long.** The first time, the app has to open every song on the card, and over the Echo's cable that can take a minute or two. It remembers what it read, so the next time only new and changed songs are opened. A card reader is faster than the cable.

**I found a problem.** Please [open an issue](../../issues) and say what you did, what happened, and which versions of macOS and Podium you have.

## For developers

Written in Swift and SwiftUI, with no dependencies. `./build.sh` builds the app, `swift test` runs about 400 tests, including power cuts and full disks at every step of a change. See [Development](docs/development.md).

## Credits and license

The code is under the [MIT License](LICENSE). The themes are by Podium and by the people who shared them in its public gallery. The font is [Inter](https://rsms.me/inter/) by Rasmus Andersson, under the [SIL Open Font License](Resources/Fonts/Inter-LICENSE.txt).

This is an independent project. It is not made or endorsed by FiiO, Snowsky or Podium.
