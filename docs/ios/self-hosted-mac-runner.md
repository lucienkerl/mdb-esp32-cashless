# iOS Release on your own Mac (temporary)

Fallback for when GitHub's macOS runners don't pick up jobs ("The job was not
acquired by Runner of type hosted even after multiple attempts"). The
iOS job of the `App Release` workflow runs on the Mac only when you dispatch it
with **ios_runner: mac**; the default stays the GitHub runner.

## Safety

- **This repository is public.** A pull request from a fork could add its own
  workflow that targets `self-hosted`. Before the runner goes online, set
  *Settings → Actions → General → Fork pull request workflows from outside
  collaborators* to **Require approval for all external contributors**, and
  never approve a fork run while the runner is online.
- **Separate macOS user (optional).** Running under your own account works;
  for more isolation use a standard (non-admin) user such as `vmflow-ci`. Signing certificates, SSH
  agent, `~/.ssh/known_hosts`, gems and DerivedData then stay out of your
  keychain and home directory.
- **No sudo, no global changes.** On the Mac the workflow selects Xcode 26 with
  `DEVELOPER_DIR` for the job only (no `sudo xcode-select`), and fastlane
  imports the distribution certificate into a throwaway keychain
  (`vmflow-ci-<pid>`) that is never the default and is deleted right after the
  build. The App Store Connect key is written to `RUNNER_TEMP` and wiped at the
  end of the job.
- **Only while needed.** Start it with `./run.sh` in a terminal, stop it with
  Ctrl+C. Don't install it as a service.

## Set up (once)

1. Optional: create the user `vmflow-ci` (System Settings → Users & Groups,
   standard user) and log in as that user once. Xcode 26 or later must be in `/Applications`
   (shared by all users); open it once so it installs its components.
2. Install Homebrew Ruby if `ruby -v` is below 3.3
   (`brew install ruby`, Homebrew itself is installed by an admin).
3. GitHub → repository *Settings → Actions → Runners → New self-hosted runner*
   → macOS / ARM64. Run the shown download and `./config.sh` commands, adding `--labels vmflow-mac --name lucien-mac`.
4. `./run.sh` → the runner shows as *Idle* on GitHub.

## Use

*Actions → App Release → Run workflow*, pick the app(s), the lane and **ios_runner: mac**.

## Remove again

1. Ctrl+C in the runner terminal.
2. `./config.sh remove --token <token from the Runners page>` (or delete the
   runner on GitHub), then delete the `actions-runner` folder.
3. Optionally delete the `vmflow-ci` user.

The workflow keeps working on GitHub's runners without any change.
