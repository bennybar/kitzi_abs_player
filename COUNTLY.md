# Countly analytics for Kitzi

Kitzi can send its usage analytics and crash reports to the self-hosted Countly
at **https://countly.ibarak.org**, the same server Ilay uses. This replaces
Aptabase (`data/Analytics.kt`, key `A-US-4608344463`).

| | |
|---|---|
| Server | `https://countly.ibarak.org` |
| App key | `5ece4504dbedde89be95a4e45d27084946507ebd` |
| Write endpoint | `POST /i` (one request) or `POST /i/bulk` (a batch) |
| Dashboard | https://countly.ibarak.org (Countly Lite 25.03) |

The app key isn't a secret: it ships inside the app and only allows writing
data for this app. Kitzi has its own Countly app, so its data never mixes with Ilay's.

## How to send: plain HTTP, no Countly SDK

Don't add the Countly SDK. Exodus Privacy lists it as a tracker, and F-Droid,
IzzyOnDroid and Play's data-safety review flag it. Kitzi already has
OkHttp 4.12 (Android) and URLSession (iOS), which is all this needs.

Every request carries:

| Param | Value |
|---|---|
| `app_key` | the key above |
| `device_id` | a random UUID created on first launch and stored; never the ABS user or server |
| `timestamp` | ms since epoch |
| `hour`, `dow`, `tz` | local hour (0–23), day of week (0 = Sunday), UTC offset in minutes |
| `sdk_name`, `sdk_version` | e.g. `kitzi-android` / the app version |
| `country_code` | the phone's region, e.g. `IL` (country only) |
| `ip_address` | always `0.0.0.0`: Countly geolocates this instead of the connection's IP, so no city, region or coordinates are stored (don't send `location=`: that also wipes the country) |

**Sessions**
- `begin_session=1` with `metrics` (URL-encoded JSON):
  `{"_os":"Android","_os_version":"15","_app_version":"2.0.402","_device":"Pixel 9","_resolution":"1080x2400","_locale":"en_US"}`
- Every ~60 s while open: `session_duration=<seconds since the last one>`
- When the app goes to the background: `end_session=1&session_duration=<seconds>`

**Events**: `events=[{"key":"app_open","count":1,"segmentation":{...},"dur":0}]`
(JSON array, URL-encoded). Use `dur` (seconds) for timings and `sum` for amounts.

**Screen views**: `[CLY]_view` with segmentation
`{"name":"Player","visit":1,"segment":"Android","start":1}` (`start` only on
the first view of a session). Send `dur` when the user leaves the screen.

**Crashes**: `crash=` with URL-encoded JSON:
`{"_os":"Android","_os_version":"15","_app_version":"2.0.402","_device":"Pixel 9",
"_error":"<stack trace>","_name":"<exception class: message>","_nonfatal":false,
"_run":<seconds since launch>,"_custom":{"build":"…"}}`
- **Android:** a default uncaught-exception handler (chain to the previous one)
  writes the report to a file. It's sent on the next launch.
- **iOS / watch:** MetricKit `MXCrashDiagnostic` payloads, plus an
  `NSSetUncaughtExceptionHandler` that writes a file, sent on the next launch.
  Symbolication is Enterprise-only, so match addresses against the dSYM yourself.
- **Caught but unexpected errors:** the same request with `"_nonfatal":true`.

**Batching**
- Keep a queue on disk: capped, dropping the oldest when full.
- Send it as `POST /i/bulk` with `requests=[{...},{...}]` (each item holds the
  params above, plus its own `timestamp`).
- Flush every ~60 s, when going to the background, and at launch.
- Keep the queue when offline or when the server errors, and retry later.
- A request was accepted when the server replies `{"result":"Success"}`.

**Opt-out**
- Keep Kitzi's analytics switch (if it has none, add one).
- Off means nothing is sent, crashes included, and the queue is cleared.

Quick test from a laptop. It shows up in the dashboard as a test device, so delete it afterwards.
```
curl "https://countly.ibarak.org/i?app_key=5ece4504dbedde89be95a4e45d27084946507ebd&device_id=test-kitzi&begin_session=1&ip_address=0.0.0.0&country_code=IL"
```

## What to send (same choices as Ilay)

- **Sessions:** start, duration and end, plus the metrics above.
- **Crashes:** fatal, and unexpected non-fatal ones.
- **Errors**, as events, capped to a few per kind per session:
  - **ABS API failures:** segmentation `{endpoint: path template with ids stripped, e.g. /api/items/{id}/play, status}`.
  - **Playback and download failures:** `{kind, status}`.
- **Screen views:** screen names only (Library, Player, Downloads, Settings, …).
- **Performance**, as events with `dur`:
  - cold start
  - time until the library shows
  - time until playback starts after pressing play
- **Existing Aptabase events:** keep their names (`app_open`, `screen_view` → use
  `[CLY]_view` instead, …).

**Never send:**
- the ABS server address, usernames or user ids
- book titles, authors, ids or file names
- search terms or IP-based location

Extra guard: in the dashboard, Settings › API › turn off "Track city data".

Note: today's `logBookPlay(bookId, bookTitle)` sends the book's title and id.
Drop those fields and keep only things like `{media: "audio", source: "stream"/"download"}`.

## Privacy policy (`privacy_policy.txt`)

The analytics paragraph has to change. It currently names Aptabase and says
"no crash-reporting services". Suggested wording:

> The App sends anonymous usage statistics and crash reports to a server run by
> the developer (countly.ibarak.org). They include the app and system version, the
> device model, the screens used, how long things take to load, errors, and the
> country set on your phone. They carry no account information, no server
> address, no book titles and no IP-based location; each install is identified
> only by a random id. You can turn this off in Settings.

Also update the Play Console data-safety form: "App activity", "App info and
performance: crash logs, diagnostics" and "Device or other IDs" (the random install id).

## Server side (for reference)

- **Where it runs:** one pod, `countly`, in the `flask` namespace. The API is on
  port 3001 and the dashboard on 6001.
- **Data:** stored in the in-cluster MongoDB (`mongodb-service.mongodb`).
- **Setup files:** `Guides/countly/` (countly.yaml, COUNTLY-PLAN.md) and the
  kgateway route `flask-countly-ibarak-org`.
