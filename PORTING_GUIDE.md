# DiscForge Android (Kotlin/Compose) -> iOS 15+ (Swift/SwiftUI) porting guide

Source (read-only): `/home/claude/src_android/app/src/main/java/com/example/...`
Target: `/home/claude/DiscForgeiOS/DiscForge/...`

**There is NO Swift compiler in this sandbox.** Everything you write must compile first time on
Xcode 27.1 / Swift 5 language mode with **zero errors and zero warnings**. Re-read every file you write
as if you were the compiler before you finish (types, labels, `try`/`await`, optionals, exhaustive
`switch`, unused variables, `let` vs `var`).

## 1. Build settings you can rely on
* iOS deployment target 15.0 (built with Xcode 27.1), `SWIFT_VERSION = 5.0`, `SWIFT_STRICT_CONCURRENCY = minimal`.
* One app module named `DiscForge` (no extra frameworks / SPM packages; Apple frameworks only).
* Engines are plain, non-isolated Swift (no actors). The view model and all SwiftUI views are `@MainActor`.
* Observation: `ObservableObject` with `@Published` stored state for the view model (`import Combine` in files that do not
  import SwiftUI), `@StateObject` at the app root and `@ObservedObject` in every view that holds the view model.
  Do **not** use `@Observable`, `@Bindable` or `import Observation` (they need iOS 17).

## 2. Foundation that already exists (READ THESE FILES FIRST, do not redefine anything in them)
`DiscForge/Models/DiscModels.swift` (all models/enums - enum case names are lowerCamel, `rawValue` = Kotlin constant name),
`Engine/Extensions.swift` (`nowMillis()`, `coerceIn/AtLeast/AtMost`, Kotlin-style String helpers, `[UInt8]` helpers),
`Engine/DiscForgeError.swift`, `Engine/ByteStreams.swift` (`InputByteStream`, `OutputByteStream`, memory/file streams,
`ScopedAccessRegistry`, `withSecurityScopedAccess`, `PickedFileInfo`), `Engine/BinaryPrimitives.swift`,
`Engine/RandomAccessSectorSource.swift` (`RandomAccessSectorSource`, `FileSectorSource`, `ExtentInputStream`),
`Engine/ZipArchiveReader.swift`, `Engine/ContentStreamResolver.swift`.

Never declare a top-level type/function/extension whose name already exists anywhere in the module
(duplicate declarations = build failure). Every extra helper you need must be `private`/`fileprivate`
and be inside your own file. **Do not add extensions on String/Array/Int/etc. unless `private`/`fileprivate`.**
Only write the files you own. Other agents are writing the other files at the same time.

## 3. Mechanical translation rules (so cross-file calls match without coordination)
**Signatures**
* Same names as Kotlin (camelCase functions, same type names). Every parameter keeps its Kotlin name as its
  Swift external label - no `_` labels - e.g. `fun foo(a: Int, b: String)` -> `func foo(a: Int, b: String)`, called `foo(a: 1, b: "x")`.
  (Exception: foundation APIs already written, use them exactly as declared there.)
* Kotlin default values -> Swift default values. Kotlin named args -> Swift labels. Kotlin trailing lambda -> trailing closure.
* `object X` -> `enum X` with `static func`/`static let` (no cases). `class X` -> `final class X`. `data class` -> `struct` (Equatable if possible).
  `companion object` -> `static`. `sealed interface` -> `enum` with associated values. `internal` -> default access.
* `suspend fun f(...): T` -> `func f(...) async throws -> T`. Non-suspend functions are `throws` only if they do I/O or can fail
  in Kotlin (throw/require/check/IOException). Pure byte-building / tree / string helpers are NOT throwing.
* `Pair<A,B>` -> tuple `(A, B)` (use first/second labels only if Kotlin code uses `.first/.second`: declare `(first: A, second: B)`).
* Android `Context` / `Uri` parameters disappear / become `URL` (see section 4).

**Types**: `Int`, `Long` -> Swift `Int` (64-bit). `Byte` -> `UInt8` (when you need Kotlin's signed meaning use `Int8(bitPattern:)`).
`ByteArray` -> `[UInt8]`, `IntArray/LongArray` -> `[Int]`, `FloatArray` -> `[Float]`, `ShortArray` -> `[Int16]`, `Float/Double/Boolean/String` same,
`List/MutableList` -> `[T]`, `Map` -> `[K: V]` (ordered maps `linkedMapOf` -> keep a `[K]` order array next to the dictionary),
`Set` -> `Set<T>`, `Char` -> `Character` (or a `UInt16` UTF-16 unit when it is used as a number), `UUID.randomUUID()` -> `UUID().uuidString`.
`InputStream` -> `InputByteStream`, `OutputStream` -> `OutputByteStream`, `File` -> `URL` (or `String` path), `Uri` -> `URL`.

**Numeric traps (Swift traps, Kotlin wraps/clamps)**
* Integer overflow traps in Swift. Where Kotlin relies on 32-bit wrap-around (hashes, MP3/FLAC bit math, `Int` shifts) use `&+ &- &*`, `Int32(truncatingIfNeeded:)`, masks.
* `for (i in 0 until n)` with n < 0 is empty in Kotlin, but `0..<n` **crashes** in Swift if n < 0. Use `stride(from: 0, to: n, by: 1)` or guard `n > 0`. Same for `downTo`/`step` -> `stride`.
* Array/String indexing out of range crashes in Swift (Kotlin throws a catchable exception). Check bounds where Kotlin code would have thrown and caught.
* `Double`/`Float` -> `Int` conversion crashes on NaN/inf/out-of-range: clamp first.
* `x shl n` -> `x << n`, `shr` -> `>>` (arithmetic), `ushr` -> `>>` after masking to the width needed, `and/or/xor/inv` -> `& | ^ ~`.
* `toByte()` -> `UInt8(truncatingIfNeeded:)`; `b.toInt() and 0xFF` -> `Int(b)`.

**Strings**
* Kotlin `String.length` is UTF-16 units: use `.utf16.count` (or `.utf16Length`). Never use Swift `.count` for a Kotlin `.length`. Index based access (`s[i]`) -> `Array(s.utf16)`.
* `String.compareTo` / sorting by name where order is written into a disc image -> `utf16CompareTo`. Swift sort is not guaranteed stable: when Kotlin relied on stable sort, sort by `(key, originalIndex)`.
* `"%04d".format(x)` -> `String(format: "%04ld", x)` (Int needs `%ld`).
* `uppercase()/lowercase()` -> `uppercased()/lowercased()`. `substringAfterLast(...)` etc. -> the helpers in Extensions.swift. `isBlank` exists. `startsWith/endsWith` -> `hasPrefix/hasSuffix`.
* Regex: do NOT use bare `/.../` literals (not enabled in Swift 5 mode). Use `NSRegularExpression` or plain string code.
* `String(bytes, charset)` / `toByteArray(charset)` -> `BinaryPrimitives.encodeAscii/encodeUtf16BE/decodeLatin1/decodeAscii/decodeUtf16BE/decodeUtf8`.

**Control flow**: `when` -> exhaustive `switch`; `?:` -> `??`; `?.let` -> `if let`; `!!` -> `guard let` + throw (no force unwraps, no `as!`, no `try!`);
`require/check/error(...)` -> `throw DiscForgeError.invalidArgument/invalidState(...)`; `runCatching{}.getOrNull()` -> `try?`; try/catch -> do/catch.
Kotlin `copy(x = ...)` -> `var c = old; c.x = ...`.

**Coroutines**: `currentCoroutineContext().ensureActive()` -> `try Task.checkCancellation()`. `withContext(Dispatchers.IO/Default) { }` -> just run the body
inline (the function is `async`, non-isolated; callers on the main actor hop off automatically). Progress callbacks:
`onProgress: (X) -> Unit` -> `onProgress: (X) -> Void` (non-escaping when only called synchronously, `@escaping` only if stored).
Suspend lambdas -> `() async throws -> Void`.
`StateFlow`/`Flow` -> `@Published` property on the view model / `AsyncStream` only if unavoidable.

**Warning-free checklist (every item matters)**
* No unused variables/constants/parameters-as-vars: use `_ =` for ignored results, `let` unless mutated.
* No `var` that is never mutated, no unreachable code, no `try?` whose value is unused except for Void calls (`try? handle.close()` is fine).
* Nothing newer than iOS 15 may be called unguarded (a compile error). Use the helpers in `UI/Components/IOS15Compat.swift`:
  `DFNavigationContainer` (sheets) and `DFPathNavigation` (root, path array) instead of `NavigationStack`, `dfPresentationDetents`,
  `dfTextPrompt` (alert with a text field), `dfFileDrop`, `dfAutocorrectionDisabled`, `dfHideScrollContentBackground`,
  `dfOnChangeInitial`. Use the single-parameter `.onChange(of:) { newValue in }` (the two-parameter form is iOS 17). Do not write
  `#available(iOS 15, *)` or older (always true, so it warns); only guard APIs that need iOS 16 or later. Avoid `Locale.language`,
  `Locale.region`, `NSLock.withLock`, `Text.foregroundStyle` chains that continue with Text-only modifiers (iOS 16/17).
* No API deprecated at iOS 15 or earlier: `foregroundStyle` (never `foregroundColor`), `clipShape(RoundedRectangle(cornerRadius:))`
  (never `cornerRadius`), `.tint` (never `accentColor`), `.navigationTitle`, `.confirmationDialog`,
  `.alert(_:isPresented:actions:message:)` (without text fields), `.ignoresSafeArea()`, `.overlay { }`/`.background { }`
  trailing-closure forms, `AVURLAsset` + async `load`, `UTType` (never kUTType),
  no `UIApplication.shared.windows`, no `Text + Text` concatenation (use interpolation / AttributedString).
* Closures capturing `self` in classes: use `[weak self]` only when needed; no retain-cycle warnings are produced by the compiler but avoid `self.` omissions in escaping closures (that is an error).
* Exhaustive `switch`; no `default:` on enums you fully cover (the compiler warns "default will never be executed").
* Do not mark things `async` that never await, do not `await` non-async calls, do not `try` non-throwing calls (warnings).
* Parameters that are unused: omit them or name them `_` only where overriding/conforming forces it.
* Large literal arrays and long `+` chains of mixed types: split into steps / add explicit types (type-checker timeouts are errors).

## 4. Android API replacements
| Android | iOS replacement |
|---|---|
| `Context`, `ContentResolver`, SAF `Uri` | file `URL` from `fileImporter`/`fileExporter` (security scoped). Call `ScopedAccessRegistry.shared.retain(url)` for every picked file/folder; use `PickedFileInfo.describe(url)` for name+size; `FileContentSource.externalFile` replaces `SafUri`. |
| `DocumentsContract` tree walk | `FileManager.enumerator`/`contentsOfDirectory` on the picked folder URL (access retained via the registry). |
| `ContentResolver.openOutputStream(uri)` | `FileOutputByteStream(url:)` (handles scope + truncation) or `withSecurityScopedAccess`. Folder pick + create files inside: `folderURL.appendingPathComponent(name)`. |
| `assets.open("templates/vcd_template.zip")` | `ContentStreamResolver.loadBundledResource("templates/vcd_template.zip")` + `ZipArchiveReader` (resource is `vcd_template.zip` in the app bundle). |
| `DataStore`/Moshi | `UserDefaults` + `JSONEncoder/JSONDecoder` (Codable). |
| Foreground service/notifications | `UNUserNotificationCenter` local notifications + `UIApplication.beginBackgroundTask` (see Services). |
| `MediaCodec/MediaExtractor` | `AVAssetReader` + `AVAssetReaderTrackOutput` with Linear-PCM output settings (16-bit, 44100 Hz, 2 ch, little endian, interleaved) which also resamples/downmixes. |
| `MessageDigest` MD5/SHA | `CryptoKit` (`Insecure.MD5`, `Insecure.SHA1`, `SHA256`) incremental hashing. |
| `Log.*`, `BuildConfig` | drop / `Bundle.main.infoDictionary`. |

Stable cross-file names that other groups will call (keep them exactly):
* `ContentStreamResolver()` has `openStream(source:) throws -> InputByteStream`.
* View-model public API keeps **every Kotlin name** (properties and functions); `Uri` params become `URL`; callbacks stay closures.
* `IsoImageReader` keeps its Kotlin methods; `openLocalFile(file:)` -> `openLocalFile(path: String) throws -> RandomAccessSectorSource`,
  `openSafUri(context:uri:)` -> `openExternalFile(url: URL) throws -> RandomAccessSectorSource`, `openExtentStream(source:extentLba:sizeBytes:) -> InputByteStream`
  (wrapper around `ExtentInputStream`), `computeChecksums(url:)`, `computeChecksums(path:)`.

## 5. Output etiquette
* Write real, complete code - no TODOs, no stubs, no "omitted for brevity". Preserve behaviour and byte-exact output of every engine (disc images must stay bit-for-bit identical to the Android output).
* Keep Kotlin comments that explain format details. English UI strings stay identical.
* When finished, write a concise public-API summary of what you created (Swift signatures of everything other files may call, plus any deviation from the rules above)
  to `/home/claude/DiscForgeiOS/api/<YourGroupName>.md`, then reply with only: files written, line counts, and the 3 riskiest spots you want reviewed.
