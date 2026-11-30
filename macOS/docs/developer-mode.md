# Developer mode

Developer mode shows options that regular users never need. Press **Command-D** in the installer window (or choose **Installation > Developer Mode**) to turn it on. Press Command-D again, or click **Turn Off** on the badge at the top of the window, to turn it off.

## What it shows

| Option | Regular | Developer mode |
| --- | --- | --- |
| Release channels | Stable, Nightly | Stable, Release candidate, Nightly, Edge |
| Edge as the launch default where the Mac is family-qualified (#176) | no | yes |
| Aurora, based on Debian testing (until its signed catalog is live) | hidden | shown |
| macOS stub override (Installation > macOS Stub) | hidden | shown when an override could pick more than one stub on this Mac |

## Rules

- It is a key chord in the window, not a key held at launch. Holding Command-D while opening the app from the Finder would duplicate the app instead.
- It lasts for this launch only and is never saved. Every launch starts in the regular mode.
- It can be turned on or off while choosing a system or reviewing a plan, never while an installation or removal runs.
- Turning it on changes nothing on screen; it only adds choices.
- Turning it off drops a developer-only channel, distribution or stub, and the plan on screen starts again with the regular defaults. An existing Edge installation is still reset or updated from Edge; the channel menu keeps showing the channel in use.
- The Installer Log records each change ("Developer mode is on." / "Developer mode is off.").
- It only chooses among channels and profiles already signed into the app. It never adds a source the app wasn't built to trust.

## macOS stub override

The default stub is the one the sealed firmware policy chooses for this Mac. Developer mode's **Installation > macOS Stub** menu lists every stub an override may name on this Mac, listed for this board or not (`NativeStubOverride.candidates`, which uses `bypassCandidates`, filled into `DeveloperMode.shared.stubOverrideCandidates` when Developer mode turns on; the menu is hidden when there are fewer than two). `DeveloperMode.shared.stubOverride` is the pick, always `nil` outside Developer mode. Picking one starts the plan again.

`--stub-version VERSION-OR-BUILD` (or `--stub-version=...`) on the command line sets the same override and works whether or not Developer mode is on. It wins over the menu. There is no environment variable.

The override is a bypass of the qualified default, not a second allow-list: it may name any stub the sealed policy knows, whether or not that entry lists this board (for example `--stub-version 26B123` on an M2 MacBook Air, whose qualified default is 13.5). Only the checks that keep the Mac startable stay: the stub must be at or above the chip's and board's minimum, the Mac must meet the entry's boot firmware, macOS and Recovery minimums (otherwise it is asked to update macOS, as for the default), the restore image must carry this board's identity, and a pinned image must match its size and manifest digest. The release's `supported_fw` list does not hold an override back. When the policy doesn't list the stub for this board, the warning line says so: `macOS stub override: 27.2 (26B123) instead of the default 13.5 (22G74); this stub is not qualified for this Mac, use it at your own risk`.

How it flows:

1. `LiveInstallerEnvironment` resolves the request against every policy entry this Mac's chip and board can start (`NativeStubOverride.resolve`, `bypassCandidates`), listed for this board or not. A build matches exactly. A version with several builds takes the one this board's entries list, else the last in policy order (the general image: `27.2` is 26B123). Anything else is refused on the plan ("This macOS stub can't be used on this Mac") with the known choices.
2. Inspection sizes the stub it installs, and the staging estimate and plan use `NativeFirmwareSelection.choose(..., stubOverride:)`, which only considers that one entry, whether or not it lists this board, and still applies the chip's and board's minimum and the entry's boot firmware, macOS and Recovery minimums (the same messages as the default); the release's `supported_fw` doesn't hold it back.
3. The handoff's `request.json` carries `stub_override` (`version`, `build`) for a fresh installation only; the helper refuses it on any other operation and every helper stage chooses with it against its own sealed policy. Pins, digests and signatures are checked as always.
4. The plan shows one caution line and the Installer Log records it once: `macOS stub override: 26.6 (25G72) instead of the default 26.6.2 (25G83); this combination is untested`. Naming the default stub is the same as no override.

Reset and Update Boot Loader never use an override.
