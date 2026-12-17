# FileNest Next.js SDK — `@filenest-fs/nextjs`

> **Package:** `@filenest-fs/nextjs` v0.1.0 · Next.js ≥ 14 (App Router) · MIT

This is the full-stack Next.js guide. It covers everything: server components, server actions, the token endpoint, the webhook endpoint, and client-side rendering with `@filenest-fs/react`. Read this file instead of the node and react files when working in Next.js.

---

## Installation

```bash
npm i @filenest-fs/nextjs @filenest-fs/react @tanstack/react-query
```

---

## Environment variables

```env
# .env.local
FILENEST_API_KEY=fn_live_...               # server-only — NEVER prefix with NEXT_PUBLIC_
FILENEST_BASE_URL=https://api.filenest.io  # optional, default shown
NEXT_PUBLIC_FILENEST_PROJECT_ID=proj_...   # browser-safe — used in <FileNestProvider>
```

**Rule:** `FILENEST_API_KEY` must stay server-side. Only `NEXT_PUBLIC_FILENEST_PROJECT_ID` goes to the browser.

---

## Imports by context

| Context | Import |
|---------|--------|
| Server components, server actions, route handlers | `import { filenestServer, createUploadToken, verifyWebhookSignature, parseWebhookEvent } from '@filenest-fs/nextjs/server'` |
| Client components, hooks | `import { FileNestProvider, useUpload, useFiles, ... } from '@filenest-fs/react'` |
| Types in both | `import type { FileRecord, Folder, ... } from '@filenest-fs/nextjs'` |

`@filenest-fs/nextjs/server` is marked `server-only` — importing it in a client component will throw a build error, which is intentional.

---

## Root layout — `<FileNestProvider>` once per app

```tsx
// app/layout.tsx
import { FileNestProvider } from '@filenest-fs/react';

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html>
      <body>
        <FileNestProvider
          projectId={process.env.NEXT_PUBLIC_FILENEST_PROJECT_ID!}
          baseUrl={process.env.NEXT_PUBLIC_FILENEST_BASE_URL ?? 'https://api.filenest.io'}
          tokenEndpoint="/api/filenest-token"
          tokenRefreshBuffer={60}
          debug={process.env.NODE_ENV === 'development'}
        >
          {children}
        </FileNestProvider>
      </body>
    </html>
  );
}
```

---

## Token endpoint — `app/api/filenest-token/route.ts`

This route is called by `<FileNestProvider>` to get a short-lived upload token. It **must** verify the user session before issuing a token.

```typescript
// app/api/filenest-token/route.ts
import { createUploadToken } from '@filenest-fs/nextjs/server';
import { getServerSession } from '@/modules/server/auth/get-session'; // your session helper

export async function POST(req: Request) {
  const session = await getServerSession();
  if (!session) {
    return Response.json({ error: 'Unauthorized' }, { status: 401 });
  }

  const token = await createUploadToken({
    apiKey:           process.env.FILENEST_API_KEY!,
    projectId:        process.env.NEXT_PUBLIC_FILENEST_PROJECT_ID!,
    baseUrl:          process.env.FILENEST_BASE_URL,
    maxSize:          50 * 1024 * 1024,                          // 50 MB
    allowedMimeTypes: ['image/*', 'application/pdf', 'video/*'],
    maxFiles:         10,
    expiresIn:        3600,
    ownerUserId:      session.user.id,
    metadata:         { uploadedBy: session.user.id },
  });

  return Response.json(token);   // { token, expiresAt, constraints }
}
```

---

## Webhook endpoint — `app/api/webhooks/filenest/route.ts`

```typescript
// app/api/webhooks/filenest/route.ts
import { verifyWebhookSignature, parseWebhookEvent } from '@filenest-fs/nextjs/server';

export async function POST(req: Request) {
  const body = await req.text();                               // raw body BEFORE parsing
  const sig  = req.headers.get('x-filenest-signature') ?? '';

  if (!verifyWebhookSignature(body, sig, process.env.FILENEST_WEBHOOK_SECRET!)) {
    return Response.json({ error: 'Invalid signature' }, { status: 401 });
  }

  const event = parseWebhookEvent(body);

  switch (event.type) {
    case 'file.uploaded':
      // event.data: { fileId, filename, projectId, organizationId, metadata, file }
      console.log('New upload:', event.data.fileId);
      break;

    case 'file.processed':
      // event.data: { fileId, filename, projectId, organizationId, status: 'ready'|'failed', stages, file }
      if (event.data.status === 'ready') {
        await markFileAvailable(event.data.fileId);
      } else {
        await notifyUploadFailed(event.data.fileId, event.data.stages);
      }
      break;

    case 'file.virus_detected':
      // event.data: { fileId, filename, projectId, organizationId, virusName }
      await sendSecurityAlert(event.data);
      break;

    case 'file.quarantined':
      await flagForReview(event.data.fileId);
      break;

    case 'file.ready':
      // event.data: { fileId, filename, projectId, organizationId, file }
      await triggerDownstreamProcessing(event.data.file);
      break;

    case 'file.deleted':
      // event.data: { fileId, filename, projectId, organizationId }
      await cleanupReferences(event.data.fileId);
      break;
  }

  return Response.json({ received: true });
}
```

Webhook event types: `file.uploaded` · `file.processed` · `file.deleted` · `file.virus_detected` · `file.quarantined` · `file.ready`

---

## Server components — fetch data on the server

```tsx
// app/(app)/projects/[projectId]/files/page.tsx
import { filenestServer } from '@filenest-fs/nextjs/server';
import { getServerSession } from '@/modules/server/auth/get-session';
import { FilesClient } from '@/modules/client/files/FilesClient';

export default async function FilesPage({ params }: { params: { projectId: string } }) {
  const session = await getServerSession();
  if (!session) redirect('/login');

  const fn = filenestServer({
    apiKey:    process.env.FILENEST_API_KEY!,
    projectId: params.projectId,
  });

  const [files, folders] = await Promise.all([
    fn.files.list({ limit: 50, sortBy: 'created_at', sortOrder: 'desc' }),
    fn.folders.list(),
  ]);

  return <FilesClient initialFiles={files.items} initialFolders={folders.items} />;
}
```

---

## Server actions — mutations via zsa

```typescript
// modules/server/actions/files.actions.ts
'use server';
import { filenestServer } from '@filenest-fs/nextjs/server';
import { authenticatedProcedure } from '@/modules/server/presentation/actions/procedures';
import { z } from 'zod';

export const deleteFileAction = authenticatedProcedure
  .createServerAction()
  .input(z.object({ fileId: z.string(), projectId: z.string() }))
  .handler(async ({ input }) => {
    const fn = filenestServer({
      apiKey:    process.env.FILENEST_API_KEY!,
      projectId: input.projectId,
    });
    await fn.files.delete(input.fileId);
    revalidatePath(`/projects/${input.projectId}/files`);
  });

export const updateFileAction = authenticatedProcedure
  .createServerAction()
  .input(z.object({
    fileId:    z.string(),
    projectId: z.string(),
    tags:      z.array(z.string()).optional(),
    metadata:  z.record(z.unknown()).optional(),
  }))
  .handler(async ({ input }) => {
    const fn = filenestServer({
      apiKey:    process.env.FILENEST_API_KEY!,
      projectId: input.projectId,
    });
    return fn.files.update(input.fileId, { tags: input.tags, metadata: input.metadata });
  });
```

---

## Client components — use `@filenest-fs/react` hooks

```tsx
// modules/client/files/FilesClient.tsx
'use client';
import { useFiles, FileUpload } from '@filenest-fs/react';
import type { FileRecord, Folder } from '@filenest-fs/nextjs';

interface Props {
  initialFiles:   FileRecord[];
  initialFolders: Folder[];
}

export function FilesClient({ initialFiles, initialFolders }: Props) {
  const { files, isLoading, refresh } = useFiles({
    initialData: initialFiles,      // seed with server-fetched data — no loading flicker
    sortBy: 'created_at',
    sortOrder: 'desc',
  });

  return (
    <div>
      <FileUpload
        variant="dropzone"
        accept={['image/*', 'application/pdf']}
        maxSize={50 * 1024 * 1024}
        onComplete={() => refresh()}  // revalidate list after upload
      />
      {files.map(f => (
        <div key={f.id}>{f.filename} — {f.status}</div>
      ))}
    </div>
  );
}
```

---

## Server-side file operations (no client context needed)

```typescript
// Any server context: server component, server action, route handler, cron job
import { filenestServer } from '@filenest-fs/nextjs/server';

const fn = filenestServer({
  apiKey:    process.env.FILENEST_API_KEY!,
  projectId: process.env.NEXT_PUBLIC_FILENEST_PROJECT_ID!,
});

// Upload a file from a Buffer (e.g. from a form or external source)
const file = await fn.files.upload({
  filename: 'generated-report.pdf',
  data:     pdfBuffer,
  mimeType: 'application/pdf',
  metadata: { generatedAt: new Date().toISOString() },
});

// Search
const results = await fn.search.query({ q: 'quarterly report', filters: { status: 'ready' } });

// Get a presigned download URL to return to the client
const { url } = await fn.files.getDownloadUrl(fileId, { ttl: 300, disposition: 'inline' });

// Manage folders
const folder = await fn.folders.ensurePath('reports/2025/Q3');
```

---

## Full app wiring diagram

```
app/layout.tsx
  └─ <FileNestProvider tokenEndpoint="/api/filenest-token" projectId={NEXT_PUBLIC_...}>
       │
       ├─ [Server] FilesPage (RSC)
       │    └─ filenestServer() → fn.files.list() → pass initialFiles as prop
       │
       ├─ [Client] FilesClient
       │    └─ useFiles({ initialData })  ← seeded from server, auto-revalidates
       │    └─ <FileUpload onComplete={refresh}>
       │         └─ POST /api/filenest-token  ← getToken() in provider
       │              └─ createUploadToken()
       │         └─ PUT bytes → S3/MinIO/RustFS (presigned URL — bypasses backend)
       │         └─ POST /confirm → FileNest backend triggers pipeline
       │
       └─ [Route] /api/webhooks/filenest
            └─ verifyWebhookSignature + parseWebhookEvent
            └─ switch(event.type) { 'file.ready' → revalidatePath }
```

---

## `@filenest-fs/nextjs/server` — exported functions

| Export | Description |
|--------|-------------|
| `filenestServer(config)` | Create a `FileNest` client for server contexts |
| `createUploadToken(options)` | Generate a short-lived browser upload token |
| `verifyWebhookSignature(body, sig, secret)` | HMAC-SHA256 verify — timing-safe |
| `parseWebhookEvent(body)` | Parse raw webhook body to typed `WebhookEvent` union |
| `FileNest` | Re-exported Node client class |
| `CreateUploadTokenOptions` | Type for `createUploadToken` options |
| Webhook event types | `FileUploadedEvent`, `FileProcessedEvent`, `FileDeletedEvent`, `FileVirusDetectedEvent`, `FileReadyEvent`, `WebhookEvent` |

---

## Common mistakes to avoid

| Mistake | Fix |
|---------|-----|
| Importing `@filenest-fs/nextjs/server` in a client component | Only import it in server components, actions, and route handlers |
| Missing `await req.text()` in webhook handler | Must read raw body BEFORE calling `verifyWebhookSignature` — never `req.json()` first |
| Issuing upload token without auth check | Always call `getServerSession()` before `createUploadToken()` |
| Using `FILENEST_API_KEY` in `NEXT_PUBLIC_*` | The API key must stay server-only — only `NEXT_PUBLIC_FILENEST_PROJECT_ID` is browser-safe |
| Creating a new `FileNest` client per request vs caching | OK to create per-request in server components — it's stateless and cheap |
