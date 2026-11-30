# SplitOut

Send each Mac app's sound to a different output. Put a call on your headphones and music on the
speakers, and change your mind by dragging a cable.

![SplitOut's patch bay: apps on the left, outputs on the right, joined by cables](docs/patch-bay.png)

SplitOut lives in the menu bar. It needs no audio driver and no restart.

> **This is a beta.** It isn't signed with an Apple developer certificate yet, so macOS makes you
> confirm that you want to open it. See [Install](#install).

## What it does

- **Routes apps.** Drag an app to an output, or click one and then the other. Routes are remembered.
- **Sets volumes.** Every output gets a volume control, including most HDMI and DisplayPort monitors,
  which have none in macOS.
- **Picks the default.** Drag "Everything else" to choose where all other sound goes.
- **Shows what's playing.** Routed apps have a live level meter. Other apps that are playing show a
  speaker.

Prefer a plain menu? Choose **Use Classic Interface** from the gear menu.

## Install

Requires macOS 14.4 or later, on Apple silicon or Intel. The Intel version hasn't been tested on an
Intel Mac yet.

1. Download the zip from [Releases](https://github.com/FellippeHeitor/SplitOut/releases) and open it.
2. Move **SplitOut** to your Applications folder.
3. Open it. macOS says it can't verify the app. Close that message.
4. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to
   SplitOut. On macOS 14 you can instead Control-click the app and choose **Open**.
5. When asked, allow system audio recording.

The SplitOut icon is in the menu bar. If it is hidden behind the notch, open the app again to show it.

### Updating

Quit SplitOut and replace the app. While SplitOut is unsigned, macOS treats each version as a new app
and may ask for permission again. If routing stays stuck on "needs permission", remove SplitOut from
the system audio recording list in **System Settings > Privacy & Security > Screen & System Audio
Recording**, then open it again.

## Privacy

macOS requires the audio recording permission because SplitOut has to pick up an app's sound to play it
elsewhere. Sound is passed straight to the output. Nothing is recorded or saved, and SplitOut makes
no network connections.

## Good to know

- Routed sound is played in stereo.
- Aggregate and multi-output devices can't be used as outputs.
- Level meters only show sound that passes through SplitOut.
- If SplitOut quits, apps go back to their normal output.

## Build it yourself

You only need the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/FellippeHeitor/SplitOut.git
cd SplitOut
./build.sh
open SplitOut.app
```

`SplitOut.app/Contents/MacOS/SplitOut --list` prints the outputs and apps SplitOut can see. Please
include that when [reporting a problem](https://github.com/FellippeHeitor/SplitOut/issues), with
anything you'd rather not share removed.

## License

[MIT](LICENSE)
