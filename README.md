# Navora Map

Flutter app for maps, route planning, live room chat, driving history, and Navora AI.

Map search supports category and distance filters. Up to five recent searches can sync to the signed-in account; search-history saving can be disabled and stored entries can be deleted from the search privacy controls. Voice guidance can be switched on or off during navigation, and the setting is remembered on the device.

## Local Development

Requirements: Flutter/Dart from `pubspec.yaml`, Node.js for Firestore rule tests, and Java 17 or newer for the local Firestore emulator. Java 21 is recommended for current Firebase CLI releases.

```powershell
flutter pub get
flutter run
```

The app uses the Firebase project configured in `lib/firebase_options.dart` and the Android/iOS platform configuration files. Native Maps SDK keys should be restricted to the app identity and the corresponding Maps SDK. Places and Routes REST calls use the App Check-enforced `proxyGoogleMaps` callable and a server-side key stored in Firebase Secret Manager. Before deploying the callable, set `GOOGLE_MAPS_SERVER_API_KEY` with `firebase functions:secrets:set GOOGLE_MAPS_SERVER_API_KEY`; restrict that key to Places API (New) and Routes API and configure suitable quotas and billing alerts. Do not pass this server key through Dart defines or commit it to source control.

### Maps SDK keys

Keep the Android and iOS Maps SDK keys out of Git. For local builds, set
`googleMapsAndroidApiKey` in the ignored `android/local.properties` file and
`GOOGLE_MAPS_IOS_API_KEY` in the ignored `ios/Flutter/Local.xcconfig` file.
Restrict each key to its platform app identity and Maps SDK.

For Codemagic iOS builds, add `GOOGLE_MAPS_IOS_API_KEY` as a secure environment
variable and use a post-clone script to write it to
`ios/Flutter/Local.xcconfig` before building. Do not add the Places/Routes
server key to Codemagic or the mobile app; keep it in Firebase Secret Manager.

## Tests

```powershell
flutter analyze
flutter test
npm ci
npm ci --prefix functions
npm test --prefix functions
npm run test:migration
npm run test:migration:emulator
npm run test:rules
```

The Firebase emulator tests require Java 17 or newer (Java 21 recommended). They run against local demo projects and do not deploy rules or access the configured production project. GitHub Actions runs these checks on pushes and pull requests to `main`.

## Firestore Rooms

New rooms use schema version 2:

- `chat_room_listings/{roomId}` contains discovery-safe room metadata only.
- `chat_rooms/{roomId}` contains membership and private room metadata, without plaintext passwords or embedded messages.
- `chat_rooms/{roomId}/private/access` stores the salted PBKDF2 password verifier and is owner-readable only.
- `chat_rooms/{roomId}/members/{uid}` proves membership.
- `chat_rooms/{roomId}/messages/{messageId}` stores append-only message documents.

**Do not deploy the current rules until existing production rooms have been migrated.** Legacy room documents contain plaintext passwords and embedded message arrays. Migrate their metadata, hash each password with a new random salt, copy messages and member records to subcollections, create safe listing documents, verify the result, and only then deploy the rules. Never copy plaintext passwords into the new documents or logs.

The room migration tool defaults to a read-only dry run. It requires an explicit project ID and Application Default Credentials with Firestore read access. Reports contain room IDs, statuses, issue codes, non-sensitive warnings, and write counts; the tool never prints passwords, hashes, messages, or room names. The tool does not create a backup.

```powershell
# Authenticate in a trusted operator environment.
gcloud auth application-default login

# Confirm the weekly schedule and wait for a completed backup before migration.
gcloud firestore backups schedules list --database='(default)' --project=navoramapa
gcloud firestore backups list --location=eur3 --project=navoramapa --format='table(name,database,state,expireTime)'

# Preview only after a completed backup is available.
npm run migrate:rooms -- --project navoramapa

# Apply only after verifying the backup can be restored and reviewing the dry-run report.
npm run migrate:rooms -- --project navoramapa --apply --backup-confirmed
```

The apply mode uses one atomic batch per room, skips schema-v2 rooms and rooms with partial target data, and verifies migrated owner, salt, member IDs, message IDs, verifier, and document counts. It blocks expired rooms, short or malformed protected-room passwords, malformed fields/messages, invalid protection/member/location data, and rooms whose migration would exceed Firestore's 500-write batch limit. Blocked rooms need manual review/password reset. The script does not create backups or deploy security rules.

## Property Listings

Published property listings (`status: active`) are readable by signed-in and signed-out map visitors. Pending listings remain restricted to their owner and administrators. Only publish listing fields and photos intended for public viewing.

Daily AI and chat-room usage limits are uniform for all regular accounts: three of each per Istanbul calendar day. Legacy `is_pro` and `plan` profile values are ignored and do not change these limits.

Room documents and listing documents expire after 24 hours. The scheduled `cleanupExpiredChatData` function runs hourly, recursively deleting expired rooms and their `messages`, `members`, and `private` subcollections, plus expired discovery listings. It also deletes general chat messages older than 30 days and user driving/route history after each record's `expires_at`. Deploy the function before relying on these retention periods.

## Account Deletion

The profile's **Hesabımı sil** action calls the `deleteAccount` Firebase callable and requires recent authentication. It removes private profile data, public profiles/routes, owned listings and reports, community reviews, listing views, moderation state, and user-scoped Storage files before deleting the Firebase Auth account. In shared listing conversations it removes the deleted user's messages and identifiers, transfers the other participant's messages to a new anonymous conversation, and closes that conversation to further messages. Security/moderation records and managed backups follow their configured retention periods. The operation is retryable if cleanup fails partway through.

The backend is deployed in `europe-west1`. The Firebase project uses the Blaze billing plan; monitor Functions, Scheduler, Firestore and Storage usage in Google Cloud Billing.

```powershell
npm ci --prefix functions
npm test --prefix functions
firebase deploy --only functions:deleteAccount --project navoramapa
```

## Chat Moderation

The current client sends public and room messages through `sendChatMessage`, which enforces a shared per-user limit of one message every three seconds and ten messages per minute. Firestore create triggers also check direct writes during the staged migration period, removing messages from muted users or messages over the rate limit. Administrator moderation requires the Firebase Auth `admin: true` custom claim. From the report queue, admins can dismiss a report, delete its message, or mute the author for one hour. Admin actions are recorded without message text and expire after 90 days.

The local Firestore rules deny direct client message creation. Do not deploy those rules until legacy production chat rooms have a verified backup and completed migration; server callables and message triggers are deployed independently of that rules migration.

```powershell
npm test --prefix functions
firebase deploy --only functions:sendChatMessage,functions:reviewChatMessageReport,functions:getChatAdminActions,functions:moderatePublicChatMessage,functions:moderateRoomChatMessage,functions:cleanupExpiredChatData --project navoramapa
```

## Crash Reports and Backups

Android and iOS release builds send fatal Flutter/framework errors to Firebase Crashlytics. Debug builds do not collect reports. Verify Crashlytics is enabled in the Firebase console before release. iOS dSYM symbol upload and physical-device validation require macOS/Xcode.

The production Firestore database `navoramapa/(default)` in `eur3` has a managed backup schedule: weekly on Sunday (UTC), with 30-day retention. Managed backups can incur storage charges. As of 2026-11-17, two backups were in `READY` state; restoreability has not yet been verified. Before any production migration or Firestore rules deployment, restore a backup to a separate database and verify the restored data. The room migration dry run on 2026-11-17 found no documents in `chat_rooms`, so no room migration writes were needed. Firestore backups do not include Firebase Security Rules or TTL policies; keep rules and index definitions versioned separately.

## Important Limitations

- Authenticated room and AI requests reserve quotas through Cloud Functions; regular accounts share limits of three AI queries and three room creations per Istanbul calendar day. Administrators can bypass the room-creation limit. Room creation also requires a server-issued reservation in Firestore rules. Legacy plan claims and profile fields do not change these limits.
- Point balances and redemptions are server-managed. Completed GPS drive records award idempotent points, capped at 100 per Istanbul calendar day. Legacy local balances and unversioned ledger entries are intentionally not trusted or migrated. City-visit awards are not active because the app has no server-verifiable location proof.
- Protected-room admission uses an App Check-enforced callable, salted PBKDF2 verifiers, and a per-account/per-room lock after five failed attempts in a 15-minute window. `joinChatRoom` is deployed; verify Play Integrity and Apple App Attest/DeviceCheck registrations and enforcement in Firebase App Check before release.
- General chat reset runs through the `clearPublicChat` callable, which verifies the Firebase Auth `admin: true` custom claim and deletes messages in server-side batches. Deploy the callable before using the updated reset action.
- A draft public privacy policy is hosted at `https://caanxw.github.io/navora/#privacy-policy`. The custom domain `navoramap.com` is separate and must be connected and verified before it can be used. Public release remains blocked until the privacy notice, international data-transfer basis, retention and consent flow are legally reviewed and the store privacy disclosures are completed. The policy does not replace Google Play/App Store privacy declarations.
- Firestore and Storage rules currently pass the local emulator suites, and the room migration passes both unit and emulator tests. Production rules must not be deployed until legacy production rooms have a verified backup, migration dry-run review, and completed migration; no production data has been changed by local tests.
- The installed Temurin JDK 17 can run the current emulator tests, but Firebase CLI warns that Java 21 will be required by a future CLI major version. Use JDK 21 for future emulator/toolchain upgrades.
