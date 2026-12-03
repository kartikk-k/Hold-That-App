# Hold That App

Hold That App is a macOS menu bar utility that freezes an app in place and lets you resume it with its windows and in-memory state intact. Requires macOS 14 or later.

## Use

Click the pause icon in the menu bar, search for an app, and click its pause button. Its visible standard windows dim by 50%. Switch to **Paused** and click the play icon to continue, or choose **Resume All** from the options menu. Paused apps stay paused when you quit the utility. Reopen it to resume them.

The percentage next to an app includes its child processes, with 100% representing one CPU core. The percentage in the header shows usage across the whole Mac. Enable **Start at login** in the footer to keep the utility handy.

## What pausing does

Hold That App sends `SIGSTOP` to the app and its current child processes, then `SIGCONT` to resume them. Stopped processes stop consuming CPU time and retain their allocated memory. Any RAM savings depend on macOS compressing or swapping inactive pages under memory pressure.

## Build

Open `AppPauser.xcodeproj` in Xcode and run the **AppPauser** scheme. To build an installable Release copy from the repository root:

```sh
xcodebuild -project AppPauser.xcodeproj -scheme AppPauser -configuration Release -derivedDataPath .derived build
open .derived/Build/Products/Release
```

Drag `Hold That App.app` from that folder into Applications and open it. The Xcode project is included. If you edit `project.yml`, regenerate it with `xcodegen generate`.

The app intentionally runs outside the App Sandbox because macOS does not allow
a sandboxed app to signal arbitrary user-owned processes.
