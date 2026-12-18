# Security Policy

## Supported versions

Only the latest release of SetupBar receives security fixes. Please check that you can reproduce the
issue on the newest version before reporting it.

## Reporting a vulnerability

**Please don't report security issues in public GitHub issues, discussions or pull requests.**

Report them privately instead, through either:

- GitHub's private vulnerability reporting: the **Report a vulnerability** button on this
  repository's **Security** tab, or
- email: [support@setupbar.com](mailto:support@setupbar.com)

Please include:

- what the issue is and what an attacker could do with it,
- steps to reproduce, or a proof of concept,
- the SetupBar version, macOS version and Mac model,
- whether the privileged helper (`com.midzero.kvmhub.helper`) was installed.

You can expect an acknowledgement within a week. Once the issue is confirmed, a fix is released as
soon as practical and you'll be credited in the release notes unless you'd rather not be.

## Scope

Areas where a report is especially valuable:

- the root helper in `Sources/KVMHubHelper/` and its XPC interface (`Sources/KVMHubShared/`),
  including how it verifies which app is allowed to connect,
- anything that could leave the power adapter disabled or the Mac unable to sleep,
- the update mechanism (Sparkle feed and signature checks).

Issues that need an attacker who already has root or can modify `/Applications` are generally out of
scope.
