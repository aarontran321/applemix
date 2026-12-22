# Security policy

## Supported versions

Only the latest release gets security fixes. Update by running the install
command from the [README](README.md#get-started) again.

## Reporting a vulnerability

Please report it privately, not in a public issue: open the
[Security tab](https://github.com/aarontran321/orchardmix/security) of this
repository and choose **Report a vulnerability**.

Include what you found, the OrchardMix and macOS versions, and the steps to
reproduce it. You'll get a reply within a week. Once a fix is released, the
report can be made public, with credit to you if you want it.

## What counts

OrchardMix holds the System Audio Recording permission so it can re-play each
app's sound at the level you choose, so these matter most:

- Anything that makes OrchardMix record, keep or send audio. It should only ever
  pass audio straight through to an output, in memory.
- Any network access. OrchardMix makes no network requests at all.
- Anything that lets another process use OrchardMix's audio-capture permission,
  for example by attaching to it or loading code into it.
- OrchardMix keeping or sending anything about you beyond its own settings
  described in the [README](README.md#privacy).
