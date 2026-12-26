# Usage statistics and crash reports — wire format

Fenny sends usage statistics **only** while «Помогать улучшать Fenny» / “Help improve Fenny”
is on (Settings › About, or the onboarding step, where «Да» is preselected for new installs;
a user who chose «Нет» earlier keeps it). Legal basis: legitimate interest (Art. 6(1)(f) GDPR), opt-out at any time. Turning it off deletes the local queue.

Problem reports («Сообщить о проблеме») are a separate, manual channel: the app builds a zip
locally, shows it in full, and the user sends it by email/Telegram themselves. They never go to
the endpoint below.

## Client behaviour

| | |
|---|---|
| Endpoint | `FENNY_TELEMETRY_URL` (empty in `project.yml`, set in official builds) → Info.plist `FennyTelemetryURL`. Empty, non-https, or a placeholder (`example.com`, `todo`, `localhost`, …) means **not configured: nothing is ever sent**. |
| Method | `POST`, `Content-Type: application/json`, `User-Agent: Fenny`, no cookies, ephemeral session, 30 s timeout |
| Frequency | At most one successful send per 24 h; after a failure, retry after ≥ 1 h. Checked a minute after launch/enabling, then hourly. |
| Success | Any `2xx`. The client then drops what it sent and keeps a copy (`last-payload.json`) that the user can read in Settings. Anything else → kept and retried. |
| Content | Only **finished** local calendar days (never today), plus queued crash reports. Nothing to send → no request. |
| Local queue | `~/Library/Application Support/Fenny/Telemetry/queue.json` (0600). Capped: 30 days, 3 crash reports, 50 distinct error codes per day, 2000 latency samples per day (samples never leave the Mac — only percentiles do). |
| Identity | `install_id`: random UUID v4, created locally, not derived from hardware, user or Apple ID. The user can regenerate it; turning the toggle off and on also makes a new one. |
| QA runs | Snapshot/mock/CLI runs use a scratch folder and never send. |

Never collected: audio, dictated or cleaned text, history, vocabulary, app or window names,
bundle IDs, file paths, user name, host name, serial number, hardware UUID.

## Payload, schema 2

Keys are sorted; dates are ISO-8601 UTC (`2026-11-08T10:00:00Z`).

```json
{
  "schema": 2,
  "install_id": "3f0c8d1e-4c4b-4f36-9a51-5b0d2f6f7a10",
  "sent_at": "2026-11-09T09:12:44Z",
  "app_version": "0.1.0",
  "app_build": "1",
  "macos_major": 15,
  "chip_family": "M2",
  "interface_language": "ru",
  "model_id": "mlx-community/whisper-large-v3-turbo-8bit",
  "days": [
    {
      "date": "2026-11-08",
      "dictations": 42,
      "words": 1310,
      "speech_seconds": 512.4,
      "hold": 30,
      "hands_free": 12,
      "cancels": 3,
      "errors": { "download.noNetwork": 1, "insert.targetChanged": 2 },
      "languages": { "ru": 35, "en": 6, "es": 0, "de": 0, "fr": 0, "pt": 0, "other": 1 },
      "latency_ms": { "median": 420, "p90": 910 }
    }
  ],
  "crashes": [
    {
      "file_name": "Fenny-2026-11-08-094050.ips",
      "captured_at": "2026-11-08T08:40:50Z",
      "report": "{\"app_name\":\"Fenny\", … sanitized .ips text …}"
    }
  ]
}
```

### Top level

| Field | Type | Notes |
|---|---|---|
| `schema` | int | `2` (2 added `es`/`de`/`fr`/`pt` to `languages`). Bump on any wire change (`TelemetryPayload.currentSchema`). |
| `install_id` | string | Lowercase UUID. |
| `sent_at` | string | Client clock at send time. |
| `app_version`, `app_build` | string | `CFBundleShortVersionString`, `CFBundleVersion`. |
| `macos_major` | int | e.g. `15`. Minor/patch are not sent. |
| `chip_family` | string | `M1`…`M5`, `Intel`, `unknown`. Pro/Max/Ultra suffix dropped on purpose. |
| `interface_language` | string | `ru` / `en` (UI language in use). |
| `model_id` | string | Speech model id, or `none`. |
| `days` | array | 0–30 day objects, oldest first. |
| `crashes` | array | 0–3 crash objects. |

### Day object

| Field | Type | Notes |
|---|---|---|
| `date` | string | `yyyy-MM-dd`, the user's local calendar day. |
| `dictations` | int | Dictations that produced text. |
| `words` | int | Words in the final text (counted on the Mac). |
| `speech_seconds` | number | Recorded audio, 0.1 s precision. |
| `hold`, `hands_free` | int | Dictations by mode (`hands_free` = the recording was locked at any point). `hold + hands_free == dictations`. |
| `cancels` | int | Esc / chord cancels of a running dictation. |
| `errors` | object | Error code → count. Codes are type/case names, never messages (see below). |
| `languages` | object | Counts of Whisper's detected language: `ru`, `en`, `es`, `de`, `fr`, `pt` (the languages Fenny supports) and `other`. Schema 1 sent only `ru`, `en`, `other`. |
| `latency_ms` | object \| absent | Key released → text inserted: `median`, `p90` (nearest rank). Absent when no dictation that day. |

Error code families (open set; a backend should store unknown codes as-is):

- `download.noNetwork`, `download.serverUnreachable`, `download.serverError.<http status|0>`,
  `download.checksumMismatch`, `download.diskFull`, `download.other.<code>`
- `insert.targetChanged`, `insert.failed.<Type.case>`
- `prepare.<Type.case>` — the model failed to load
- `<Type>.<case>` — a dictation pipeline error, e.g. `RecorderError.noInputDevice`
- `URLError.<code>`, `<NSErrorDomain>.<code>`

### Crash object

Crash reports come from macOS and also contain the exact macOS build and the Mac model.

| Field | Type | Notes |
|---|---|---|
| `file_name` | string | The `.ips` file name (`Fenny-YYYY-MM-DD-HHMMSS.ips`). Use it to deduplicate. |
| `captured_at` | string | File modification time. |
| `report` | string | Full `.ips` text, sanitized: home path → `~`, `/Users/<name>` → `/Users/USER`, the account name → `USER`, and `deviceIdentifierForVendor`, `crashReporterKey`, `bootSessionUUID`, `sleepWakeUUID`, `userID`, `coalitionID`, `pid`, `parentPid` → `"<redacted>"`. At most 256 KB (then `…[truncated]`). |

Crash reports are queued only if the toggle was on when Fenny noticed the crash (at the next launch).

## Server

- Official builds post to `https://telemetry.fenny.app/v1/stats`. Builds from source have no endpoint and send nothing.
- The server stores no IP address, user agent or headers.
- Retention: daily rows up to 12 months, crash reports up to 90 days.
