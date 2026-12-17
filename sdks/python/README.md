# filenest-fs — FileNest Python SDK

Sync and async Python client for the FileNest API: uploads, files, folders,
upload tokens and webhooks, with optional FastAPI and Django helpers.

This is a **server-side** SDK. It uses your secret API key, so never ship it in
a browser, desktop or mobile app.

## Installation

```bash
pip install filenest-fs
```

The import name is `filenest`. Requires Python 3.10+.

## Quick start

```python
import os
from filenest import FileNest

with FileNest(
    api_key=os.environ["FILENEST_API_KEY"],
    project_id=os.environ["FILENEST_PROJECT_ID"],
    base_url=os.environ.get("FILENEST_BASE_URL", "https://api.filenest.io"),
) as fn:
    file = fn.files.upload(
        filename="report.pdf",
        data=open("report.pdf", "rb").read(),
        mime_type="application/pdf",
        metadata={"patientId": "P-001"},
        tags=["report"],
    )
    print(file.id, file.status)
    print(fn.files.get_download_url(file.id, ttl=900).url)
```

Async code uses `AsyncFileNest` with the same namespaces:

```python
async with AsyncFileNest(api_key=key, project_id=project_id) as fn:
    page = await fn.files.list(limit=20)
```

## Files

```python
fn.files.upload_from_path(Path("photo.jpg"))       # sync client only
fn.files.list(folder_id=folder_id, tags=["report"], limit=20, offset=0)
fn.files.get(file_id)
fn.files.update(file_id, filename="new.pdf", tags=["a"], metadata={"k": "v"})
fn.files.delete(file_id)
fn.files.list_versions(file_id)
fn.files.restore_version(file_id, version_id)
fn.files.download_to_path(file_id, Path("out.pdf"))  # sync client only
```

`update()` replaces the tag list and merges metadata keys.

## Large files (multipart)

```python
session = fn.uploads.create(filename="video.mp4", size_bytes=len(data), mime_type="video/mp4")
file = fn.uploads.resume(session["upload_id"], data=data)  # returns a dict
fn.uploads.abort(session["upload_id"])                     # to cancel instead
```

Calling `resume()` again with the same `upload_id` re-sends every part.

## Folders

```python
folder = fn.folders.ensure_path("users/alice/uploads")  # returns a dict
fn.folders.list_files(folder["id"], limit=20)
```

## Upload tokens

Give browser and mobile clients a short-lived token instead of your API key.
Take the owner from your own authenticated session, never from the client.

```python
token = fn.upload_tokens.create(
    owner_user_id=current_user.id,
    allowed_mime_types=["image/*"],
    max_size=5 * 1024 * 1024,
    max_files=5,
    expires_in=600,
)
```

## Webhooks

```python
from filenest import verify_webhook_signature

ok = verify_webhook_signature(raw_body, request.headers["x-filenest-signature"], secret)

hook = fn.webhooks.create(name="prod", url="https://app.example.com/hooks", events=["file.ready"])
fn.webhooks.update(hook["id"], is_active=False)
```

## Errors

```python
from filenest.exceptions import FileNestError, NotFoundError, RateLimitError

try:
    fn.files.get(file_id)
except NotFoundError:
    ...
except RateLimitError as e:
    print(e.retry_after)
except FileNestError as e:
    print(e.code, e.status_code)
```

A failed transfer to storage raises `httpx.HTTPStatusError`.

## FastAPI and Django

```python
from filenest.fastapi import get_filenest   # reads FILENEST_API_KEY, FILENEST_PROJECT_ID, FILENEST_BASE_URL
from filenest.django import get_filenest    # reads settings.FILENEST
```

Install with `pip install "filenest-fs[fastapi]"` or `"filenest-fs[django]"`.

## Not yet supported by the FileNest API

These exist in the SDK but the server has no matching route or parameter yet:

- `fn.search.query()` and `fn.search.iterate()`
- `fn.files.restore()`
- `fn.webhooks.get()`
- The `mime_type`, `sort_by` and `sort_order` arguments of `files.list()` (ignored)
- The webhook `name` argument (ignored)

## License

MIT
