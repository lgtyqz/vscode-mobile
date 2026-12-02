# Mobile Workspace

Mobile Workspace embeds the Code - OSS web workbench in an iPhone app for iOS 16.0 and later. The editor, project files, local Git operations, and terminal run on the phone. Codex uses the OpenAI Responses API with an eligible ChatGPT plan or a personal API project key.

## Build and install over USB

Use a Mac with Xcode 16 or later, Node.js 20.18+ or 22+, npm, Python 3, and CMake. The deploy script uses the USB tools from `libimobiledevice` and uses `ios-deploy` for iOS 16. Select an Xcode version that supports your phone’s iOS release.

```bash
brew install cmake libimobiledevice ios-deploy
./scripts/bootstrap.sh
```

Bootstrap builds the pinned Code - OSS web assets and static libgit2 libraries in `.build/`. The initial build needs internet access. The app uses the bundled assets at runtime and can edit and commit offline. Rerun `./scripts/build-workbench.sh` after changing the workbench sources.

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
- Use **Files** or **Search** to open a file, then tap the save icon when finished. **Git** opens the source control panel. **Terminal** opens the on-device prompt. Type `help` for its command list.
- Before the first commit in a repository, set `git config user.name "Your Name"` and `git config user.email "you@example.com"` in the terminal.
- In **Settings → Credentials**, save your Git username and access token once per HTTPS host. The default is `github.com`. Use a host and port such as `git.example.com:8443` for a custom HTTPS endpoint. Previously saved repository credentials work until you set a shared credential for that host.
- In **Settings → Credentials**, tap **Continue with ChatGPT**, sign in with your ChatGPT account, and allow Mobile Workspace to use your plan. Return to Codex and select from the models available to your account. Login and refresh tokens are stored in the iPhone’s Keychain. OpenAI determines whether this installation and account can use the plan. [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source)
- To use a personal OpenAI Platform project key, save it in **Settings → Credentials** and select **API key** under **Codex Billing**. Requests in that mode use your project’s billing and model access. The app uses the billing method you select.
- Codex can read the active project by default. Turn off **Read Workspace Files** in **Tools** to limit file access to attachments. Choose a reasoning effort from **Light** through **Extra High** in the Codex panel. Codex asks before applying a proposed edit or running a terminal command. Enable **Web Search** from the same menu to get linked sources.
- Add a remote HTTPS MCP server under **Settings → MCP Servers**. Enable it in **Tools** and review each call. ChatGPT plan mode connects from the phone to Streamable HTTP endpoints. API-key mode uses hosted MCP, which also supports older HTTP/SSE endpoints.
- **Usage** shows token totals for the selected billing method. API-key mode includes estimated cost at Standard rates. ChatGPT plan mode links to **Manage usage** for the account’s actual plan and app limits.

## Verification

Run the shared scheme’s tests on an iPhone simulator from Xcode. To run from Terminal, substitute the name and OS of an installed simulator.

```bash
xcodebuild -project MobileWorkspace.xcodeproj -scheme MobileWorkspace \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.1' test
```

For physical acceptance, use an iOS 16 phone and an iOS 17+ phone to exercise both USB paths. Try creating and editing a project, committing with Airplane Mode enabled, and pulling and pushing against a test HTTPS repository. In Codex, sign in with an eligible ChatGPT account, select a model, send a prompt, and check its token usage. Try both billing methods with an attached file, web search, and a read-only call on the [OpenAI Docs MCP server](https://developers.openai.com/mcp). The test suite uses mocked API responses and does not incur API charges.

The workbench uses [Microsoft Code - OSS 1.96.4](https://github.com/microsoft/vscode/tree/1.96.4) and [libgit2 1.9.7](https://github.com/libgit2/libgit2/releases/tag/v1.9.7). Their notices are included in the app bundle.
