Android Version is now Available

[https://github.com/CSJ486/discforge-android](https://github.com/CSJ486/discforge-android)

---

# DiscForge for iOS

DiscForge is an offline-first native optical-disc authoring and image-management app for iPhone and iPad. The project is written in Swift and SwiftUI and targets **iOS 18.0 or later**.

## Features

- ISO 9660 authoring (Levels 1–3), Joliet and Rock Ridge metadata.
- UDF volume authoring (1.02–2.60).
- El Torito boot catalog support for BIOS and EFI boot images.
- BIN/CUE authoring, including Audio CD PCM workflows and VCD authoring.
- Floppy-image creation with standard and extended FAT12 geometries.
- ISO / BIN-CUE / MDF-MDS / IMG conversion and inspection.
- Image explorer, extraction, sector inspection, MBR/BPB and VHD utilities.
- SHA-family checksum utilities and disc-capacity calculations.
- Native Files app import/export and offline project storage.
- Adaptive layouts for compact iPhone, regular-width iPad and foldable displays.

## Requirements

- Xcode 27.1 or later for the complete iPhone Duo / iOS 27.1 SDK validation path.
- iOS deployment target: 18.0.
- XcodeGen 2.48.0 or later.
- Apple frameworks only; there are no external Swift package dependencies.

## Generate and open the Xcode project

The Xcode project is generated from `project.yml` to keep PBX metadata reproducible and avoid hand-edited project-file class errors.

```bash
brew install xcodegen
xcodegen generate --spec project.yml
open DiscForge.xcodeproj
```

Select the shared **DiscForge** scheme and an iOS 18 or later simulator or a signed device.

## Run tests

```bash
xcodegen generate --spec project.yml
xcodebuild test \
  -project DiscForge.xcodeproj \
  -scheme DiscForge \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

The `DiscForgeTests` target contains XCTest coverage for `AppSettings` JSON Codable round-trips, binary primitives, file-name normalization, floppy geometries, UDF metadata, and image conversion formats.

## GitHub Actions

Three independent workflows live in `.github/workflows`:

| Workflow | Purpose |
| --- | --- |
| `swift.yml` | Project generation/validation, Swift parsing, XCTest, Debug and Release ARM64 simulator builds, unsigned device archives, and IPA packaging. |
| `appetize.yml` | Builds a Debug iOS Simulator `.app`, ZIPs the `.app` bundle and optionally uploads that simulator ZIP to Appetize.io. |
| `release.yml` | Builds release assets and publishes a GitHub Release when a `v*` tag is pushed or a version is supplied manually. |

The Xcode project is generated in CI with XcodeGen. CI treats Swift compiler warnings as errors. Appetize credentials are optional: without `APPETIZE_API_TOKEN`, the simulator ZIP is still published as a GitHub Actions artifact and the external upload is skipped with a warning.

## Optional signed device IPAs

To export installable signed IPAs, configure all of these repository Actions secrets:

- `IOS_TEAM_ID`
- `IOS_DEVELOPMENT_CERTIFICATE_BASE64`
- `IOS_DEVELOPMENT_CERTIFICATE_PASSWORD`
- `IOS_DEVELOPMENT_PROVISIONING_PROFILE_BASE64`
- `IOS_DISTRIBUTION_CERTIFICATE_BASE64`
- `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD`
- `IOS_ADHOC_PROVISIONING_PROFILE_BASE64`

The Development profile must match the app bundle identifier and include the devices used for installation. The Ad Hoc profile must also match the bundle identifier and registered devices. With incomplete signing secrets, the workflow makes clearly labelled unsigned IPA containers for inspection only; those are not installable on a device.

The app bundle identifier is `com.csj486.discforge`.

## Appetize setup

Add `APPETIZE_API_TOKEN` as a repository Actions secret. Optionally add `APPETIZE_PUBLIC_KEY` as a repository Actions variable to update an existing preview instead of creating another. Appetize receives an iOS Simulator `.app` ZIP, never a device IPA.

## Source layout

- `DiscForge/Engine` — disc-image formats and binary/stream engines.
- `DiscForge/Models` — shared models and format settings.
- `DiscForge/Services` — processing and platform integration.
- `DiscForge/Storage` — file import and project persistence.
- `DiscForge/ViewModel` — observable application state and actions.
- `DiscForge/UI` — SwiftUI screens, components and theme.
- `DiscForgeTests` — XCTest suite.
- `.github/scripts` — reproducible project generation, source validation, IPA packaging and checksum helpers.
### Recent compiler compatibility fix

- Fixed the sector hex-dump ASCII renderer to use the non-failable `Unicode.Scalar(UInt8)` initializer directly.
- Added an XCTest regression test covering printable ASCII and non-printable byte replacement.

