<img src="docs/icon.png" alt="Prompt Cam icon" width="112">

# Prompt Cam: free Mac teleprompter app

A free, tiny Mac teleprompter app that puts your script right under the camera and records video.

![Prompt Cam recording view: a scrolling script over the camera preview, with a custom video background](docs/app.jpg)

**Need help? Message me on Instagram: [@rishmakes](https://www.instagram.com/rishmakes/).** It is where I reply fastest.

[Watch the video](https://www.instagram.com/p/DgRgRmgsv6v/) · [rishmakes.com](https://rishmakes.com)

## Features

<img src="docs/settings.png" alt="Settings panel: script, teleprompter, camera and background options" width="260" align="right">

- **Custom backgrounds, including video.** Put your own photo or a looping video (muted) behind you. Keep up to nine ready to switch.
- **Teleprompter** over your camera preview. Change the text size, speed, width, panel height and darkness.
- **One button recording.** Press Record or Space: a countdown, then recording and scrolling start together.
- **Snap your empty room** and use it as the background.
- **Background blur**, and an option to flip only yourself while the background stays.
- **9:16 guide** so you stay in frame for Reels and Shorts.
- **Mirrored text** for teleprompter glass.
- Choose your camera, microphone, quality (720p, 1080p, 4K) and save folder.

Takes are saved as `take-001.mov`, `take-002.mov` and so on, in `Movies/Prompt Cam` unless you choose another folder.

<br clear="right">

## Download

You need a Mac with Apple silicon (M1 or newer) on macOS 14 or later.

1. Download the zip from the [latest release](https://github.com/rishmakes/promptcam/releases/latest) and unzip it.
2. Drag **Prompt Cam** into your Applications folder.
3. Open it. macOS will block it the first time, because the app is not yet signed with a paid Apple developer certificate.
4. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
5. Allow camera and microphone access.

## Build it yourself

You need Swift 6.2 or newer (Xcode 26 or its Command Line Tools).

```sh
git clone https://github.com/rishmakes/promptcam.git
cd promptcam
./build.sh
```

This installs the app to `~/Applications/Prompt Cam.app`, replacing any copy already there.

## Help and contact

Questions, bugs, ideas, or just want to connect? Message [@rishmakes on Instagram](https://www.instagram.com/rishmakes/). You can also open an issue here, but Instagram is faster.

I use Prompt Cam myself and maintain it in my spare time. I am sometimes open to small feature requests and bug fixes, so do ask, but I can't promise when.

## License

[MIT](LICENSE) © 2026 Sourish Mazumdar
