# Mobile Workspace

Mobile Workspace embeds the Code - OSS web workbench in an iPhone app for iOS 16.0 and later. The editor, project files, local Git operations, and terminal run on the phone. The Codex tab connects to the bundled Codex App Server in the on-device Linux runtime with an eligible ChatGPT plan or a personal API project key.

## Build and install over USB

Use a Mac with Xcode 16 or later, Node.js 20.18+ or 22+, npm, Python 3, CMake, Meson, and Ninja. The deploy script uses the USB tools from `libimobiledevice` and uses `ios-deploy` for iOS 16. Select an Xcode version that supports your phone’s iOS release.

```bash
brew install cmake meson ninja libimobiledevice ios-deploy
./scripts/bootstrap.sh
```

Bootstrap prepares the pinned Code - OSS workbench, libgit2, ARM64 ios-linuxkit runtime, and Codex CLI in `.build/`. The initial build needs internet access. The app bundles the workbench and Alpine filesystem and can edit, commit, and run installed shell programs offline. Rerun `./scripts/build-workbench.sh` after changing the workbench sources or `./scripts/build-linuxkit.sh` after changing the native terminal bridge.

1. Sign in with your Apple Account in **Xcode → Settings → Accounts**.
2. Connect and unlock the iPhone, then tap **Trust**. Enable **Developer Mode** under **Settings → Privacy & Security** and complete the restart prompt.
3. Confirm the wired UDID with `idevice_id --list` and choose your Apple development team ID and a unique bundle identifier.

```bash
./scripts/deploy-iphone.sh \
  --udid <UDID> \
  --team <TEAM_ID> \
  --bundle-id <BUNDLE_ID>
```

The script checks for the specified iPhone over USB, builds with automatic development signing, and installs and launches the result. It uses `ios-deploy --no-wifi` on iOS 16 and `devicectl` on iOS 17 and later. If Xcode cannot provision the device, open `MobileWorkspace.xcodeproj`, select your team under **Signing & Capabilities**, select the wired iPhone as the run destination, and run the shared **MobileWorkspace** scheme.

## Work with a project

- Open **Projects** to create a folder, import one from Files, or clone an HTTPS Git remote. Imported folders become working copies under **Files → On My iPhone → Mobile Workspace → Workspaces**.
- Use **Files** or **Search** to open a file, then tap the save icon when finished. **Git** opens the source control panel. **Terminal** toggles the integrated Code - OSS terminal for the current project. On iPhone, tap Esc, Tab, Ctrl+C, or the arrow keys below the terminal. Drag across the left and right arrows to move the command cursor several positions.
- In **Git → Working Tree**, tap a file for its Code - OSS diff or tap **View All Changes** for a review with collapsible files. The file list compares saved files with the latest commit and includes untracked files that Git does not ignore. An open diff uses the live editor buffer for the working side. If the repository has no commits, the review starts from an empty tree.
- Open **Extensions** to browse Open VSX, install compatible extensions, and manage installed extensions. Themes, snippets, grammars, and browser-compatible extensions use the Code - OSS web extension host. Desktop extensions that need Node.js or executables require a desktop or remote extension host. Open VSX installations use an internet connection to load their published resources.
- In the editor, tap to place the caret and swipe to scroll. Touch and hold to select a word, or hold and drag to select across lines. Drag either selection handle to adjust the range. The selection menu offers **Copy**, **Paste**, **Undo**, and **Select All**.
- Touch and hold a symbol and tap **Definition**, or use **⌘-click** with a keyboard and pointer. Tap the back arrow or press **Control-minus** to return to the source location. These actions also work in diffs. JavaScript and TypeScript support definitions in the same file and through relative imports. Other languages use definition providers from compatible extensions.
- The terminal starts an on-device Alpine 3.24 shell at `/workspace`, which is the same project directory the editor uses. Run `apk add git nodejs npm python3` to install those tools. Installed packages persist across launches. Closing the shell or switching projects ends its guest processes.
- For a local Vite server, run `npm run dev -- --host 127.0.0.1`, then tap **Preview Local Server** in the top bar and use the port printed by Vite. The preview keeps the workspace in the foreground. When you switch to an external browser, iOS grants a limited amount of background time and may suspend the shell, especially in Low Power Mode. If the app remains in memory, the shell resumes when you return.
- Before the first commit in a repository, install Git in Alpine and set `git config user.name "Your Name"` and `git config user.email "you@example.com"` in the terminal. Git started in the shell uses its own authentication. The app’s Git panel uses the credentials saved in Settings.
- In **Settings → Credentials**, save your Git username and access token once per HTTPS host. For a fine-grained GitHub token, choose **Credential to edit → This repository** and save the token for the displayed push destination. A repository credential takes precedence over the host credential. The default host is `github.com`. Use a host and port such as `git.example.com:8443` for a custom HTTPS endpoint. Previously saved repository credentials work until you set a shared credential for that host.
- In the **Codex** tab, tap **Connect Codex** and complete OpenAI’s device sign-in. Device code login must be enabled in ChatGPT security settings or your workspace. The sign-in also connects the account-wide Usage meter. [Codex authentication](https://learn.chatgpt.com/docs/auth)
- To use a personal OpenAI Platform project key, save it in **Settings → Credentials** and select **API key** under **Codex Billing**. The key stays in Keychain and is passed to each App Server process over its local input pipe.
- Select a model, supported reasoning effort, and service tier where available. The **Tools** menu offers **Plan Mode**, **Web Search**, and detected workspace skills. While a turn runs, use **Steer Codex** to send additional guidance or tap Stop to interrupt it.
- Codex can read the active project by default. Turn off **Read Workspace Files** to limit project file access to attachments and disable shell commands. File edits and shell commands go through the app’s approval UI. Approved commands run in `/workspace` in the same Alpine environment as **Terminal**. For direct CLI commands, run `codex --help` in the Alpine terminal.
- Tap the current chat name to resume or fork a session. Use **Context** for notes and file attachments. The toolbar menu can compact context, review a text snapshot of working-tree changes, and show the turn diff after an edit. Sessions and their transcripts are stored on the device for the current project and credentials.
- Add a Streamable HTTP MCP server under **Settings → MCP Servers**, enable it under **Tools**, and approve its calls in the Codex tab.
- **Usage** displays App Server token counts and refreshes ChatGPT rate-limit percentages and reset times after Codex turns. The API-key view links to project usage and spending on OpenAI Platform.
- In Codex, touch and hold within a prompt, response, or tool output to select and copy part of its text, then paste into **Ask Codex**. **Tool Details** shows the recorded arguments and output. **Select Transcript** in the toolbar menu lets you select across messages.

## Verification

On Apple silicon, **My Mac (Designed for iPhone)** can build the app. To exercise the bundled Code - OSS workbench with emulated iPhone touch input on the Mac, rebuild the workbench and run `node Tests/workbench-touch.cjs` with Chrome installed.

Run the shared scheme’s tests on an iPhone simulator from Xcode. To run from Terminal, substitute the name and OS of an installed simulator.

```bash
xcodebuild -project MobileWorkspace.xcodeproj -scheme MobileWorkspace \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.1' test
```

For physical acceptance, use an iOS 16 phone and an iOS 17+ phone to exercise both USB paths. Try creating and editing a project, committing with Airplane Mode enabled, and pulling and pushing against a test HTTPS repository. In Codex, sign in with an eligible ChatGPT account, select a model, send a prompt, and check its token usage. Try both billing methods with an attached file, web search, and a read-only call on the [OpenAI Docs MCP server](https://developers.openai.com/mcp). The test suite uses mocked API responses and does not incur API charges.

The app bundles [Microsoft Code - OSS 1.96.4](https://github.com/microsoft/vscode/tree/1.96.4), [libgit2 1.9.7](https://github.com/libgit2/libgit2/releases/tag/v1.9.7), [ios-linuxkit 2.5.2](https://github.com/rcarmo/ios-linuxkit/tree/v2.5.2), and [OpenAI Codex CLI 0.173.0](https://github.com/openai/codex/releases/tag/rust-v0.173.0). Their notices are included in the app bundle. The simulator terminal requires an Apple silicon Mac.
