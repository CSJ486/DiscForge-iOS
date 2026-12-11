# Port-update notes (internal)
Base: user's iOS zip (copy of my port + user compile fixes — KEEP those: DiscUtilsEngine Unicode.Scalar, Extensions digits, Codable on FileSystemPreset/DiscMediaPreset, [weak self] Tasks).
Android old: /home/claude/src_android ; new: /tmp/claude-0/-home-claude/ba2565e4-6469-5c33-8ff8-7cf06df8e4e7/scratchpad/and_new/discforge-android-main
Changed Kotlin (diff lines): VM 2043, IsoExplorer 1295, Authoring 1104, Converter screen 706, AudioRipperEncoder 582, ConverterEngine 525, IsoImageReader 371, AudioCd 304, Main 258, ImageWriter 244, CapacityCalc 242, Models 214, Dashboard 160
New: CcdCueSheetParser(406), ChdCodecEngine(853), DiscDetailsDashboard(389), DiscUsageIndicator(295), i18n/*(9031 lines, 24 langs)
Progress log below:
- Models/DiscModels.swift DONE (mp3_320 removed; AudioRipperEncoder.swift:30 still references it)
- CapacityCalculator + BinaryPrimitives.computeEdc DONE
- AudioCdEngine parse/cue/mixed/cddb DONE (writer funcs unchanged in diff? yes - diff had only these hunks)

- AudioRipperEncoder: MP3 removed; added estimateRippedWavSizeBytes, buildM3uPlaylist, ripTracksToZipStream (temp file per track, STORED ZIP via ZipStoreWriter + Crc32).
- IsoImageReader: copy-protection detection, multi-BIN CUE inspect, ZIP extraction, safe traversal; Iso9660DirectoryBuilder copyProtection flag; TemplateRepository text.
- DiscImageWriterEngine: authoringMode (mixed audio+data, enhanced CD-Extra session), reusable raw sector buffer, throttled progress, copy-protection PVD/CUE flag.
- ChdCodecEngine.swift ported (agent), balance OK.
- CcdCueSheetParser + DiscConverterEngine (CHD/CCD, report, options) ported.
- VM part1 done (state vars, template, enhanced CD, batch presets). Remaining VM diff from line 560 of scratchpad/vm.diff (addAudioTracks, folder import ...)
- VM main file: file adds/folders/clear/cue/build done. Next: vm.diff from line 1115 (explorer extract, audio preview, ripping ZIP, converter).

## ViewModel layer (done)
- +Tools: converter options/descriptor/CCD/CUE pairing, cancel, report, explorer hand-off.
- +ExplorerTasks (new): extraction with progress/cancel, selection, ZIP.
- +CueBins (new): multi-BIN CUE, folder auto-match, clearExplorerImage, CD-DA preview.
- +Ripping (new): single/all/zip, M3U.
- AudioCdPreviewPlayer (new, AVAudioEngine).
- UI TODO: callers of renamed/added APIs (pickConverterDescriptor, inspectConverterSourceInExplorer(), locateAudioBinsFromFolder, extractEntriesToZip(folder:zipName:), ripAudioTracksToZip, cancelExplorerTask, toggleAudioTrackPreview).

## UI (in progress)
- DONE: DiscUsageIndicator, DiscDetailsDashboardCard, DiscCapacityMeterCard wrapper, DashboardScreen (recents removed, usage + details cards), CapacityConfig, DiscUtils (prev/next sector), Legal text, Settings (language picker + AppLanguage.swift + locale env in DiscForgeApp, Recents button removed), DiscConverterScreen (rewritten).
- TODO: IsoExplorerScreen, AuthoringScreen, TemplatesScreen (i18n only), MainActivity->DiscForgeApp deltas, i18n generator (.xcstrings keyed by English text), tests/project.yml/workflow, final checks.
- AuthoringScreen ported (mixed/CD-Extra controls, compression card, copy protection, audio metadata fields, Add Audio Files importer).

## Final sync notes (second Android zip)
- All layers ported: engines, models, view model, Dashboard, Settings (language picker), Converter, Explorer, Authoring, Capacity, DiscUtils, Legal.
- Localization: `Tools/generate_localizations.py <android i18n dir>` regenerates `DiscForge/Resources/Localizable.xcstrings` (25 languages, English text as key). Interpolated strings, strings containing `%`, and String-typed (non-LocalizedStringKey) values stay English.
- NOT compiled: no Swift toolchain was available. Run `xcodegen generate` and build in Xcode 27.1 to catch type errors.
- Leftover: ViewModel still holds unused `recentProjects` storage (Android removed the feature from the UI).

## iOS 15 minimum (replaces iOS 18)
- Deployment target is 15.0 (`project.yml`, `generate-xcode-project.sh` check, workflow summaries, README, PORTING_GUIDE).
- `DiscForgeViewModel` is an `ObservableObject` (`@Published`); `DiscForgeApp` uses `@StateObject`, every view holding the view model uses `@ObservedObject`.
- `UI/Components/IOS15Compat.swift` holds the fallbacks: `DFNavigationContainer`, `DFPathNavigation` (hidden-NavigationLink chain on iOS 15),
  `dfPresentationDetents`, `dfTextPrompt`, `dfFileDrop`, `dfAutocorrectionDisabled`, `dfHideScrollContentBackground`, `dfOnChangeInitial`.
- Two-parameter `onChange` replaced by the single-parameter form; `.topBarTrailing` by `.navigationBarTrailing`; `Locale.language/region` guarded with `#available(iOS 16.0, *)`; `NSLock.withLock` replaced by `lock()/unlock()`.
- Degraded on iOS 15: file drag-and-drop onto the workspace is unavailable, sheets are always full height, new-folder/rename prompts use a sheet instead of an alert.
- NOT compiled here (no Swift toolchain): the CI build is the first real compile of these changes.
