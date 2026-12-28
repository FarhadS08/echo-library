# Development

## Build

You need Xcode. The app was built and tested with Xcode 27.3 (Swift 6.4).

```bash
./build.sh
```

This puts `Echo Library.app` into `~/Applications`. The first start asks for your music folder.

The app is signed for the Mac that built it, so other Macs ask before they open it. To avoid that, sign it with an Apple Developer ID and have it notarized.

## Try it without your own music

Copy a few songs into a practice folder and make two folders that stand for the card and the Echo:

```bash
mkdir -p ~/Practice/Music ~/Practice/CARD/.echo ~/Practice/ECHO/Themes
```

```bash
ECHO_LIBRARY=~/Practice/Music ECHO_DRIVES=~/Practice/CARD:~/Practice/ECHO ~/Applications/Echo\ Library.app/Contents/MacOS/EchoLibrary
```

A practice run makes no sound and has settings of its own.

## Where things are

| Folder | What is in it |
| --- | --- |
| `Sources/EchoLibraryCore/Tags` | Reads and writes the descriptions in MP3, FLAC, M4A and M4B files |
| `Sources/EchoLibraryCore/Files` | Safe writing, moving and reading back |
| `Sources/EchoLibraryCore/Library` | The music folder: songs, changes, undo |
| `Sources/EchoLibraryCore/Echo` | The card, favorites and the Echo's own drive |
| `Sources/EchoLibraryCore/Engine.swift` | The only door between the window and all of this |
| `Sources/EchoLibrary` | The window (SwiftUI, with a native table for the lists) |
| `Resources` | Themes, the Inter font, the icon |

`Engine` does one thing at a time on a queue of its own, so the window never waits.

A change of the library is first written to `change.json`, then carried out step by step. Each step can be repeated without harm. That is why an interrupted change can always be finished.

## Tests

```bash
swift test
```

There are about 340 tests, and they take about twenty minutes. They make small libraries and card images (FAT32 and exFAT) in a temporary folder and remove them afterwards. Among other things they

- cut the power, fill the disk or make it fail at every single step of a change, and check that every song is either completely old or completely new
- pull the card out in the middle of an update
- make hundreds of random changes and compare the card with the library afterwards
- press the buttons of the real window, in memory, so nothing appears on your screen
- go through whole evenings with the app the way a person would, in `Tests/EchoLibraryTests/Journeys`: the first evening, tidying up, one misspelled artist, music on a drive that comes and goes, filling the card, trouble in the middle of an update, and listening from the card away from home

The tests of the window run one after the other, so run `swift test --filter WindowTests` by itself when you only changed a view.

To get a picture of every page and panel:

```bash
mkdir -p /tmp/pictures && ECHO_PICTURES=/tmp/pictures swift test --filter WindowTests
```

Please run this before you commit:

```bash
swift format lint --recursive --configuration .swift-format Sources Tests
```

## Your own rules

A library can have rules of its own: folders that are locked, how files are named, which changes are refused. `LibraryRules` in `Sources/EchoLibraryCore/Library/Song.swift` describes what a rule can do.

To add some, make `Sources/MyRules/MyRules.swift` with this function. The package finds the folder by itself, and git ignores it.

```swift
import EchoLibraryCore

public func myRules(for folder: String) -> LibraryRules? { … }
```

Return nil for every folder that the rules are not meant for.

`build.sh` always checks whether the folder is there. For other commands, Swift remembers what it saw the first time: after adding or removing the folder, use them with `--manifest-cache none`.
