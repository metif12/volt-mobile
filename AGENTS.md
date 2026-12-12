# AGENTS.md

Guidance for coding agents working in this repository.

## Project Overview

Volt for Android and iOS: one [ui](https://github.com/vlang/ui) code base in
`app/`, written in V, builds both apps. See `README.md` for features, layout
and build details. The server and web client live in the volt.im repository
(`../volt.im`, or `VOLT_SERVER_DIR`).

- `app/` - shared screens, state, protocol and encryption
- `android/build.sh` - APK via vab; `android/publish.sh` publishes a release
- `ios/build.sh` - simulator, device and Catalyst builds
- `deployapk.sh` - builds and publishes the Android release

## Commands

```bash
v -enable-globals run app                  # desktop, phone-sized window
v -enable-globals -d volt_dev run app      # against http://localhost:8077
v -enable-globals test app                 # crypto and app logic tests
android/build.sh                           # debug APK
ios/build.sh run                           # iOS simulator
```

## Shared files with volt.im

`app/voice_call.js` is a copy of volt.im's `static/voice_call.js`. When the
web client changes it, run `scripts/sync-server-files.sh` and commit the copy.
Android builds read emotes and `scripts/prepare-video-codec.sh` from the server
checkout; `android/publish.sh` reads its nginx download routes from `deploy/`.

## Git Workflow

Always create a Git commit for completed feature work.

## Android release builds

After implementing, checking, and committing each Android feature or fix, run
`./deployapk.sh "<release notes>"` from the repository root to publish it. The
script builds the ARM and universal release APKs from the latest committed
`master` in a clean worktree, with server files from volt.im's committed
`master`, and bumps the version code. It also updates the shared APKs in
`android/build/` and publishes them. Report the change complete only after it
is published.
