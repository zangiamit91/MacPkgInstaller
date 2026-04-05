# Mac Pkg Installer

A native macOS app (Apple Silicon & Intel) that installs multiple **.pkg** and **.mpkg** files (and can handle **.dmg** installers) from a simple GUI with drag-and-drop and “Choose Files” support.

## Features

- **Drag and drop** – Drop one or more `.pkg`, `.mpkg`, or `.dmg` files onto the app window
- **Choose Files** – Use the “Choose Files…” button to pick packages from disk
- **Multiple packages** – Add as many packages as you want and install them in one go
- **Install All** – Runs each selected package with administrator privileges (macOS will prompt for your password)
- **DMG support** – Mounts a `.dmg` and installs any top-level (or one-folder-deep) `.pkg`/`.mpkg` found (skipping obvious uninstallers); otherwise opens the mounted volume
- **Installer apps in DMGs** – If no package is found, the app can auto-open an installer app inside the DMG
- **Auto-eject** – Ejects DMGs after package installs and after installer apps exit (when possible)
- **Cleanup prompt** – Optional prompt to move successfully installed files to the Trash
- **Status** – See which packages are pending, installing, or finished (success/failure)
- **Remove** – Remove individual packages from the list or clear the list (⌘K or **File → Clear List**)

## Requirements

- macOS 14.0 (Sonoma) or later
- **Xcode** 15 or later (full Xcode from the App Store — Command Line Tools alone are not enough to build this app)

## How to build and run

1. Open the project in Xcode:
   ```bash
   open "Mac Pkg app/MacPkgInstaller.xcodeproj"
   ```
2. Select the **Mac Pkg Installer** scheme and your Mac as the run destination.
3. Press **⌘R** to build and run.

To create an app you can keep in Applications:

1. In Xcode, choose **Product → Archive**.
2. In the Organizer, select the archive and click **Distribute App**.
3. Choose **Copy App** and save **Mac Pkg Installer.app** where you want (e.g. Applications).

## How it works

- Packages are installed with the system `installer` command:
  `installer -pkg "/path/to/file.pkg" -target /`
- Administrator privileges are requested via AppleScript so macOS shows the standard password dialog; your password is not stored.
- The app does **not** use the App Sandbox so it can run the installer with elevated rights.

## Usage

1. Launch **Mac Pkg Installer**.
2. Add packages by:
   - Dragging `.pkg`, `.mpkg`, or `.dmg` files onto the left drop zone, or
   - Clicking **Choose Files…** and selecting one or more files.
3. Optionally remove items from the list with **Remove** or **Remove All**.
4. Click **Install All** (or press **⌘↵**).
5. Enter your password when macOS asks for it; each package is installed in order.
6. If enabled, confirm whether to move successful (and opened) installer files to the Trash.
7. Use the Options button in the header to control auto-open and auto-eject behavior.

---

**Note:** Only install packages from sources you trust. This app simply runs the system installer for the files you provide.
