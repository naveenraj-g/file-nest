# FileNest SDK for Dart & Flutter

Upload files to [FileNest](https://filenest.io) from mobile apps, with progress, cancellation and resumable large-file uploads — **without ever putting an API key in your app**.

- Pure Dart (no Flutter dependency) on top of [`package:http`](https://pub.dev/packages/http) — works in Flutter (iOS / Android / desktop), Dart CLI and tests.
- Short-lived **upload tokens** with automatic refresh, single-flight fetching and one transparent retry on `401`.
- Single presigned upload for small files, **automatic multipart** for large ones, **resumable** across app restarts.
- Streams from disk — a 2 GB video is never loaded into memory.
- Typed, `sealed` exception hierarchy; observer hooks for your own analytics / crash reporting.

> **Status:** `0.1.0`. This SDK is *client-side only*. Operations that need server privileges (delete, download links, webhooks, minting tokens) belong in [`@filenest-fs/node`](../node) or the Python SDK on your backend — see [What the SDK can and cannot do](#what-the-sdk-can-and-cannot-do).

---

## Table of contents

1. [The security model (read this first)](#1-the-security-model-read-this-first)
2. [Installation](#2-installation)
3. [Quick start](#3-quick-start)
4. [Step 1 — build the token endpoint on your backend](#4-step-1--build-the-token-endpoint-on-your-backend)
5. [Step 2 — connect the app](#5-step-2--connect-the-app)
6. [Uploading](#6-uploading)
7. [Resumable uploads](#7-resumable-uploads)
8. [Reading files](#8-reading-files)
9. [Error handling](#9-error-handling)
10. [Observability](#10-observability)
11. [Configuration reference](#11-configuration-reference)
12. [Hardening checklist](#12-hardening-checklist)
13. [What the SDK can and cannot do](#what-the-sdk-can-and-cannot-do)
14. [Local development](#14-local-development)
15. [Troubleshooting](#15-troubleshooting)
16. [API reference summary](#16-api-reference-summary)
17. [Testing & contributing](#17-testing--contributing)

---

## 1. The security model (read this first)

A mobile app binary can be decompiled, and a device can be rooted or proxied. **Anything you ship inside the app is public.** So:

| Credential | Where it lives | In the app? |
|---|---|---|
| `fn_live_…` / `fn_test_…` API key, `fn_sa_…` service account | Your backend only | **Never** |
| `fn_upload_token_…` | Minted per user/session by your backend, valid minutes–hours | Yes, in memory only |
| Project ID | App config | Yes — it is an identifier, not a secret |

```
┌──────────────┐  1. "give me an upload token"       ┌────────────────────┐
│ Flutter app  │ ───────────────────────────────────▶│  YOUR backend      │
│ (no secrets) │   (authenticated as the app's user) │  holds fn_live_ key│
│              │◀─────────────────────────────────── │                    │
│              │  2. { token, expiresAt }            └─────────┬──────────┘
│              │                                               │ POST /v1/projects/{id}/upload-tokens
│              │  3. upload with the short-lived token         ▼
│              │ ───────────────────────────────────▶  FileNest API  ──▶ your storage
└──────────────┘
```

An upload token is constrained **server-side**, when your backend creates it:

- `maxSize`, `allowedMimeTypes`, `maxFiles`
- a target `folderId`, default `tags` and `metadata`
- `ownerUserId` / `ownerOrgId` — stamped onto every file and **not overridable by the app**
- an expiry (60 s – 24 h)

So even if someone extracts a token from your app, uploads are bounded to "a few allowed files for the next few minutes as one user".

> ⚠️ **Read access is broader than write access.** Upload tokens also carry `files:read`, and the FileNest backend currently scopes reads to the **project**, not to `ownerUserId`. A token can therefore `get`/`list` *any* file in its project, including other end-users' files. If your project stores files for multiple end-users, **do not rely on `files.get` / `files.list` in the app for per-user isolation** — list files from your own backend (filtered by your own ownership rules) and hand the app only the ids/URLs it may see. Treat the `fn.files.get/list` methods as safe only for single-tenant projects, or until the backend filters reads by token owner.

The SDK enforces this design:

- There is **no `apiKey` parameter**. The only credential input is a `tokenProvider` callback.
- If the provider returns a `fn_live_`, `fn_test_` or `fn_sa_` key, or anything not starting with `fn_upload_token_`, the SDK throws `InvalidCredentialException` before using it.
- Tokens are held in memory only; `toString()` of a token is redacted; observer callbacks and exception messages never include tokens or presigned URLs.
- `baseUrl` must be `https` (loopback / Android-emulator hosts excepted), and the SDK refuses to PUT to a non-HTTPS storage URL.

## 2. Installation

```yaml
# pubspec.yaml
dependencies:
  filenest_fs: ^0.1.0
```

```bash
dart pub get        # or: flutter pub get
```

Requires Dart `>=3.3.0`.

Until it is published on pub.dev, depend on it by path or git:

```yaml
dependencies:
  filenest_fs:
    path: ../file-nest/sdks/dart
```

## 3. Quick start

```dart
import 'package:filenest_fs/filenest_fs.dart';
import 'package:filenest_fs/io.dart'; // dart:io helpers (not for Flutter web)

final fn = FileNestClient(
  projectId: 'proj_123', // from your FileNest console
  tokenProvider: httpTokenProvider(
    Uri.parse('https://api.myapp.com/filenest-token'), // YOUR backend
    headers: () async => {'Authorization': 'Bearer ${await auth.accessToken()}'},
  ),
);

final source = await uploadSourceFromFile(File(pickedPath));
final file = await fn.files.upload(
  source,
  tags: ['avatar'],
  onProgress: (p) => print('${p.percentage}%'),
);
print(file.id);
```

That is the whole client. The rest of this guide explains the backend half and each feature.

## 4. Step 1 — build the token endpoint on your backend

Your backend authenticates the app user (however you already do), then asks FileNest for a constrained token using the **server-side** SDK. The endpoint must return JSON `{ "token": "...", "expiresAt": "<ISO-8601>" }` (`expires_at` also accepted).

### Node.js (Express) with `@filenest-fs/node`

```ts
import express from "express";
import { FileNest } from "@filenest-fs/node";

const fn = new FileNest({
  apiKey: process.env.FILENEST_API_KEY!, // fn_live_… — server only!
  projectId: process.env.FILENEST_PROJECT_ID!,
});

const app = express();

app.post("/filenest-token", requireAuthenticatedUser, async (req, res) => {
  const user = req.user; // from YOUR auth middleware

  const { token, expiresAt } = await fn.uploadTokens.create({
    expiresIn: 900,                          // 15 min
    maxSize: 25 * 1024 * 1024,               // 25 MB per file
    allowedMimeTypes: ["image/*", "application/pdf"],
    maxFiles: 10,
    ownerUserId: user.id,                    // stamped on every file, app can't override
    tags: ["mobile"],
  });

  res.json({ token, expiresAt });
});
```

### Python (FastAPI) with the `filenest` package

```python
from fastapi import Depends, FastAPI
from filenest import FileNest

fn = FileNest(api_key=settings.FILENEST_API_KEY, project_id=settings.FILENEST_PROJECT_ID)
app = FastAPI()

@app.post("/filenest-token")
def filenest_token(user=Depends(current_user)):
    t = fn.upload_tokens.create(
        expires_in=900,
        max_size=25 * 1024 * 1024,
        allowed_mime_types=["image/*", "application/pdf"],
        max_files=10,
        owner_user_id=user.id,
    )
    return {"token": t.token, "expiresAt": t.expires_at.isoformat()}
```

### Rules for this endpoint

1. **Authenticate the caller.** An open token endpoint is an open upload endpoint.
2. **Rate-limit it per user** and cap the scopes/limits you grant.
3. **Keep tokens short-lived** (5–60 min). The SDK refreshes automatically 60 s before expiry.
4. For the strongest protection against non-app clients minting tokens, require **app attestation** (Play Integrity on Android, App Attest on iOS) on this endpoint.
5. Never log the returned token.

## 5. Step 2 — connect the app

### Using `httpTokenProvider` (recommended)

```dart
final fn = FileNestClient(
  projectId: const String.fromEnvironment('FILENEST_PROJECT_ID'),
  tokenProvider: httpTokenProvider(
    Uri.parse('https://api.myapp.com/filenest-token'),
    headers: () async => {'Authorization': 'Bearer ${await session.idToken()}'},
  ),
);
```

`headers` is called on every fetch, so it always carries the user's *current* session credential. The endpoint must be `https` (loopback allowed in development).

### Writing your own provider

Use this if you fetch tokens with `dio`, gRPC, Firebase callable functions, etc.:

```dart
FileNestClient(
  projectId: 'proj_123',
  tokenProvider: () async {
    final json = await myApi.post('/filenest-token'); // Map<String, dynamic>
    return FileNestToken.fromJson(json);
  },
);
```

### Sign-out

```dart
await auth.signOut();
fn.clearToken(); // next request fetches a token for whoever signs in next
```

Call `fn.close()` when you are done with the client (only closes an HTTP client the SDK created).

## 6. Uploading

### Choosing the source — `UploadSource`

| Source | How |
|---|---|
| A file on disk | `await uploadSourceFromFile(File(path))` (from `package:filenest_fs/io.dart`) — streamed |
| Bytes in memory | `UploadSource.bytes(bytes, filename: 'a.png')` |
| `image_picker` `XFile` | see below |
| `file_picker` `PlatformFile` | see below |
| Anything random-access | `UploadSource.fromStream(filename:, length:, openRead: (start, end) => …)` |

`mimeType` is guessed from the extension when omitted (`jpg`, `png`, `heic`, `pdf`, `mp4`, …, else `application/octet-stream`). Pass it explicitly when you know it — your token's `allowedMimeTypes` is checked against it.

**`image_picker`:**

```dart
final xfile = await ImagePicker().pickImage(source: ImageSource.gallery);
if (xfile == null) return;

final source = UploadSource.fromStream(
  filename: xfile.name,
  length: await xfile.length(),
  mimeType: xfile.mimeType,
  openRead: (start, end) => xfile.openRead(start, end),
);
```

**`file_picker`** (`withData: false`, use the path):

```dart
final result = await FilePicker.platform.pickFiles();
final f = result?.files.single;
if (f?.path == null) return;
final source = await uploadSourceFromFile(File(f!.path!));
```

### Upload and track progress

```dart
final cancel = CancelToken();

try {
  final file = await fn.files.upload(
    source,
    folderId: 'fld_123',               // optional; the token may already pin a folder
    tags: ['receipt'],
    metadata: {'orderId': 'A-1042'},
    cancelToken: cancel,
    onProgress: (p) {
      setState(() => _progress = p.fraction); // 0.0–1.0 → LinearProgressIndicator
    },
  );
  print('stored ${file.id}, status ${file.status.name}');
} on UploadCancelledException {
  // user tapped cancel
} on FileNestException catch (e) {
  showError(e.message);
}

// elsewhere, e.g. a Cancel button:
cancel.cancel();
```

`UploadProgress` has `bytesUploaded`, `totalBytes`, `fraction`, `percentage`, and `chunkNumber` / `totalChunks` for multipart.

### What happens under the hood

| File size | Flow |
|---|---|
| `< 5 MiB` (`multipartThreshold`) | `POST /files/upload` → `PUT` bytes to the presigned URL → `POST /files/{id}/confirm` → `GET /files/{id}` |
| `≥ 5 MiB` | multipart: start → per part: fresh presigned URL → `PUT` (8 MiB parts) → complete → `GET` |

The bytes go **directly to storage**; the FileNest token is never sent to the storage host. Failed part uploads are retried (with a fresh URL) before the error is surfaced.

After `upload` returns, the file's `status` is typically `processing` — virus scan / MIME validation run in the background. A file is usable once it is `ready`; `quarantined` means it was blocked.

### Cancellation semantics

`cancel.cancel()` stops sending bytes and makes the call throw `UploadCancelledException`. A cancelled **multipart** upload leaves its server session intact so you can `resume` it, or `fn.uploads.abort(session.uploadId)` to discard it.

## 7. Resumable uploads

Mobile uploads get interrupted: app killed, network lost, phone locked. For large files, persist the `UploadSession` after each part and resume later. The session contains only ids, sizes and part ETags — **no credentials**.

```dart
// 1) Upload and persist progress
await fn.files.upload(
  source,
  onSessionUpdate: (session) async {
    // called after the session is created and after every completed part
    await prefs.setString('upload:${source.filename}', jsonEncode(session.toJson()));
  },
);

// 2) Later (e.g. next app launch): restore and resume
final saved = prefs.getString('upload:${source.filename}');
if (saved != null) {
  final session = UploadSession.fromJson(jsonDecode(saved) as Map<String, Object?>);
  try {
    final file = await fn.uploads.resume(session, source, onProgress: showProgress);
    await prefs.remove('upload:${source.filename}');
  } on ArgumentError {
    // The file changed since the session was created — start over.
    await fn.uploads.abort(session.uploadId);
  }
}
```

Or drive it explicitly:

```dart
final session = await fn.uploads.create(source);          // start a session
final file    = await fn.uploads.resume(session, source); // upload missing parts + complete
await fn.uploads.abort(session.uploadId);                 // or discard
```

Notes:

- `resume` skips parts already recorded in the session; progress starts from what was already uploaded.
- The backend has no "list parts" endpoint, so **your persisted session is the source of truth**. If you lose it, abort and start over.
- Incomplete multipart sessions expire according to your storage bucket's lifecycle rules.
- Prefer `shared_preferences` or a database for the session JSON; it is not secret.

## 8. Reading files

Upload tokens carry `files:upload` and `files:read`, so the app can fetch metadata and list files **in the project the token was issued for**. Read the warning in [§1](#1-the-security-model-read-this-first) first: reads are project-wide, not per-user.

```dart
final file = await fn.files.get('file_abc');

final page = await fn.files.list(
  folderId: 'fld_123',
  query: 'invoice',           // filename substring
  tags: ['receipt', '2030'],  // must have ALL tags
  category: 'image',
  status: 'ready',
  limit: 25,
);
for (final f in page.items) { … }
if (page.hasMore) {
  final next = await fn.files.list(cursor: page.nextCursor); // keyset pagination
}

// Walk everything lazily:
await for (final f in fn.files.iterate(tags: ['mobile'])) { … }
```

`FileRecord` fields: `id`, `organizationId`, `projectId`, `filename`, `contentType`, `sizeBytes`, `status` (`FileStatus`), `storageKey`, `folderId`, `category`, `versionCount`, `tags`, `metadata`, `createdAt`, `updatedAt`.

> If you need to *display* or *download* a file in the app, have your backend return a short-lived presigned download URL (`fn.files.getDownloadUrl(id)` in the Node SDK) and load that URL with your image/video widget.

## 9. Error handling

Every SDK failure is a `FileNestException`. The hierarchy is `sealed`, so `switch` is checked for exhaustiveness:

```dart
try {
  await fn.files.upload(source);
} on FileNestException catch (e) {
  final message = switch (e) {
    AuthenticationException()      => 'Please sign in again.',
    AuthorizationException()       => 'You are not allowed to do that.',
    FileTooLargeException()        => 'That file is too big.',
    ValidationException(:final errors) => errors.map((x) => x.message).join('\n'),
    RateLimitException(:final retryAfter) => 'Slow down — retry in ${retryAfter?.inSeconds ?? 5}s.',
    NetworkException(:final isTimeout)    => isTimeout ? 'Timed out.' : 'No connection.',
    UploadCancelledException()     => 'Cancelled.',
    InvalidCredentialException() || TokenProviderException() => 'Could not authorise the upload.',
    NotFoundException() || ConflictException() || StorageException() || ApiException() => e.message,
  };
}
```

| Exception | When | Typical `statusCode` |
|---|---|---|
| `AuthenticationException` | Token invalid/expired and a refresh did not help | 401 |
| `AuthorizationException` (`requiredScope`) | Token lacks the scope | 403 |
| `NotFoundException` | File / session not found | 404 |
| `ConflictException` (`code`) | e.g. file quarantined | 409 |
| `FileTooLargeException` | Exceeds token/project limit | 413 |
| `ValidationException` (`errors`) | MIME type / metadata rejected | 422 |
| `RateLimitException` (`retryAfter`) | Too many requests | 429 |
| `ApiException` | Other server errors / malformed response | 4xx/5xx |
| `NetworkException` (`isTimeout`) | No connectivity / timeout | — |
| `StorageException` | Presigned PUT rejected; missing ETag | storage's status |
| `UploadCancelledException` | `CancelToken` cancelled | — |
| `TokenProviderException` | Your `tokenProvider` threw or returned bad data | — |
| `InvalidCredentialException` | An API key (not an upload token) was supplied | — |

**Automatic retries:** `GET`/`PUT`/`DELETE` retry on network errors and `5xx`; `POST` retries only on `502/503/504` (the request was not processed). Backoff is exponential with jitter (default base 500 ms, max 3 retries). `429` is surfaced to you rather than retried.

## 10. Observability

Pass a `FileNestObserver` to forward events to your analytics, Crashlytics or Sentry. Observers receive **paths only** — no headers, tokens, query strings or presigned URLs — so it is safe to log everything they give you. A throwing observer can never break an upload.

```dart
class AnalyticsObserver extends FileNestObserver {
  @override
  void onResponse(String method, String path, int status, Duration elapsed) =>
      analytics.timing('filenest.$method', elapsed, tags: {'status': '$status'});

  @override
  void onRetry(String method, String path, int attempt, String reason) =>
      analytics.count('filenest.retry', tags: {'reason': reason});

  @override
  void onError(String method, String path, FileNestException error) =>
      crashlytics.recordError(error, null, reason: 'filenest ${error.code}');

  @override
  void onTokenRefresh(DateTime expiresAt) => analytics.count('filenest.token_refresh');
}

final fn = FileNestClient(…, observer: AnalyticsObserver());
```

The SDK also sends `X-FileNest-SDK: dart/<version>` on every API request so the platform can see which SDK versions are in the field. On the server side, every file written with an upload token is audited with actor `upload_token:<id>`, so abuse can be traced to a specific token and, through `ownerUserId`, to a specific user.

## 11. Configuration reference

```dart
FileNestClient({
  required String projectId,
  required FileNestTokenProvider tokenProvider,
  String baseUrl = 'https://api.filenest.io',
  Duration timeout = const Duration(seconds: 30),        // per API request
  Duration storageTimeout = const Duration(minutes: 10), // per storage PUT (one part / one small file)
  int maxRetries = 3,
  Duration retryBaseDelay = const Duration(milliseconds: 500),
  Duration tokenRefreshBuffer = const Duration(seconds: 60),
  int multipartThreshold = 5 * 1024 * 1024,
  int partSize = 8 * 1024 * 1024,                        // min 5 MiB; raised automatically to stay ≤ 10 000 parts
  bool allowInsecureHttp = false,                        // dev only
  String? apiVersion,                                    // sends FileNest-Version
  FileNestObserver observer = const FileNestObserver(),
  http.Client? httpClient,                               // inject for pinning / proxies / tests
});
```

| Option | Notes |
|---|---|
| `baseUrl` | Must be `https`. `http` is accepted for `localhost`, `127.0.0.1`, `::1`, `10.0.2.2`, or with `allowInsecureHttp: true`. |
| `httpClient` | You own it — the SDK will not close it. Use `IOClient` with a custom `HttpClient` for certificate pinning, or `CronetClient` / `CupertinoClient` for native networking. |
| `tokenRefreshBuffer` | A token within this window of expiry is refreshed *before* the request. |

## 12. Hardening checklist

**Backend (token endpoint)**

- [ ] Endpoint requires an authenticated user; returns `401` otherwise.
- [ ] `ownerUserId` set from the *authenticated* user, never from the request body.
- [ ] `maxSize`, `allowedMimeTypes`, `maxFiles` set to the minimum the feature needs.
- [ ] Token TTL 5–60 minutes.
- [ ] Multi-user project? Don't expose `files.get` / `files.list` to the app — reads are project-wide (see §1).
- [ ] Per-user rate limiting on the endpoint.
- [ ] App attestation (Play Integrity / App Attest) for high-value flows.
- [ ] `fn_live_` key lives in a secret manager / env var, never in the repo or client.

**App**

- [ ] No `fn_live_` / `fn_test_` / `fn_sa_` string anywhere in the app or its build config (the SDK would reject it anyway).
- [ ] `FileNestClient` created once and reused (it caches the token).
- [ ] `clearToken()` called on sign-out.
- [ ] Production builds use `https` URLs only (no `allowInsecureHttp`).
- [ ] If you persist `UploadSession`s, that is fine (no secrets); if you persist tokens yourself, use `flutter_secure_storage`.
- [ ] Optional: certificate pinning via an injected `httpClient`.
- [ ] Don't `print` objects you did not create; exception `toString()` is safe, but your own token endpoint responses are not.

## What the SDK can and cannot do

Upload tokens are issued with the scopes `files:upload` and `files:read` only. The SDK therefore exposes exactly:

| Supported in the app | Needs your backend (server SDK) |
|---|---|
| `files.upload` (single + multipart) | `files.delete`, restore |
| `uploads.create / resume / abort` | `files.getDownloadUrl` / `download` |
| `files.get`, `files.list`, `files.iterate` | tag & metadata updates, versions |
| | folders, search |
| | webhooks, API keys, project settings |
| | `uploadTokens.create` (minting tokens) |

This is deliberate: a leaked token can add files within the token's constraints and read file metadata in the project (see the read-access warning in §1). If you later need an in-app capability from the right-hand column, add a thin endpoint on your backend that performs it with the server SDK after checking the user's permission.

## 14. Local development

Against a local FileNest stack (`just dev`):

```dart
FileNestClient(
  projectId: 'proj_dev',
  baseUrl: 'http://10.0.2.2:8000', // Android emulator → host machine
  // baseUrl: 'http://localhost:8000', // iOS simulator
  tokenProvider: httpTokenProvider(Uri.parse('http://10.0.2.2:3000/filenest-token')),
);
```

- `10.0.2.2` is the Android emulator's alias for the host's `localhost`; both it and `localhost` are allowed over plain `http` automatically.
- Presigned URLs from local MinIO point at `http://localhost:9000`, which an emulator cannot reach. Configure the backend's public storage endpoint to a host the device can resolve (e.g. `http://10.0.2.2:9000`), or use your LAN IP and `allowInsecureHttp: true` on a physical device.
- On iOS release builds, plain-`http` hosts also need an App Transport Security exception — another reason to use `https` outside development.
- On Android 9+, cleartext `http` to non-localhost hosts requires `android:usesCleartextTraffic="true"` (debug manifest only).

## 15. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `InvalidCredentialException: A long-lived FileNest API key…` | Your token endpoint returned the API key (or you passed one). Return the result of `uploadTokens.create`, not the key. |
| `InvalidCredentialException: Unrecognised token format` | The token does not start with `fn_upload_token_`. Check what the endpoint returns. |
| `TokenProviderException: Token endpoint responded with HTTP 401` | Your app session is missing/expired when calling *your* endpoint — fix the `headers` callback. |
| `AuthenticationException` right after a successful token fetch | Token expired (clock skew) or revoked. The SDK already retried once with a fresh token. |
| `AuthorizationException` on `get`/`list` | Token was issued for a different project, or lacks `files:read`. |
| `ValidationException` on upload | MIME type or size outside the token's constraints, or metadata rejected by the project schema. |
| `StorageException: Storage did not return an ETag` | Web/CORS: the bucket must expose the `ETag` response header. Not an issue on iOS/Android. |
| `StorageException: Refusing to upload over insecure http` | The backend returned an `http://` presigned URL. Fix the storage endpoint, or `allowInsecureHttp` for dev. |
| `NetworkException (timeout)` on large files | Raise `storageTimeout`, or lower `partSize` on slow links. |
| Upload "stuck" at a part boundary | Normal on throttled networks; progress is reported as bytes are handed to the OS. |

## 16. API reference summary

```dart
class FileNestClient {
  final String projectId;
  final FilesNamespace files;
  final UploadsNamespace uploads;
  void clearToken();
  void close();
}

class FilesNamespace {
  Future<FileRecord> upload(UploadSource source, {String? folderId,
      Map<String, Object?>? metadata, List<String>? tags,
      ProgressCallback? onProgress, CancelToken? cancelToken,
      SessionCallback? onSessionUpdate});
  Future<FileRecord> get(String fileId);
  Future<ListResponse<FileRecord>> list({String? folderId, String? query,
      List<String>? tags, String? category, String? status,
      DateTime? createdAfter, DateTime? createdBefore, int? minSize, int? maxSize,
      Map<String, Object?>? metadata, int limit = 50, int offset = 0, String? cursor});
  Stream<FileRecord> iterate({…, int pageSize = 50});
}

class UploadsNamespace {
  Future<UploadSession> create(UploadSource source, {String? folderId,
      Map<String, Object?>? metadata, List<String>? tags, int? partSize});
  Future<FileRecord> resume(UploadSession session, UploadSource source,
      {ProgressCallback? onProgress, CancelToken? cancelToken, SessionCallback? onSessionUpdate});
  Future<FileRecord> upload(UploadSource source, {…});   // create + resume
  Future<void> abort(String uploadId);
}

class UploadSource { UploadSource.bytes(…); UploadSource.fromStream(…); }  // + uploadSourceFromFile (io.dart)
class UploadSession { toJson(); UploadSession.fromJson(…); }
class UploadProgress { bytesUploaded, totalBytes, fraction, percentage, chunkNumber, totalChunks }
class CancelToken { cancel(); isCancelled; }
class FileNestObserver { onRequest, onResponse, onRetry, onError, onTokenRefresh }
FileNestTokenProvider httpTokenProvider(Uri endpoint, {headers, method, timeout, client});
```

Backend contract used (for reference — you do not call these directly):

| Operation | Endpoint |
|---|---|
| Start single upload | `POST /v1/projects/{id}/files/upload` |
| Confirm | `POST /v1/projects/{id}/files/{fileId}/confirm` |
| Get / list | `GET /v1/projects/{id}/files[/{fileId}]` |
| Multipart | `POST …/files/upload/multipart/start`, `GET …/{uploadId}/part-url?part=N`, `POST …/{uploadId}/complete`, `DELETE …/{uploadId}` |

## 17. Testing & contributing

```bash
cd sdks/dart
dart pub get
dart analyze
dart test
```

The suite uses `package:http/testing.dart`'s `MockClient`; no network or FileNest stack is needed. When writing tests for your own app, inject a `MockClient` through `httpClient:` and a fake `tokenProvider`:

```dart
final fn = FileNestClient(
  projectId: 'proj_test',
  baseUrl: 'https://api.test',
  httpClient: MockClient((req) async => http.Response(jsonEncode({...}), 200)),
  tokenProvider: () async => FileNestToken(
    token: 'fn_upload_token_test',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  ),
);
```

Layout:

```
lib/
  filenest_fs.dart         public API barrel
  io.dart                  dart:io helper (uploadSourceFromFile)
  src/
    client.dart            FileNestClient
    auth/                  token types, httpTokenProvider, TokenManager (cache/refresh)
    http/api_client.dart   transport: auth, retry, errors, presigned PUT
    namespaces/            files.dart, uploads.dart
    models/                FileRecord, UploadSource/Session/Progress
    errors.dart            sealed FileNestException hierarchy
    observer.dart          FileNestObserver
test/                      unit tests (MockClient)
example/main.dart          minimal runnable example
```

License: [MIT](LICENSE).
