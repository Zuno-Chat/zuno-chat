# Releases

Releases to Google Play, the App Store and the website's APK download are
automated and weekly. Every Wednesday, everything on `master` since the
last release is cut onto a release branch, folding in a cut that never
shipped; on Saturday, that branch is tested, built, signed and submitted
straight to production for every user at once, with no human step; any
failure stops the release, and the next Wednesday's cut absorbs it. The days
between are for picking fixes onto the cut, and whatever lands on `master`
after it waits for the next week.
Hotfixes run through the same pipeline when started by hand. Commit
subjects decide the version, and a draft file supplies the store notes.

```mermaid
flowchart LR
  cut["cut-release<br>Wednesday"] --> rc["rc/X.Y.Z<br>ci runs on it"]
  rc --> ship["ship-release<br>Saturday"]
  ship --> gate
  hotfix["start-hotfix<br>by hand"] --> gate["guards, then analyze and<br>all test suites unless<br>ci passed on the commit"]
  gate --> builds["Android and<br>iOS builds"]
  builds --> tag["tag vX.Y.Z"]
  tag --> web["Website APK<br>to R2"]
  tag --> ios["App Store<br>upload"]
  tag --> play["Play upload"]
  web --> drop["delete<br>rc/X.Y.Z"]
  ios --> drop
  play --> drop
```

The logic (versions, build numbers, commit types, guards) is pure Dart in
`tool/release/`, the store work is in `fastlane/Fastfile`, and the website
upload is a job in `release.yml`.

## Commit types and versions

- **The commit type sets the version.** Minor if any `feat` landed since
  the highest tag, else patch if any `fix` or `chore(deps)` did, else no
  release that week. Major is manual.
- **Every type in a combined subject counts** (`chore: …; fix: …`).
- **`chore(deps)` means a dependency the app ships with changed**, so
  updated libraries reach users without waiting for a fix: Dependabot
  writes it for pub at the root and `packages/*` and for Gradle, and plain
  `chore:` for the lint plugin, Bundler and Actions, which never reach the
  app.
- **Dependabot labels dev and test-only bumps `deps` too**, since it treats
  every pub and Gradle dependency as production, so such a bump alone
  still cuts a patch.
- **`feat` must mean user-facing.** Tooling filed under `feat` forces a
  minor release, so it belongs under `chore`.
- **Build number**: MAJOR×1,000,000 + MINOR×1,000 + PATCH, the same on both
  stores. MINOR and PATCH stay at 999 or below, and MAJOR at 2099 or below
  (Android's version-code ceiling).
- **One build per version**, so a binary a store rejects ships as the next
  patch.
- **Notes**: at the cut, every unshipped `docs/release-notes/X.Y.Z.txt`
  (above the highest tag) and `next.txt` merge into the new version's file,
  New and Fixed bullets joined and their closing `• +N more bugs.` lines
  added up, and `next.txt` is emptied. Notes must be bullets under New or
  Fixed, non-empty and at most 500 characters (Play's limit), checked at
  the cut, the hotfix start and the guard, so malformed notes never reach a
  store.
- **A release of bumps alone gets one standard Fixed line**, while a `feat`
  or `fix` with no notes still fails the cut, even when a waiting
  bumps-only cut's line is merged in, so the line never stands in for
  forgotten notes.

## Workflows

| Workflow | Trigger | Does |
|---|---|---|
| `ci` | A push to `master` or `rc/*`, or a pull request, that changes more than docs, Markdown, fastlane, Ruby or other workflows; a dispatch, which the cut sends for its rc | Analyze and the Dart, Kotlin and Swift suites; coverage to Codecov on `master` only; drafts are skipped |
| `cut-release` | Cron every Wednesday, or by hand | Computes the version, absorbs any waiting release, commits `chore: release X.Y.Z` (pubspec bump, notes merged) to `master`, replaces the waiting rc branches with `rc/X.Y.Z` and starts `ci` on it |
| `ship-release` | Cron every Saturday, or by hand to ship a cut early | Dispatches `release` on the one rc branch above the highest tag; does nothing when none waits, and stops when several do |
| `start-hotfix` | By hand, with master commit SHAs and notes | Branches `rc/X.Y.Z` from the highest tag as the next patch, cherry-picks with `-x`, commits the bump and notes on the rc branch, dispatches `release` |
| `release` | Dispatch, on `rc/*` only | Guards → analyze and the Dart, Kotlin and Swift suites, unless `ci` passed on the same commit → both builds and their scans → tag `vX.Y.Z` → website APK, iOS and Android uploads side by side → delete the rc branch |

- **The release branch name is the version.**
- **The cut absorbs a release that never shipped**: it takes everything on
  `master`, merges the waiting release's notes and deletes its branch, so a
  failed Saturday rolls into the next week with no hand work; a re-run
  mid-week re-cuts from the current `master` the same way.
- **The cut stops before pushing anything** when a waiting rc holds a
  commit `master` lacks, meaning anything but a `-x` pick of a `master`
  commit or a `chore: release` commit touching only the pubspec and notes,
  so a merge or a hand edit of the notes on the rc is never dropped
  silently.
- **The cut never moves an rc in place**, since `GITHUB_TOKEN` creating a
  branch from `master` is proven while updating one across workflow edits
  may be refused: one atomic push moves `master` and deletes the old rc
  branches, each leased on the commit the cut read, so a pick pushed
  mid-cut rejects the whole push; a second push then creates the new rc,
  and a crash between the two leaves no rc, so nothing ships until a
  re-run.
- **The release reuses `ci`**: it skips its own checks when a `ci` run
  from a push or dispatch passed on the exact commit, and runs them
  otherwise (a hotfix, a docs-only pick the path filter skipped, a red
  `ci`), so nothing ships unchecked.
- **A release deletes its rc branch once all three uploads succeed**, and
  only while it still points at the shipped commit, so a fix picked onto it
  mid-run is kept and the run goes red; the tag keeps every shipped commit.
- **The tag spends the version before any channel holds its binary**: it
  is pushed once both builds pass and before any upload, so no channel ever
  holds an untagged version and a re-cut never resubmits an old binary.
- **The guards** fail if the tag exists, if the version is not above the
  highest tag, if the pubspec disagrees, if the notes are invalid, or if a
  fix shipped in another tagged release (by its cherry-pick source) is
  missing from HEAD, so a release never drops a fix users already have.
  They also fail when the rc branch on origin no longer points at the
  commit the run builds, so a run queued behind a cut never ships a
  superseded commit.
- **Built artifacts are scanned for on-device content-scanning APIs**
  (`tool/ci/forbidden_apis.dart`): the release AAB, APK and IPA before the
  tag, and the simulator app in every checks run (`ci` and the release
  gate). Google SafetyCore, Android's ContentSafetyManager
  or Apple's SensitiveContentAnalysis (framework or entitlement) fails the
  run, because Zuno must never ship one and a dependency can bring one in
  unseen.
- **A new App ID capability needs its match profile regenerated by hand**
  (`fastlane match appstore --force` for that bundle id), because CI's match
  is read-only and release signing fails while a target's entitlements ask
  for more than its profile grants; the extension's filtering entitlement is
  one such capability.
- **The three uploads run side by side** once the tag is pushed, so one
  channel's failure never holds back the others and each is re-run alone.
- **No staged rollout**: Play ships at 100% and iOS skips the phased
  release, so a bad release reaches everyone and the fix is a hotfix.
- **The next cut skips commits named in a `cherry picked from`
  trailer**, so a fix shipped as a hotfix or picked onto a waiting cut is
  not counted twice. Take such fixes out of `next.txt` for the same reason.
- **`start-hotfix` refuses while a cut waits to ship**: pick the fix onto
  the waiting rc with `-x` and run `ship-release` to ship it now, so two
  releases never race for the next version.
- **`start-hotfix` stops before pushing anything** when a commit is not on
  `master`, is a merge commit (pass the commits it merged instead), fails or
  conflicts on the pick, or when the base already has every change.
- **Dry run**: dispatch `release` on `rc/dry-run` with `dry_run`. It runs
  the full gate, both signed builds, store validation and a website upload
  to a scratch folder it then deletes, and pushes no tag.
- **Download steps retry network failures**: `tool/ci/retry_network.sh`
  re-runs a step up to three times, waiting 1 then 3 minutes, only when its
  output matches a line of `tool/ci/network_failures.txt`, so a compile or
  test failure still fails at once.
- **Gradle asks each repository only for what it hosts**: `io.flutter`
  comes only from Flutter's engine repo, and JitPack serves only
  LightCompressor (`light_compressor`) and LiveKit's audioswitch
  (`flutter_webrtc`), because Maven Central throttles CI with 429s when
  asked for files it lacks and JitPack builds unsigned artifacts straight
  from GitHub; a new dependency from a filtered repo needs its group added
  in `android/build.gradle.kts`.
- **Gradle's cache falls back to the latest entry**: the Android jobs cache
  Gradle's home with `actions/cache`, keyed on the build files and
  `pubspec.lock` with a prefix fallback, so a changed key downloads only
  the difference instead of everything from Maven Central, whose 429s fail
  a cold build; `setup-gradle` is not used because its fallback cache is a
  closed-source component that would run beside the signing key.
- **The Android jobs run Gradle without its daemon**, so Gradle's cleanup
  of unused files finishes before the cache is saved; a daemon cleans up
  only when it stops, which CI never asks for and `gradlew --stop` does not
  wait on, and the carried-forward cache would grow forever.
- **Flutter's version is `environment.flutter` in `pubspec.yaml`**, which
  every workflow reads and Dependabot resolves against, so the lock it
  writes holds the packages Flutter pins (such as `test_api`) at the
  versions CI's Flutter has; an upgrade is that one line.
- **Third-party actions are pinned to commit SHAs**, so a moved tag cannot
  change what a release runs, and Dependabot bumps them; GitHub's own
  `actions/*` stay on major tags.

## Website APK

- **One signing identity**: Play App Signing uses our own key, the one CI
  signs the website APK with, so website and Play installs update each
  other; a different key would force an uninstall, wiping the session and
  E2EE keys.
- **The Android build fails unless the APK carries the pinned certificate**,
  because nothing else checks the website APK's key before users install it;
  the check hashes the certificate itself, since `apksigner`'s printed text
  changes between build-tools versions.
- **The website's contract is `android/latest.json`** in the R2 bucket,
  uncached: the current version, the APK's path relative to it, its SHA-256
  and size. Each version's APK is its own immutable object, with a
  `.sha256` file beside it for the download page, uploaded before the
  manifest so the manifest never points at a missing file.
- **Installed apps read `latest.json` too**: a copy not installed from Play
  offers the update when its `version` is newer (`app-foundation.md`), so
  the field is a contract with every installed copy.

## Environments

Secrets live in the `release` GitHub environment, restricted to `rc/*`:
`.env`, `google-services.json`, the keystore, the store keys, the match
secrets and the R2 credentials, plus the keystore's certificate fingerprint
as a variable. CI writes the gitignored inputs from these secrets and fails if one is missing, since the build would otherwise ship
green without FCM or crash reporting.

## Recovery

| Case | Do |
|---|---|
| A gate or build fails | Nothing was tagged or uploaded. Fix on `master`, `git cherry-pick -x` onto the rc branch, re-dispatch `release` |
| An upload fails | "Re-run failed jobs", never "Re-run all jobs": the guard refuses a tagged version. A build Apple already holds is that run's, so the iOS lane submits it without re-uploading |
| A store rejects the binary | The version is spent. Ship the fix as the next patch through `start-hotfix` |
| Play refuses the commit until a new permission or foreground-service type is declared | Upload that run's AAB by hand in Play Console, which only then asks for the declaration, and roll it out there. Never re-run the Play job: its version code is taken. Then delete the rc branch |
| A bad release is live | Halt the Play release, which works at 100% too, then `start-hotfix`. iOS has nothing to pause |
| `cut-release` failed partway | Re-run it. It re-cuts from the current `master` without dropping any notes |
| A failed rc is still untagged on the next Wednesday (a gate or build failure) | Nothing: the cut absorbs it |
| The cut stops on a waiting rc's commit `master` lacks | Land that change on `master`, or ship or delete the rc by hand, then re-run the cut |
| The guard stops because the rc moved on origin | Dispatch `release` again to build the branch as it is now |
| A run is abandoned after its tag | Delete its rc branch. The version is spent and the next cut moves past it |
| The rc branch moved during the run, so it was kept | Its new commits never shipped: ship their fixes through `start-hotfix`, then delete the branch |

## Gotchas

- **A run the bot started emails nobody when it fails**, which covers every
  real release and the `ci` run each cut starts on its rc, so check Actions
  after Wednesday's cut, every Saturday and after a hotfix.
- **GitHub can drop a scheduled run under load without a trace**, most of
  all on the hour, so both crons run off the hour; confirm `cut-release`
  ran on Wednesday and `ship-release` on Saturday, and start a missed one by
  hand.
- **Hotfix notes span lines, which the Actions form's one-line field cannot
  hold**, so start a hotfix with `gh workflow run start-hotfix.yml -f
  commits=… -F notes=@notes.txt`.
- **A hotfix must be done by hand** when its base tag predates the pipeline
  (`v1.3.0` and earlier) or the fix touches `.github/workflows/`, which
  `GITHUB_TOKEN` cannot push.
- **`ci` skips changes that touch no code**, so a docs-only pick leaves its
  rc without a `ci` pass and the release runs the checks itself, and a
  required status check would leave a docs-only pull request waiting
  forever.
- **A public repo disables scheduled workflows after 60 days** without
  commits, so re-enable `cut-release` and `ship-release` after a quiet spell.
