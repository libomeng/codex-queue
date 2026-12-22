# Codex Queue

English · [简体中文](README.zh-CN.md)

Queue several Codex tasks on your Mac. Codex Queue runs one task at a time, waits when usage limits are reached, and resumes when capacity returns. You can reorder tasks, set prerequisites, attach files, or continue an existing conversation.

This independent third-party app is unaffiliated with OpenAI. The interface follows your macOS language preference and supports English and Simplified Chinese.

**[Download the latest release](https://github.com/libomeng/codex-queue/releases/latest)** · Apple silicon, macOS 14+

Under Assets, download the file ending in `-arm64.zip`. Quit any running copy, unzip and drag Codex Queue.app into Applications. Install Codex CLI and sign in. The app is ad hoc signed and not notarized. macOS may block launch. To verify the archive, download `SHA256SUMS.txt` alongside it and run `shasum -a 256 -c SHA256SUMS.txt` in that directory.

![Task queue with an active task and a blocked prerequisite](docs/images/queue-en.png)

[New task](docs/images/new-task-en.png) · [Waiting for quota](docs/images/limits-en.png)

<details>
<summary>Watch the 17.5-second demo with simulated tasks and usage</summary>

![Compose, queue, wait for usage to reset, resume and check history](docs/images/demo-en.gif)

</details>

## Build and run

Use an Apple silicon Mac running macOS 14 or later. Install Xcode or the Swift command line tools and Python 3 for tests. There are no third-party Swift dependencies.

1. [Install Codex CLI](https://developers.openai.com/codex/cli/) and run `codex login` with a ChatGPT account. Scheduling requires both five-hour and weekly usage windows and explicit permission for ordinary usage. API key sign-in alone is unsupported.
2. Quit any running copy of Codex Queue. From the source directory, run the commands below. Tests use a temporary SQLite database and a mock server without sending model requests.

```sh
./test.sh
./build.sh
open "Codex Queue.app"
```

The build script generates an ad hoc signed, unnotarized app in the project directory. You can pass a different output path to `./build.sh`.

## Check your environment

Read the safety notice on first launch or upgrade. You can quit before the CLI starts. Continuing allows any unpaused queue to resume. The app then checks the CLI version, App Server connection, account and usage limits. Open the sidebar gear menu → **Codex CLI setup** to repeat the check. Tested with CLI 0.177.3. Compatibility depends on actual responses, so other versions may work.

Automatic discovery checks `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, absolute directories in the app’s PATH, then `/Applications/Codex.app/Contents/Resources/codex`. Use **Choose CLI file** to select a trusted executable. It runs immediately and the app remembers your choice. Use **Use automatic discovery** to reset it. Wait for active tasks to finish before switching.

- If signed out, run `codex login` using the selected executable and click **Check again**. A successful check can start queued work unless scheduling is paused.
- If usage is exhausted or restricted, leave the app running. It checks again automatically.
- If account or usage data is missing, check connectivity, account support and CLI compatibility. Scheduling waits until all required fields are available.

## Run a task

Open **New task**, enter a prompt and press Return. Shift-Return inserts a newline. Pause first to prepare a batch. By default each task gets its own folder under `~/Documents/Codex/YYYY-MM-DD/`. Click **No project** to select an existing project. Removing a task leaves its files intact.

Prerequisites control order only. Choose **Resume conversation** to reuse conversation context and its original directory. Avoid editing that conversation in another client at the same time. Keep attached files in place. Images are submitted as local images and other files are referenced by path.

Closing the window leaves the app in the menu bar. Scheduling stops during sleep or while the app is quit. Temporary errors retry at five-minute intervals up to three times. If the result is uncertain, **Needs review** blocks scheduling. Check the conversation, logs and changed files before marking it complete or retrying. Retrying resends the full prompt.

## Permissions and data

Tasks use `workspace-write` with approval policy `never`. They can change project files. Use trusted folders and prompts. Interactive requests cannot be approved automatically. Stopping a task does not undo its actions.

Your configured Codex service processes tasks using your account. Prompts, attachment paths, replies and logs are stored locally in `~/Library/Application Support/Codex Queue/queue.sqlite` without application-level encryption. Quit before backing up. Deleting local entries leaves Codex conversations intact. Keep credentials out of prompts and redact logs before sharing.

## Automated checks

[GitHub Actions](.github/workflows/test.yml) runs the tests in both languages and builds the app on macOS for pushes and pull requests. No Codex credentials or signing certificates are required.

Pushes to `main` provide a preview under the corresponding [Actions run](https://github.com/libomeng/codex-queue/actions) for 30 days. To publish, update the version and build number in Info.plist, merge to main, then push a matching `vMAJOR.MINOR.PATCH` tag. Successful checks publish the ZIP and SHA-256 file to Releases.

## License

[MIT](LICENSE) covers this project. Codex CLI and service access are obtained separately.
