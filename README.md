<p align="center">
  <img src="docs/icon.png" width="160" alt="Vision app icon: a blue camera lens that looks like an eye">
</p>

# Vision

Watch the cameras of a Dahua recorder from your Mac, in a window or from the menu bar.

- **All cameras at a glance.** Click one to see it in full quality, click again to go back.
- **Menu bar mode** (Settings) hides the Dock icon and shows the cameras in a panel next to the clock.
- **Only streams when you look.** Closing the panel, or hiding or covering the window, disconnects after a few seconds.
- **Nothing to install.** Streams are decoded by macOS, H.264 and H.265. There is no sound.

## Install

You need macOS 15 or later and Xcode.

```sh
make install
```

Open Vision, enter the recorder's address, username and password, and press Connect. macOS asks once for
access to the local network. The password is stored in Keychain; after an update built from changed code, macOS may
ask you to let Vision read it again. A recorder user that can only watch live
video is enough. After a refused login Vision doesn't retry, because recorders lock accounts.

**Keyboard:** 1 to 9 opens a camera, ← and → go to the previous or next one, Escape goes back, ⌘, opens Settings.

## Build and test

```sh
make app      # builds Vision.app
make run      # builds and opens it
swift test    # needs Xcode selected, or DEVELOPER_DIR set to it
```

To also test against a real recorder, set `VISION_HOST`, `VISION_USER` and `VISION_PASSWORD`. One of these tests
tries a wrong password once.

## The same streams in VLC

```sh
/Applications/VLC.app/Contents/MacOS/VLC "rtsp://USER@192.168.1.100:554/cam/realmonitor?channel=1&subtype=0"
```

`channel` is the camera number. `subtype` is 0 for full quality and 1 for low. VLC asks for the password.
