# NOOPCoach

A local conversation sheet for the selected WHOOP history. The host supplies an active `SourceSession`, a selected date and clock, the matching `TrainingModel` when available, and a route handler. Put `CoachView` in a sheet's `NavigationStack` and dismiss the sheet on a source change.

## Answer path

The offline router handles all 14 tools on iOS 17+. The menu offers one working prompt per tool. The four quick questions follow Ryan’s readiness bands, recent HRV, short sleep and high Strain signals when record access is enabled. The last suggestion always opens a sleep question. A recorded answer appears before an optional model reflection. Dated evidence, prior-period comparisons and interactive trend charts use saved readings. Missing days remain gaps. No scoring runs on the chat path.

| Read | Scope |
|---|---|
| App diagnostics and metric explanations | App metadata and local definitions, available without personal access |
| Current day, readiness and sleep history | Exact local date, with prior measured HRV for context |
| Metric trends | Up to 30 days versus an equal prior window, using observed counts |
| Workout history and zones | Up to 60 recent sessions, using a recorded zone split when available |
| Training load | Stored short and long load, Recovery and suggested strain range |
| Nutrition | Explicitly enabled local nutrition CSV import shared across straps |
| Journal associations | Requires five yes days and five no days with next-wake Recovery in the last 90 days. Free text, missing answers and internal metadata are excluded |
| Data freshness | Last saved summary and analysis cutoff, independent of the live connection |
| Exercise catalog and routines | Up to 24 hits per search and 20 saved routines in the selected Lift library |

Apple’s `SystemLanguageModel.default` can match a free-form request to one tool and add a short reflective question to selected grounded answers on iOS 26+ when available. It is optional. Only the bounded question, displayed summary and optional tone are used for a reflection. The model never creates measured claims, record IDs, navigation routes or save operations. The app drops malformed model output. It keeps the measured reply if local assets are unavailable or generation fails. Questions about symptoms or treatment trigger a limited response. This is a fitness assistant and can make mistakes.

A proposed Lift routine is a draft from catalog entries. Review the title, exercises, sets, repetitions and rest before explicitly saving. It cannot start a workout. Other actions open the relevant screen. Journal changes stay in the Journal editor.

## Privacy and history

- Records, journal, nutrition and conversation saving default off. Enable them separately in Coach privacy. Storage uses one library per source. The host must strip `coach-consent` when restoring backups. Explicitly saved transcripts may be in an app backup. A native share sheet opens only on a user action.
- A turn checks the source token and preferences before tool access, before showing a personal reply and after asynchronous generation. Generation changes, edits or revoked access discard late results. Conversation writes use an expected revision and a transactional data comparison to prevent stale updates.
- Temporary chats stay in the current sheet. Saved conversations can be renamed, pinned, shared and deleted. History is capped at 8 MiB. A new chat can have up to 200 messages. Oversized or unrecognized history is preserved and reported.
- Use **Conversations → Find 2.0.4 chats** to request an import. The reader resolves the exact original database, source set and live lineage, checks the file’s hashed name and embedded scope, then asks before copying. It imports visible messages, citations, enabled memories and plan descriptions as read-only history. Old tool calls, interactive cards, grants and automatic scheduling settings are never replayed. The original file remains intact.
- The microphone is opened only on demand. Speech recognition requires on-device support and both microphone and speech authorization. Recording stops after one minute, on dismissal, on interruption or when the app becomes inactive. Dictation fills an editable draft and never sends automatically. The speaker button reads or stops an answer. The host must supply both iOS usage descriptions.

## Checks

```sh
scratch=$(mktemp -d)
swift test -j 3 --scratch-path "$scratch/tests"
swift test -j 3 -c release --scratch-path "$scratch/tests"
swift build -j 3 --scratch-path "$scratch/sim" --triple arm64-apple-ios17.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)"
```

The tests use generated source histories and an injected language adapter. The SDK build checks iOS-only SwiftUI, chart, speech and model APIs. Device checks remain necessary for keyboard geometry, accessibility, audio interruptions, model assets, voice quality, permission prompts and the behavior of the complete host sheet.

Shortcuts offer a one-time unsent question. A first-time access grant preserves this draft. Revoking record access, switching sources or closing Coach clears it. Submission is always a separate user action.

## Morning and evening briefs

Coach and the widget share deterministic guidance based on the selected day's saved readings. The widget calls `try await CoachBrief.current(in: session, now: now, clock: clock)` and requires separate opt-in to both personal records and widget briefs. It reads one day, checks the current source and consent again, and never generates a conversation or includes journal entries, user text or model output. The text and evidence are capped at 68 and 44 characters.

The host must clear the snapshot on a nil result, error, source change or revocation via `CoachView(onPrivacyChange:)`. Honor `expiresAt` at the next local 5 PM or midnight even if the app can't refresh. Host tests cover these boundaries, consent, stale sources and missing evidence. Widget rendering requires a separate iOS check.
