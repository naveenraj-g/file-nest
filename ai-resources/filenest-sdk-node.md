# FileNest Node.js SDK — `@filenest-fs/node`

> **Package:** `@filenest-fs/node` v0.1.1 · Node.js ≥ 18 · MIT

Use this reference when integrating FileNest into a Node.js server (Express, Fastify, NestJS, plain TS scripts, Next.js route handlers, etc.).

---

## Installation

```bash
npm i @filenest-fs/node
# TypeScript types included
```

---

## Client initialisation

```typescript
import { FileNest } from '@filenest-fs/node';

const fn = new FileNest({
  apiKey:   process.env.FILENEST_API_KEY!,   // fn_live_... or fn_test_...
  projectId: process.env.FILENEST_PROJECT_ID!,
  baseUrl:  process.env.FILENEST_BASE_URL ?? 'https://api.filenest.io',
});
```

`FileNest` exposes six namespaces: `files`, `folders`, `search`, `webhooks`, `uploadTokens`, `uploads`.

---

## Environment variables

| Variable | Required | Description |
|----------|----------|-------------|
| `FILENEST_API_KEY` | ✅ | Server-to-server API key (`fn_live_...` or `fn_test_...`) |
| `FILENEST_PROJECT_ID` | ✅ | Project ID from the FileNest console |
| `FILENEST_BASE_URL` | No | Default: `https://api.filenest.io` |

**Never expose `FILENEST_API_KEY` to the browser.** Use upload tokens for client-side access.

---

## `fn.files` — File operations

### Upload a file

```typescript
import { readFileSync } from 'fs';
import { createReadStream } from 'fs';

// From Buffer
const file = await fn.files.upload({
  filename: 'report.pdf',
  data:     readFileSync('./report.pdf'),   // Buffer | Uint8Array | Readable
  mimeType: 'application/pdf',             // optional — inferred if omitted
  folderId: 'folder_abc',                  // optional
  metadata: { uploadedBy: 'user_123', documentType: 'report' },
  tags:     ['quarterly', '2025'],
  onProgress: (p) => console.log(`${p.percentage}%`),
});
// Returns: FileRecord

// From Readable stream
const file2 = await fn.files.upload({
  filename: 'video.mp4',
  data: createReadStream('./video.mp4'),
  mimeType: 'video/mp4',
});
```

**How it works internally:**
- Files **< 5 MB** → single presigned PUT (3 steps: init → PUT bytes direct to storage → confirm)
- Files **≥ 5 MB** → multipart presigned PUT (5 MB chunks, each chunk uploaded direct to storage)
- The FileNest backend **never receives file bytes** — only the JSON metadata on init/confirm
- After `confirm`, the processing pipeline triggers async (virus scan, MIME validation)

### Download

```typescript
// Get a presigned URL (valid for `ttl` seconds, default 3600)
const { url, expiresAt } = await fn.files.getDownloadUrl('file_abc', {
  ttl: 3600,
  disposition: 'inline',      // 'inline' | 'attachment'
});

// Stream file bytes
const stream = await fn.files.download('file_abc');
stream.pipe(res);             // pipe to Express response, fs.WriteStream, etc.

// Buffer the entire file in memory
const buffer = await fn.files.downloadToBuffer('file_abc');
```

### List files

```typescript
const result = await fn.files.list({
  folderId:  'folder_abc',          // null → root
  mimeType:  'application/pdf',
  status:    'ready',               // 'pending'|'uploading'|'processing'|'ready'|'failed'|'quarantined'|'deleted'
  tags:      ['quarterly'],
  metadata:  { documentType: 'report' },
  limit:     50,
  offset:    0,
  sortBy:    'created_at',
  sortOrder: 'desc',
});
// result: { items: FileRecord[], total, limit, offset, hasMore, nextCursor }

// Paginate
let offset = 0;
while (true) {
  const page = await fn.files.list({ limit: 50, offset });
  for (const file of page.items) { /* process */ }
  if (!page.hasMore) break;
  offset += 50;
}
```

### Get / update / delete / restore

```typescript
const file = await fn.files.get('file_abc');

const updated = await fn.files.update('file_abc', {
  filename: 'renamed.pdf',
  tags:     ['archived'],
  metadata: { reviewedBy: 'admin_1' },
});

await fn.files.delete('file_abc');        // soft delete
await fn.files.restore('file_abc');       // undo soft delete
```

### File versions

```typescript
const { items: versions } = await fn.files.versions.list('file_abc');
// versions: FileVersion[] — { id, fileId, versionNumber, storageKey, sizeBytes, contentType, createdAt }

await fn.files.versions.restore('file_abc', 'ver_xyz');
// Returns: { fileId, versionNumber }
```

### Verify webhook signature (static method)

```typescript
import { FilesNamespace } from '@filenest-fs/node';

const isValid = FilesNamespace.verifyWebhookSignature(
  rawBodyBuffer,          // Buffer — raw request body BEFORE JSON.parse
  req.headers['x-filenest-signature'] as string,
  process.env.FILENEST_WEBHOOK_SECRET!,
);
```

---

## `fn.folders` — Folder management

```typescript
// Create a folder
const folder = await fn.folders.create({
  name:           'patient-records',
  parentFolderId: 'folder_root',   // optional — omit for root
  metadata:       { dept: 'cardiology' },
});

// List folders
const { items: folders } = await fn.folders.list({ name: 'patient-records' });

// Get by ID
const folder = await fn.folders.get('folder_abc');

// Get by path (returns null if not found)
const folder = await fn.folders.getByPath('users/alice/uploads');

// Ensure a full path exists (idempotent — creates missing segments)
const leaf = await fn.folders.ensurePath('users/alice/documents/2025');

// List files inside a folder
const { items: files } = await fn.folders.listFiles('folder_abc', {
  q:       'invoice',
  tags:    ['finance'],
  status:  'ready',
  limit:   20,
  offset:  0,
});

// Delete a folder
await fn.folders.delete('folder_abc');
```

`Folder` shape: `{ id, projectId, parentFolderId, name, path, fileCount?, totalSizeBytes?, createdAt }`

---

## `fn.search` — Full-text + faceted search

```typescript
// Simple string query
const results = await fn.search.query('invoice Q3 2025');

// Structured query with filters and facets
const results = await fn.search.query({
  q:      'lab result',
  filters: {
    mimeType:      ['application/pdf'],
    tags:          ['clinical'],
    createdAfter:  '2025-01-01',
    folderId:      'folder_abc',
    sizeMin:       1024,
    sizeMax:       10 * 1024 * 1024,
    metadata:      { patientId: 'p_123' },
  },
  facets:    ['tags', 'mimeType'],
  limit:     20,
  offset:    0,
  sortBy:    'created_at',
  sortOrder: 'desc',
});
// results: { hits: SearchHit[], total, queryTimeMs, facets? }
// SearchHit: { fileId, filename, score, highlights, file: FileRecord }

// Async iterator — automatically pages through all results
for await (const file of fn.search.iterate({ q: 'report', filters: { status: 'ready' } })) {
  console.log(file.filename);
}
```

---

## `fn.webhooks` — Webhook management

```typescript
// Create a webhook endpoint
const webhook = await fn.webhooks.create({
  name:   'My listener',
  url:    'https://myapp.com/webhooks/filenest',
  events: ['file.uploaded', 'file.processed', 'file.virus_detected'],
});
// webhook.signingSecret — store this; used to verify incoming payloads

// List / get / update / delete
const { items } = await fn.webhooks.list();
const wh        = await fn.webhooks.get('wh_abc');
const updated   = await fn.webhooks.update('wh_abc', { status: 'disabled' });
await fn.webhooks.delete('wh_abc');

// List delivery history for a webhook
const { items: deliveries } = await fn.webhooks.listDeliveries('wh_abc', { limit: 50 });

// Verify an incoming webhook (use in your HTTP handler)
const isValid = fn.webhooks.verify(
  rawBody,          // Buffer | string — raw request body
  req.headers['x-filenest-signature'] as string,
  webhook.signingSecret,
);
```

**Webhook events:** `file.uploaded` · `file.processed` · `file.deleted` · `file.virus_detected` · `file.quarantined` · `file.ready`

---

## `fn.uploadTokens` — Browser upload tokens

Generate short-lived tokens so browser clients can upload directly without seeing the API key.

```typescript
const token = await fn.uploadTokens.create({
  maxSize:          10 * 1024 * 1024,          // 10 MB per file
  allowedMimeTypes: ['image/jpeg', 'image/png', 'application/pdf'],
  maxFiles:         5,
  folderId:         'folder_user_uploads',
  metadata:         { uploadedBy: req.user.id },
  tags:             ['user-content'],
  expiresIn:        3600,                      // seconds, default 3600
  ownerUserId:      req.user.id,
  ownerOrgId:       req.user.orgId,
});
// token: { token: 'fn_upload_token_...', expiresAt, constraints }
// Return this to the browser — @filenest/react uses it automatically
```

---

## `fn.uploads` — Manual multipart control

Use `fn.uploads` when you need to manage multipart sessions yourself (e.g. resumable uploads that survive network failures). For ordinary uploads `fn.files.upload()` handles multipart automatically.

```typescript
// 1. Create a session
const session = await fn.uploads.create({
  filename:  'large-video.mp4',
  sizeBytes: stat.size,
  mimeType:  'video/mp4',
  folderId:  'folder_abc',
  metadata:  { source: 'encoding-pipeline' },
});
// session: { uploadId, fileId }

// 2. Resume (upload all chunks and complete)
const file = await fn.uploads.resume(session.uploadId, {
  data:       fileBuffer,   // Buffer | Readable
  onProgress: (p) => console.log(`Chunk ${p.chunkNumber}/${p.totalChunks}`),
});

// 3. Or abort the session (discards all uploaded parts)
await fn.uploads.abort(session.uploadId);
```

---

## Key types

```typescript
// FileRecord — returned by most file operations
interface FileRecord {
  id:           string;
  projectId:    string;
  organizationId: string;
  filename:     string;
  contentType:  string;       // MIME type
  sizeBytes:    number;
  status:       'pending' | 'uploading' | 'processing' | 'ready' | 'failed' | 'quarantined' | 'deleted';
  storageKey:   string;
  folderId:     string | null;
  category:     string | null;
  versionCount: number;
  tags:         string[];
  metadata:     Record<string, unknown>;
  createdAt:    string;       // ISO 8601
  updatedAt:    string;
}

// ListResponse — wraps paginated collections
interface ListResponse<T> {
  items:      T[];
  total:      number;
  limit:      number;
  offset:     number;
  hasMore:    boolean;
  nextCursor: string | null;
}

// UploadProgress — onProgress callback arg
interface UploadProgress {
  bytesUploaded: number;
  totalBytes:    number;
  percentage:    number;
  chunkNumber:   number;
  totalChunks:   number;
}
```

---

## Common patterns

### Express route — upload from multipart form

```typescript
import multer from 'multer';
const upload = multer({ storage: multer.memoryStorage() });

app.post('/upload', upload.single('file'), async (req, res) => {
  const file = await fn.files.upload({
    filename: req.file.originalname,
    data:     req.file.buffer,
    mimeType: req.file.mimetype,
    metadata: { uploadedBy: req.user.id },
  });
  res.json({ fileId: file.id, status: file.status });
});
```

### Express route — webhook receiver

```typescript
app.post('/webhooks/filenest', express.raw({ type: 'application/json' }), (req, res) => {
  const sig = req.headers['x-filenest-signature'] as string;
  if (!fn.webhooks.verify(req.body, sig, process.env.FILENEST_WEBHOOK_SECRET!)) {
    return res.status(401).send('Bad signature');
  }
  const event = JSON.parse(req.body.toString());
  switch (event.type) {
    case 'file.ready':         handleFileReady(event.data); break;
    case 'file.virus_detected': quarantineAlert(event.data); break;
  }
  res.status(200).send('ok');
});
```

### Batch process all files matching a query

```typescript
for await (const file of fn.search.iterate({ filters: { status: 'ready', tags: ['unprocessed'] } })) {
  await processFile(file);
  await fn.files.update(file.id, { tags: file.tags.filter(t => t !== 'unprocessed').concat('processed') });
}
```
