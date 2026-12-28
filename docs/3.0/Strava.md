# Sharing runs with Strava

This is a personal, single-athlete connection for the original WHOOP library on this iPhone. Creating an account, publishing activities and consenting to location or heart rate are separate choices. Local recording works without a Strava account, subscription or network.

## Connect once

1. Open **Settings → Strava → Strava API settings**. [Strava's registration guide](https://developers.strava.com/docs/getting-started/) currently requires a subscription to create an API application. A personal app starts with access for its own athlete.
2. Set the authorization callback domain to `localhost`. Enter the client ID and secret directly in NOOP. Keep them out of the repository, screenshots, diagnostic bundles and chat. A distributed build for other athletes would need its own approved registration and a server-side secret. Never bake a shared secret into a phone build.
3. Select **Authorize with Strava**. NOOP opens the installed Strava app when possible, with the system sign-in sheet as fallback. It requests [activity:write](https://developers.strava.com/docs/authentication/) for posting runs and checking upload status. It does not import your Strava feed.
4. Leave **Only Me** selected for a first test. **Auto-post new runs**, **GPS route** and **Heart rate** start off. Selecting **Strava default** removes the per-upload visibility restriction. Your Strava preferences may make that activity public. Uploading a route can disclose where you live or train. Review it before enabling route sharing.
5. Turn on **Auto-post new runs** before starting a new recorded Run or Treadmill run in Train. An outdoor route can contribute recorded distance with GPS sharing off. On the treadmill enter the console distance when finishing, or choose to share recorded heart rate. With no distance or approved measurements, NOOP keeps the run locally and explains the missing data.

## What gets sent

NOOP sends Strava a [FIT upload](https://developers.strava.com/docs/uploads/) with an opaque run ID, sport, elapsed time, active periods, timestamps and recorded distance. It includes individual heart readings or outdoor coordinates only with separate grants. Heart rate uses the recorded chart samples, about ten seconds apart while connected. Short peaks may be absent and Strava’s average may differ from NOOP’s full-session average. Treadmill uploads never include a route. Titles, notes, WHOOP identifiers, sleep, scores, Journal and Coach stay out. The default [upload request](https://developers.strava.com/docs/reference/#api-Uploads-createUpload) sets `visibility=only_me`. Confirm the resulting activity in Strava before relying on visibility on a real account.

Only a new local recording can enter the queue, in the same transaction as its first save. Reopening, importing, editing, restoring, manually entering or replaying a workout cannot create a second job. Later choices cannot widen an earlier run. Restricted fields are checked again immediately before transfer. A backup, another device and a different WHOOP history cannot reuse the link.

## Pending runs and recovery

- **Waiting for network or retry** means the workout is already safe in Train. An [iOS background upload](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background) can continue after the screen locks. iOS controls timing. Reopening NOOP lets it check receipts after a force quit or a long offline period.
- **Processing** means Strava has issued an upload ID. NOOP checks that same ticket. No second activity is sent. **Last upload confirmed** is updated only after an activity ID is received.
- **Check Strava** means delivery was uncertain. Search the activity list before sharing manually. NOOP never automatically repeats an ambiguous submission. A confirmed authentication rejection can trigger one token rotation. A second rejection requires the same athlete to sign in again, including after relaunch.
- If a rate limit is reached, NOOP waits for the latest reset or Retry-After across pending runs. Automatic retries stop at seven days from the run start. NOOP still honors a saved confirmation after that deadline. For an unconfirmed ticket, check Strava before sharing manually. The original workout remains available in Train.
- A damaged job cannot authorize a file. The queue identifies the issue, isolates that job and allows other valid jobs to continue. Turning off auto-post clears pending jobs, including unreadable ones. An unreadable registration requires explicit removal. A temporarily locked Keychain requires unlocking the phone.
- **Disconnect Strava** cancels local work and removes saved credentials, then tries to revoke access. When offline, also revoke access under [My Apps](https://www.strava.com/settings/apps). Stopping, switching histories, deleting a local workout or canceling an upload cannot recall bytes already received by Strava. Manage posted activities in Strava.

## Engineering and acceptance

The installation-bound Keychain entry uses AfterFirstUnlockThisDeviceOnly. A fresh nonce and exact callback `com.eastonplace.noop://localhost/strava` tie replies to a pending sign-in. The transfer directory is excluded from backup. Task descriptions contain two random IDs. Files use protection until first unlock. Receipts keep the outcome and ticket only. Access tokens do not enter the stored FIT body or workout library.

Exercise RunSharingTests, StravaAuthTests, StravaUploadTests, StravaDeliveryTests, SharingTests and TreadmillTests. The tests use synthetic data, a temporary store, isolated transport and mock credentials. They do not establish acceptance by Strava.

On a separately authorized test account and iPhone, verify app-installed and web callbacks, cancel, denied scope, one private treadmill run with distance only, an outdoor run with no route, a separate opt-in route, lock and relaunch while offline, and revocation. Check final visibility, one activity per run, elapsed and moving time, distance, absent fields, and actual retry behavior. Avoid using a home route or exposing screenshots of credentials. See [Strava developer policy](https://www.strava.com/legal/api_policy) and [API agreement](https://www.strava.com/legal/api) before any wider release.

### Build 261

The registration link and the unmodified [Strava button and compatibility mark](https://developers.strava.com/guidelines/) are part of Settings. Strava documents a client secret for both the authorization-code exchange and refresh. A shared registration would remove per-athlete entry but requires server-side secret handling and appropriate athlete access. No credentials or server are bundled.
