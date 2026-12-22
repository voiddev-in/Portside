# Portside

**Start a project, follow its logs and find what’s using a port.** Portside is a native macOS app for managing local development servers from a window or the menu bar.

[Website](https://portside.voiddev.in) · [Download for Mac](https://github.com/voiddev-in/Portside/releases/download/v1.1.1/Portside-1.1.1-universal.dmg?download=1) · [Homebrew](#homebrew) · [Build and run](#build-and-run) · [First project](#first-project) · [Ports and processes](#ports-and-processes) · [Startup](#startup) · [Permissions](#permissions) · [Contributing](#contributing)

![Portside showing services grouped under two projects, each with CPU, memory, status, port and an individual start or stop button](Docs/services.png)

## Install on macOS 14 or later

[Download Portside 1.1.1](https://github.com/voiddev-in/Portside/releases/download/v1.1.1/Portside-1.1.1-universal.dmg?download=1) for Apple silicon or Intel. Open the disk image, drag Portside to Applications and eject the volume. The [release](https://github.com/voiddev-in/Portside/releases/tag/v1.1.1) includes a SHA-256 checksum.

The downloadable app uses an ad hoc signature and has no Apple notarization. macOS may block it on first launch. Read [Apple’s guidance](https://support.apple.com/en-us/102445) or build it yourself.

### Homebrew

Review [the cask](Casks/portside.rb) before trusting it. The commands below use the project’s own tap and install the same universal DMG. Skip the trust command if your older Homebrew version does not provide it.

```sh
brew tap voiddev-in/portside https://github.com/voiddev-in/Portside.git
brew trust --cask voiddev-in/portside/portside
brew install --cask voiddev-in/portside/portside
```

If you previously installed a copy by hand, quit it when convenient and move that copy out of Applications before installing with Homebrew. Service profiles live outside the app bundle.

## Build and run

Requires macOS 14 or later and a recent Xcode or Command Line Tools installation. The app uses SwiftUI, AppKit, ServiceManagement and Darwin. No third-party Swift packages are required.

```sh
git clone https://github.com/voiddev-in/Portside.git
cd Portside
./build.sh
open .build/Portside.app
```

The build creates a locally signed app for your Mac’s CPU. To keep it, copy **Portside.app** from the hidden `.build` directory to Applications. Use `open .build` to show that folder in Finder.

## First project

1. Click **Add service** or press **⌘N**. Enter a service name and a project name. Services with the same project name appear together.
2. Choose the working folder and enter a trusted foreground command. To try a local static server with Python 3, choose a folder containing only files you intend to serve and enter `python3 -m http.server 9000 --bind 127.0.0.1`.
3. Set the port to **9000**, save and click **Start**. Click the port to open the server in your browser. The port field tells Portside which listener to watch. Your command must use that port.
4. Add another service under the same project. Select the project in the sidebar and use **Start project** or **Stop project** to control its services together.

### Restart a server

Click the circular arrow next to **Stop**, or choose **Restart server** in a project and pick one service. Portside stops that service, waits for the port to clear, then runs the saved command in its working folder. Recent logs stay visible across the restart. **Cancel** during shutdown keeps the service stopped. For a matching external server, Portside asks before taking over.

### Follow a project’s logs

![Dark mode project view with three running services and a timestamped, color-coded log stream](Docs/project.png)

**Project logs** combines output from the project’s services. Pick a source, filter by text, pause following, expand the view or copy the filtered lines. Select a service to inspect its own logs, folder, command and processes.

Drag the divider above the lower panel up or down to resize it. In expanded mode, drag down to bring the services back. Double-click the divider to reset its height. Portside remembers separate heights for the service inspector and project logs.

Drag across lines to select log text, then press **⌘C** or click **Copy**. With no selection, **Copy** takes the entire filtered output. Press **⌘A** in the log to select everything. While text is selected, Portside holds the view still and keeps collecting output. Click in the log to clear the selection and see new lines.

Portside captures output from commands it launches. For a matching external server, **Restart here** interrupts the existing server and relaunches the saved command once the port is free. Earlier output stays in the original terminal.

## Ports and processes

| Listening ports | Running processes |
| --- | --- |
| [![TCP listeners with port numbers, addresses, processes and actions](Docs/ports.png)](Docs/ports.png) | [![Processes sorted by memory with CPU, PID, parent and project details](Docs/activity.png)](Docs/activity.png) |
| Find a port’s owner, copy its URL or save a supported development server as a service. | Sort by memory or CPU, filter for development processes or apps, and trace a Node helper back to its parent. |

**Stop takes effect immediately.** A managed service receives SIGTERM as a process group, including its launch wrappers. Stop project also targets matching external servers in the project. Portside rechecks external process identities before sending termination requests. It refuses ambiguous targets, including listeners shared across ports. **Stop service** in the process list stops the entire matching service, including the displayed child. **Quit** requests a normal quit from an eligible app. A lock explains why a process is read-only.

CPU is measured per core. Memory is an estimate that includes compressed pages when available. Portside samples every four seconds. macOS limits which processes and TCP listeners are visible. Portside checks the requested port again before launch.

## Startup

![Startup controls for running a Homebrew service once, changing login startup or opening Login Items](Docs/startup.png)

Saved projects start on demand. Opening Portside does not launch them.

| Action | Effect |
| --- | --- |
| **Run once** | Start a supported manual Homebrew service for this session. |
| **Start now and at login** | Start the service now and register it for future logins. |
| **Stop** | Stop the current service while preserving its login preference. |
| **Stop and set manual** | Stop the service and disable its login startup. |

Discovery covers supported user-level Homebrew services and selected direct Node-family LaunchAgents in the current account. A disabled LaunchAgent can be replaced by a saved foreground command for on-demand use. App-managed helpers may restart with their parent app. Check **Processes** for the parent and open **Startup → Open Login Items** to review it.

## Permissions

<img align="right" src="Docs/guide.png" width="258" alt="Floating Files and Folders guide with numbered steps and a highlighted current step">

Open **Permission guide** from the sidebar or service editor. A movable panel stays above System Settings. Select a step or use **Next** to advance. The guide is manual and leaves all permission choices to you.

- **Files & folders** helps with project directories restricted by macOS. Start with the folder picker and allow only a folder you intend to use.
- **Login items** helps identify apps that start background helpers when you log in.

Portside does not require Screen Recording, Accessibility, Full Disk Access or an administrator password for its normal operation.

### Local data

Profiles are stored in `~/Library/Application Support/Portside/services.json`. Commands are plain text and run as your user with `/bin/zsh -f -c`. Use trusted commands, explicit environment activation where needed and your project’s own secret management. Interactive shell aliases are unavailable.

Recent service output and a bounded combined log are kept in memory. Review logs before sharing them. Closing the window keeps the menu bar app running. Quitting with managed services prompts before stopping them.

<br clear="right">

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 | All services / Listening ports |
| ⌘3 / ⌘4 | Processes / Startup |
| ⌘N / ⌘F / ⌘R | Add service / Search / Refresh |
| ⌘W / ⌘Q | Close window / Quit Portside |

## Contributing

Run `./test.sh` before submitting a change. The checks use temporary loopback servers and Python 3. They exercise process identity, port matching, project isolation, log capture, launch cancellation and shutdown. Startup tests use synthetic input.

All images above use fictional services and logs. Run `./scripts/screenshots.sh` in a macOS graphical session to render the app’s views with the sample data in [Tools/Screenshots.swift](Tools/Screenshots.swift). The renderer does not capture your desktop.

## Packaging and website

Run `./scripts/dmg.sh` on macOS with Xcode 26 or newer to build the two architectures, create a disk image, verify it and generate a checksum in `.build/release`. The release workflow checks the version against the Git tag and runs the tests before publishing.

The website lives in [site](site/). Run `./scripts/site.sh` and serve `.build/site` locally to preview it. The `gh-pages` branch contains the published static files. When updating the release, use the published DMG’s SHA-256 in [the Homebrew cask](Casks/portside.rb) and update the download links in the site and README.

## License

[MIT](LICENSE)
