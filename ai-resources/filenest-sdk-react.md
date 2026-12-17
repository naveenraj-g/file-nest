# FileNest React SDK — `@filenest-fs/react`

> **Package:** `@filenest-fs/react` v0.1.0 · React ≥ 18 · MIT

Use this reference when integrating FileNest into a React app (Vite, CRA, or any React SPA). For Next.js, see `filenest-sdk-nextjs.md` instead — it covers the full stack including the server side.

---

## Installation

```bash
npm i @filenest-fs/react @tanstack/react-query
```

---

## Security rule: API key never in the browser

```
Browser
  └─ POST /api/filenest-token  (your backend)
       └─ createUploadToken(...)
          └─ returns { token: 'fn_upload_token_...', expiresAt }
Browser uses the token — the API key (fn_live_...) stays server-side only
```

`FILENEST_API_KEY` must **never** appear in browser JavaScript. Only `NEXT_PUBLIC_FILENEST_PROJECT_ID` (or equivalent) is safe for the browser.

---

## Step 1 — Wrap your app with `<FileNestProvider>`

```tsx
// App.tsx (Vite / CRA)
import { FileNestProvider } from '@filenest-fs/react';

function App() {
  return (
    <FileNestProvider
      projectId={import.meta.env.VITE_FILENEST_PROJECT_ID}
      baseUrl="https://api.filenest.io"
      tokenEndpoint="/api/filenest-token"   // your server route — see token endpoint section
    >
      <Router />
    </FileNestProvider>
  );
}
```

### Provider props

| Prop | Type | Default | Description |
|------|------|---------|-------------|
| `projectId` | `string` | required | FileNest project ID |
| `baseUrl` | `string` | `""` | FileNest API base URL. Omit if proxied via same origin |
| `tokenEndpoint` | `string` | `""` | URL your server exposes to issue upload tokens |
| `tokenFetcher` | `() => Promise<{token, expiresAt}>` | — | Alternative to `tokenEndpoint` for custom auth |
| `fetchInitialToken` | `boolean` | `true` | Fetch token immediately on mount |
| `tokenRefreshBuffer` | `number` | `60` | Seconds before expiry to proactively refresh |
| `tokenRetry` | `number` | `3` | Retry attempts on token fetch failure |
| `queryClient` | `QueryClient` | internal | Provide your own TanStack Query client if your app already has one |
| `debug` | `boolean` | `false` | Log token lifecycle events to console |

Use `tokenEndpoint` **or** `tokenFetcher`, not both.

---

## Step 2 — Choose the right component / hook

| Need | Use |
|------|-----|
| Drag-and-drop or button upload | `<FileUpload>` |
| Inline file preview pane | `<FilePreview>` |
| Full-page document viewer | `<FileViewer>` |
| Programmatic upload with progress state | `useUpload()` |
| List + filter files | `useFiles()` |
| Poll a single file's status | `useFile()` |
| Folder navigation + breadcrumbs | `useFolder()` |
| Infinite-scroll file list | `useInfiniteFiles()` |
| Full-text search | `useSearch()` |
| Raw imperative API | `useFileNest()` |

---

## `<FileUpload>` — Drop-in upload component

```tsx
'use client';
import { FileUpload } from '@filenest-fs/react';

export function DocumentUploader() {
  return (
    <FileUpload
      variant="dropzone"                       // 'dropzone' | 'button'
      accept={['application/pdf', 'image/jpeg', 'image/png']}
      maxSize={50 * 1024 * 1024}              // 50 MB per file
      maxFiles={10}
      multiple={true}
      folderId="folder_abc"                   // optional
      metadata={{ uploadedBy: 'user_123' }}
      tags={['receipts']}
      placeholder="Drop files here or click to browse"
      showProgress={true}
      showPreview={true}
      onComplete={(files) => {
        console.log('All done:', files.map(f => f.id));
      }}
      onError={(error, file) => {
        console.error(`${file.filename} failed: ${error.message}`);
      }}
      onValidationError={(errors) => {
        errors.forEach(e => alert(e.message));
      }}
    />
  );
}
```

### With a custom metadata form

```tsx
<FileUpload
  variant="dropzone"
  metadataForm={{
    fields: [
      {
        name: 'documentType',
        label: 'Document Type',
        type: 'select',
        options: ['Invoice', 'Contract', 'Report'],
        required: true,
      },
      { name: 'notes', label: 'Notes', type: 'textarea' },
    ],
  }}
  onComplete={(files) => console.log(files)}
/>
```

---

## `<FilePreview>` — Inline preview pane

```tsx
'use client';
import { FilePreview } from '@filenest-fs/react';

export function PreviewPanel({ fileId, onClose }: { fileId: string; onClose: () => void }) {
  return (
    <FilePreview
      fileId={fileId}
      showMetadata={true}
      showVersionHistory={true}
      showProcessingResults={true}
      allowDownload={true}
      downloadTtl={3600}
      height="600px"
      onClose={onClose}
      onDownload={(url) => window.open(url)}
    />
  );
}
```

---

## `<FileViewer>` — Full-page document viewer

```tsx
'use client';
import { FileViewer } from '@filenest-fs/react';

export function FullPageViewer({ fileId }: { fileId: string }) {
  return (
    <FileViewer
      fileId={fileId}
      showToolbar={true}
      layout="fullscreen"                       // 'fullscreen' | 'contained'
      pdf={{ showPageNumbers: true, enableSearch: true, enableZoom: true }}
      image={{ enableZoom: true, enableRotate: true }}
      onClose={() => history.back()}
    />
  );
}
```

---

## `useUpload()` — Programmatic upload with progress

```tsx
'use client';
import { useUpload } from '@filenest-fs/react';

function UploadButton() {
  const { upload, uploads, isUploading, cancel, retry } = useUpload({
    folderId:   'folder_abc',
    metadata:   { uploadedBy: 'user_123' },
    tags:       ['photos'],
    onComplete: (file) => console.log('Done:', file.id),
    onError:    (err, file) => console.error(file.filename, err),
  });

  const handleChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    upload(Array.from(e.target.files ?? []));
  };

  return (
    <div>
      <input type="file" multiple onChange={handleChange} />
      {uploads.map(u => (
        <div key={u.id}>
          {u.filename}: {u.status === 'uploading' ? `${u.progress}%` : u.status}
          {u.status === 'failed' && (
            <button onClick={() => retry(u.id)}>Retry</button>
          )}
          {u.status === 'uploading' && (
            <button onClick={() => cancel(u.id)}>Cancel</button>
          )}
        </div>
      ))}
    </div>
  );
}
```

`UploadState`: `{ id, filename, status: 'queued'|'uploading'|'processing'|'done'|'failed', progress: number, file?: FileRecord, error?: Error }`

---

## `useFiles()` — List + filter files

```tsx
'use client';
import { useFiles } from '@filenest-fs/react';

function FileList() {
  const { files, isLoading, isError, error, hasMore, loadMore, totalCount, refresh } = useFiles({
    folderId:  'folder_abc',
    filters: {
      mimeType: 'application/pdf',
      tags:     ['clinical'],
      metadata: { patientId: 'p_123' },
    },
    sortBy:    'created_at',
    sortOrder: 'desc',
    limit:     20,
  });

  if (isLoading) return <p>Loading...</p>;
  if (isError)   return <p>Error: {error.message}</p>;

  return (
    <div>
      <p>{totalCount} files</p>
      {files.map(f => (
        <div key={f.id}>{f.filename} — {f.status}</div>
      ))}
      {hasMore && <button onClick={loadMore}>Load more</button>}
      <button onClick={refresh}>Refresh</button>
    </div>
  );
}
```

---

## `useFile()` — Single file with polling

```tsx
'use client';
import { useFile } from '@filenest-fs/react';

function FileDetail({ fileId }: { fileId: string }) {
  const { file, isLoading, refresh } = useFile(fileId, {
    pollWhileStatus: ['pending', 'uploading', 'processing'],  // auto-polls until status leaves this list
    pollInterval:    2000,
  });

  if (!file) return null;
  return (
    <div>
      {file.filename} — {file.status}
      {file.status === 'ready' && <a href={`/view/${file.id}`}>View</a>}
    </div>
  );
}
```

---

## `useFolder()` — Folder navigation with breadcrumbs

```tsx
'use client';
import { useFolder } from '@filenest-fs/react';

function FolderView({ folderId }: { folderId: string | null }) {
  const { folder, files, subfolders, isLoading, breadcrumbs, navigate } = useFolder(folderId);

  return (
    <div>
      <nav>
        {breadcrumbs.map(b => (
          <span key={b.id} onClick={() => navigate(b.id)}>{b.name} / </span>
        ))}
      </nav>
      {subfolders.map(f => (
        <div key={f.id} onClick={() => navigate(f.id)}>{f.name}/</div>
      ))}
      {files.map(f => <div key={f.id}>{f.filename}</div>)}
    </div>
  );
}
```

---

## `useInfiniteFiles()` — Infinite scroll

```tsx
'use client';
import { useInfiniteFiles } from '@filenest-fs/react';
import { useIntersectionObserver } from '@/hooks/useIntersectionObserver';

function InfiniteFileList() {
  const { files, fetchNextPage, hasNextPage, isFetchingNextPage } = useInfiniteFiles({
    folderId: 'folder_abc',
    limit:    20,
  });

  const sentinelRef = useIntersectionObserver(() => {
    if (hasNextPage && !isFetchingNextPage) fetchNextPage();
  });

  return (
    <div>
      {files.map(f => <div key={f.id}>{f.filename}</div>)}
      <div ref={sentinelRef} />
      {isFetchingNextPage && <p>Loading more...</p>}
    </div>
  );
}
```

---

## `useSearch()` — Full-text + faceted search

```tsx
'use client';
import { useSearch } from '@filenest-fs/react';
import { useState } from 'react';

function SearchBox() {
  const [query, setQuery] = useState('');
  const { results, isLoading, totalCount, queryTimeMs, search } = useSearch({
    debounceMs: 300,
  });

  return (
    <div>
      <input
        value={query}
        onChange={e => { setQuery(e.target.value); search({ q: e.target.value }); }}
        placeholder="Search files..."
      />
      {!isLoading && query && <p>{totalCount} results in {queryTimeMs}ms</p>}
      {results.map(f => <div key={f.id}>{f.filename}</div>)}
    </div>
  );
}
```

---

## `useFileNest()` — Imperative / headless API

Access the raw context methods for fully custom UIs or flows that don't fit the above hooks.

```tsx
'use client';
import { useFileNest } from '@filenest-fs/react';

function CustomFlow() {
  const filenest = useFileNest();

  const handleFile = async (file: File) => {
    // High-level: upload in one call
    const record = await filenest.upload(file, {
      folderId:   'folder_abc',
      metadata:   { uploadedBy: 'user_123' },
      onProgress: (p) => console.log(`${p.percentage}%`),
    });

    // Or step-by-step (Tier 3 headless):
    const { fileId, uploadUrl } = await filenest.initUpload({
      filename:    file.name,
      contentType: file.type,
      sizeBytes:   file.size,
    });
    await filenest.uploadToStorage(uploadUrl, file, {
      onProgress: (p) => setProgress(p.percentage),
    });
    await filenest.confirmUpload(fileId);
  };

  const handleSearch = async (q: string) => {
    const results = await filenest.search({ q, filters: { status: 'ready' } });
    return results.hits;
  };

  return (/* … */);
}
```

### Full method list on `useFileNest()` context

| Method | Signature | Description |
|--------|-----------|-------------|
| `upload` | `(file, opts?) → FileRecord` | 3-step upload in one call |
| `initUpload` | `(opts) → { fileId, uploadUrl, expiresAt }` | Step 1: register file, get presigned URL |
| `uploadToStorage` | `(url, file, opts?) → void` | Step 2: PUT bytes to storage via XHR |
| `confirmUpload` | `(fileId) → { id, status }` | Step 3: trigger processing pipeline |
| `listFiles` | `(filters?) → ListResponse<FileRecord>` | List files |
| `getFile` | `(fileId) → FileRecord` | Get single file |
| `updateFile` | `(fileId, opts) → FileRecord` | Update tags/metadata/filename |
| `deleteFile` | `(fileId) → void` | Soft delete |
| `getDownloadUrl` | `(fileId, opts?) → { url, expiresAt }` | Get presigned download URL |
| `listFolders` | `(opts?) → ListResponse<Folder>` | List folders |
| `createFolder` | `(opts) → Folder` | Create folder |
| `getFolder` | `(folderId) → Folder` | Get folder by ID |
| `getFolderByPath` | `(path) → Folder \| null` | Resolve path to folder |
| `deleteFolder` | `(folderId) → void` | Delete folder |
| `ensurePath` | `(path) → Folder` | Create full path idempotently |
| `search` | `(query) → SearchResults` | Full-text + faceted search |
| `getToken` | `() → string` | Get current upload token |
| `isReady` | `boolean` | True once token is loaded |

---

## Token endpoint — your server (any framework)

Your server must expose a POST endpoint that creates an upload token. Example (Express):

```typescript
// Express
app.post('/api/filenest-token', requireAuth, async (req, res) => {
  const token = await fn.uploadTokens.create({
    maxSize:          10 * 1024 * 1024,
    allowedMimeTypes: ['image/*', 'application/pdf'],
    maxFiles:         5,
    metadata:         { uploadedBy: req.user.id },
    expiresIn:        3600,
  });
  res.json(token);  // { token, expiresAt, constraints }
});
```

The provider's `tokenEndpoint` POSTs `{}` and expects `{ token: string, expiresAt: string }`.

---

## Error handling

```tsx
import { useFileNest } from '@filenest-fs/react';

const { upload } = useFileNest();

try {
  await upload(file);
} catch (err) {
  const e = err as Error & { status?: number };
  if (e.status === 413) alert('File too large');
  else if (e.status === 409) alert('WORM or legal hold violation');
  else if (e.status === 422) alert('Metadata validation failed');
  else console.error(err);
}
```

---

## Key rules

1. **Always mark components with `'use client'`** — all FileNest React components and hooks require browser APIs.
2. **Never put `FILENEST_API_KEY` in the browser** — only the project ID is browser-safe.
3. **Auth-gate your token endpoint** — check the user's session before calling `uploadTokens.create`.
4. **`useFiles` and `useSearch` are TanStack Query-backed** — call `refresh()` after mutations to revalidate.
5. **Bring your own `QueryClient`** if your app already wraps a `QueryClientProvider` — pass it as `queryClient` prop to avoid duplicate providers.
