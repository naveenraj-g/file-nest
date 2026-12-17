# FileNest Next.js SDK Skill

Read `ai-resources/filenest-sdk-nextjs.md` now and use it as your complete reference before writing any code.

## When to invoke
- Building a Next.js App Router application that integrates FileNest
- Setting up `<FileNestProvider>` in `app/layout.tsx`
- Creating the `/api/filenest-token` upload token route
- Creating the `/api/webhooks/filenest` webhook receiver route
- Fetching FileNest data in server components with `filenestServer()`
- Writing server actions that call `fn.files`, `fn.folders`, etc.
- Handling any of the 6 webhook event types (`file.uploaded`, `file.processed`, `file.ready`, `file.virus_detected`, `file.quarantined`, `file.deleted`)

## What it covers
`@filenest-fs/nextjs` — full-stack wiring: server utilities (`filenestServer`, `createUploadToken`, `verifyWebhookSignature`, `parseWebhookEvent`), client-side React SDK integration, environment variable setup, server actions pattern, common mistakes.
