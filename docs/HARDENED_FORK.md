# The hardened fork

This document describes how the hardened fork (`hardened` branch) differs from upstream Yardlet. The README's opening
lists the changes in short. Behavior the fork shares with upstream stays in the owning document. The parts of
[native session storage](NATIVE_SESSION_STORAGE.md) marked "hardened fork" belong to this list too.

## Security defaults

- **Remote linking:** a grant from the Yardlet account server never adds a device on its own. The host never
  redeems one (`RemoteServer.acceptsAccountGrants` is false). A link always waits for the person on the Mac to compare
  the 6-digit number and allow it, as hosts from before grants did, so neither the account server nor whoever holds
  the account can add a device. When this Mac links to another, it asks for no grant
  (`RemoteControlService.requestsAccountGrants` is false). The number both screens show also checks the Mac key that
  the account server handed over.
- **Claude Code Bypass permissions:** `--allow-dangerously-skip-permissions` is passed only to a task launched in
  Bypass permissions (`ClaudeProcessTransport.arguments`). Upstream passes it to every launch, which lets any running
  session be switched into the bypass later. A running process enters the bypass only if it was launched with that
  flag. The CLI is asked nothing. When the person chooses and confirms Bypass permissions for a task launched in
  another mode, Yardlet starts its process again in the bypass, on the same conversation and with no turn
  (`TaskContinuationCoordinator.choosePermissionMode`): at once when idle, otherwise once its turn and background work
  end. Until then the composer shows the choice and says that it waits, and choosing another mode takes it back.
- **Safety checks in the bypass:** even in Bypass permissions, the CLI holds a shell command that removes a top-level
  folder, or one it cannot read well enough to rule that out (such as zsh's `${(f)NAME}`). For the Claude app, which it
  knows by `CLAUDE_CODE_ENTRYPOINT=claude-desktop`, it refuses such a command at once and tells Claude how to go on. Any
  other client gets a `can_use_tool` request, which would leave the task waiting for the person. In the bypass, Yardlet
  refuses it the same way (`ClaudeProtocol.bypassRefusal`): a request with `classifier_approvable` false and no
  `matched_ask_rule`. It never allows one. A command that one of the person's own `ask` rules names still shows its
  card, as in the Claude app.
- **Connectors:** a redirect to another origin (scheme, host or port) goes without the `Authorization` header
  (`CrossOriginRedirectGuard`), so a connector's bearer token reaches only the server it was issued for, whatever
  URLSession would otherwise copy over. GitHub's device sign-in asks for `repo read:org` without `workflow`, so an
  agent using the connector cannot rewrite a repository's GitHub Actions workflows.
- **Browser address suggestions** start off (`BrowserAddressAutocomplete`), so typing in the address field sends
  nothing to Google until the person turns them on.
- **Report a Problem** opens the form with the versions only (`ProblemReport.includesErrorMessage` is false). GitHub
  receives the address as soon as the page opens, before the person submits, and redaction cannot catch every secret
  a message holds. The person pastes what they choose. The redaction stays for any later use.

## No updates

Sparkle, its feed and key, Check for Updates…, Install Update…, staged builds, "Restart to update", the update setting
and the release and staging scripts are removed. Yardlet makes no update request. `YardletRelauncher` is all that is
left of upstream's updater. It reopens Yardlet after Settings › Language's Relaunch. It runs `/bin/sh` in a session of
its own with no inherited descriptors, so ending the app's process group cannot stop it, and it gives up after two
minutes if the app never quits. `RestartResume.Trigger.update` stays only so that records written by upstream builds
still read. To change versions, build from source and replace the app.

The Windows app's own updater (`WindowsUpdater`) is upstream's and unchanged; it and its setting are built only on
Windows. The fork is neither built nor checked there.

## No usage counts

Upstream's anonymous active counts (`ActiveCounter`, sent to `yardlet.app/_p`) and their setting are removed. The app
sends no usage data.

## No conversation archive

Upstream keeps a second, searchable copy of every conversation started or opened in Yardlet in
`conversation-archive.sqlite3`. The fork keeps none (`ConversationArchiveCoordinator.isKept` is false): the app gets no
archive store (`ConversationArchiveCoordinator.savedStore`), and a coordinator without a store takes in nothing, in
memory or on disk. The note that closes a conversation handed to another agent does not point to an archive
(`ContextBundleConfiguration.defaultLocalArchiveSearchNote`). Conversations are read from the agents' own files and
the read cache, as before.

## Claude app sessions by repository

The Claude app lists its Code sessions by Git repository (`gitAnchors[].gitRoot`), not by each session's own folder.
The fork does the same:

- `GitRepositoryRoot` finds the nearest folder at or above a conversation's folder that holds a `.git` entry: a
  folder, or the file that a worktree or submodule has. The home folder and anything above it do not count, so a
  repository there does not take in everything. Only the file system is read. Git is not run.
- An imported conversation in a repository's subfolder (`Acme/COO`) joins the repository's project (`Acme`)
  (`ConversationImportPlacement`). It also joins a shown project above it. A repository that the person hid as a
  project, or a chat's folder, does not take it.
- Once, at launch (`AppModel.mergeSubfolderProjectsIntoRepositoriesOnce`), the tasks of each one-folder project
  inside a repository move into the repository's project. That project is made if there is none, and the emptied
  project is taken out (`ProjectStore`). A project the person hid, or one inside a repository whose project is hidden,
  is left as it is.

## Claude app scheduled runs

A session whose file names a `scheduledTaskId` is a run of a Claude app scheduled task.

- Runs are listed under **Scheduled tasks**, grouped by the project their runs are in (projects by name, schedules by
  latest run). Each schedule gets one row: its name, how many times it ran and when it last ran. A click opens the
  latest run, and the caret lists the earlier runs by date. A run opens beside the list in the schedule detail's place
  (`ScheduledTasksWindowState.openedRunTaskID`), and the list stays open. The detail pane says that the Claude app
  runs these schedules.
- The task list and Home leave runs out. A run that is pinned, working or waiting on the person still shows, and a
  search still finds runs.
- After imports and at launch, `AppModel.groupScheduledRunsFromTheClaudeApp` reads which tasks are runs. It reads the
  app's session files only, ordering a schedule's runs by `createdAt`. It moves any run that an earlier build nested
  under another run of its schedule back to the top level (`ScheduledRunGrouping`, `SessionStore.setScheduledRunParents`).
  A run nested that way showed its schedule's earlier runs as its own agents. A run the person placed
  (`isLineageDetached`), or one nested under a task that is not a run of its schedule, keeps its place. These moves are
  not activity, so tasks keep their order.

## Claude `SendMessage` to an idle Yardlet task

[Native session storage](NATIVE_SESSION_STORAGE.md) describes the pass-on. Details:

- The pass-on (`AppModel+PeerMessageRelay`) follows two CLI refusals: a name that no running session registers
  (`{"success":false,"message":"No agent named '…' is reachable…"}`), and the address of a session whose process has
  ended (`Failed to send to uds:/tmp/cc-socks/<pid>.sock: ENOENT…`).
- A name reaches the task in the sender's project, other than the sender, whose Claude session registers that name
  (`ClaudeLaunchOption.launchSessionName`). An address (`uds:<folder>/<pid>.sock`) reaches the task whose CLI Yardlet
  started as that process (`TaskProcessRegistry.owner(ofProcess:)`). The registry keeps the owners of processes that
  ended lately, so an address that a process left behind still names its task.
- If no process Yardlet knows of has that address, as after Yardlet restarts, the name comes from the sender's own
  conversation. Yardlet reads the end of that file for the latest message from that address
  (`<cross-session-message from="uds:…" from-name="…">`).
- Nothing is sent when no task in the project has that name, when two tasks have it, when the task is in another
  project, or when the sender is in no project. Each call goes once (`SessionToolCenter`, by call ID).
- A `SendMessage` call keeps its target and message through to its result (`HarnessEvent`, `TranscriptBuilder`). The
  stored fields are optional, so older caches still decode.
- A message that Yardlet passes on comes from "Yardlet itself", not a task (`TaskMessage.Relation.yardlet`, sender ID
  `yardlet`). The remote protocol has no kind for it, so it travels as `task` named "Yardlet".

## Reading the Claude app's unread list

`ClaudeAppUnreadList` reads the `epitaxy-unread-v1` entry, described in
[native session storage](NATIVE_SESSION_STORAGE.md). Its key is the origin `_https://claude.ai`,
the bytes `00 01`, and then the key in Latin-1. Chromium stores the value as Latin-1 after a `01` byte, or as UTF-16LE
after a `00` byte. Only IDs that start with `local_` and are at most 128 characters long are taken.

`LevelDBFile` reads just enough of the two LevelDB file kinds to find one key. Every read is bounds-checked, so a file
being written or compacted while it is read yields nothing instead of a crash. Files over 256 MiB are not read. That is
far larger than the app's storage ever grows.

- **Tables** (`*.ldb`) are found through their index. The footer ends with the table magic number
  `57 fb 80 8b 24 75 47 db`. A block's separator is at or after every key in it. Blocks are stored as they are or
  compressed with Snappy's raw format.
- **Logs** (`*.log`) are 32 KiB blocks of records. Each record holds a whole write batch or a piece of one. A record
  cut off at the end, where the app is still writing, is left out.

The write with the highest sequence number wins. A deletion means an empty list.

## Checks

`HardenedForkTests` checks each risky default and each fork behavior above. `HardenedForkRenderingTests` draws
Scheduled tasks with the Claude app's schedules into `.build/hardened-qa`. `QuitConfirmationTests`,
`MenuBarMenuTests`, `MenuBarRenderingTests` and `SidebarShellTests` check that no menu, setting or strip offers an
update.
