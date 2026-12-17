# FileNest React SDK Skill

Read `ai-resources/filenest-sdk-react.md` now and use it as your complete reference before writing any code.

## When to invoke
- Building a React SPA (Vite, CRA) that integrates FileNest
- Adding `<FileUpload>`, `<FilePreview>`, or `<FileViewer>` components
- Wiring up `useUpload`, `useFiles`, `useFile`, `useFolder`, `useSearch`, or `useInfiniteFiles` hooks
- Setting up `<FileNestProvider>` with a token endpoint
- Building a headless custom upload UI with `useFileNest()`

Note: for Next.js App Router, invoke `/filenest-sdk-nextjs` instead — it covers both server and client sides.

## What it covers
`@filenest-fs/react` — Provider setup, three tiers (drop-in components → managed hooks → headless API), token security pattern, error handling.
