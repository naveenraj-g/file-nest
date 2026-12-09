# Changelog

## 0.1.0

- Initial release.
- Upload-token authentication with automatic refresh (`FileNestTokenProvider`).
- `files.upload` (single + automatic multipart), `files.get`, `files.list`, `files.iterate`.
- `uploads.create` / `resume` / `abort` for resumable multipart uploads.
- Progress callbacks, `CancelToken`, `FileNestObserver` hooks.
- Typed `FileNestException` hierarchy.
