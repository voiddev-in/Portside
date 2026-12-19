# Portside

A native macOS menu bar and desktop app for managing local development servers. See which processes are listening on TCP ports, start and stop saved services, open localhost URLs and inspect CPU, memory and session output.

## Build

Use macOS 14 or newer with a recent Xcode or Command Line Tools installation. The app uses SwiftUI, AppKit and Darwin with no third-party dependencies.

```sh
./build.sh
open .build/Portside.app
```

The script builds for the current CPU and signs the app locally. Copy the app to your Applications folder if you want to keep it. Run `./test.sh` to exercise launch, listener detection and shutdown with a temporary Python 3 loopback server.

## Getting started

Choose **Add service** (⌘N). Enter a name, project, working folder, trusted foreground command and the TCP port it listens on. For example, choose a folder containing only public test files, use `python3 -m http.server 9000 --bind 127.0.0.1` and set the port to 9000. Save and click **Start**.

- **All services** (⌘1) shows saved commands grouped by project. The port is a detection setting. It does not change the command.
- **Listening ports** (⌘2) lists TCP listeners visible to your account. Use the plus button on a recognized development process to save a profile. Enter its start command yourself.
- **Details**, **Logs** and **Processes** show the selected service's configuration, recent output and resource usage. CPU is measured per core. Memory is an estimate that includes compressed pages where available.
- **⌘F** focuses search. **⌘R** refreshes immediately. The app also samples every four seconds.
- Closing the window leaves the app available in the menu bar. Quitting prompts before stopping commands launched from Portside.

## Local data and process control

Settings live in `~/Library/Application Support/Portside/services.json`. The saved commands are plain text. Keep credentials in the service's own protected configuration. Logs are bounded and held in memory for this session. Portside does not upload profiles or read other processes' command lines or environments.

Commands run under `/bin/zsh -f -c` as the current user, with common developer tools added to PATH. Interactive shell aliases are unavailable. Use explicit paths or activate your virtual environment in the command. Only run commands you trust. Use a foreground server that stays attached to the process group.

Portside sends SIGTERM to the process group it creates. For an external development server, it asks for confirmation and rechecks the PID, start time, user and working folder before sending SIGTERM. It leaves system and unrecognized processes read-only. Output from external processes remains in their original terminals. macOS may hide some listeners, so the app also checks for port conflicts before launching a command.

## License

MIT. See [LICENSE](LICENSE).
