/// FileNest SDK for Dart and Flutter.
///
/// Client-side SDK: authenticates with short-lived upload tokens minted by your
/// own backend. See the package README for the full guide.
library;

export 'src/auth/token.dart'
    show FileNestToken, FileNestTokenProvider, httpTokenProvider;
export 'src/cancel_token.dart' show CancelToken;
export 'src/client.dart' show FileNestClient;
export 'src/errors.dart';
export 'src/models/file_record.dart' show FileRecord, FileStatus, ListResponse;
export 'src/models/upload.dart'
    show
        CompletedPart,
        ProgressCallback,
        SessionCallback,
        UploadProgress,
        UploadSession,
        UploadSource,
        guessMimeType;
export 'src/namespaces/files.dart' show FilesNamespace;
export 'src/namespaces/uploads.dart' show UploadsNamespace;
export 'src/observer.dart' show FileNestObserver;
export 'src/version.dart' show sdkVersion;
