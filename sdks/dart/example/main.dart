// Minimal example. In a Flutter app, call this from a button handler.
//
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:filenest_fs/filenest_fs.dart';
import 'package:filenest_fs/io.dart';

Future<void> main() async {
  final fn = FileNestClient(
    projectId: 'proj_replace_me',
    // Calls YOUR backend, which mints a short-lived upload token with its
    // server-side API key. The API key never reaches the app.
    tokenProvider: httpTokenProvider(
      Uri.parse('https://api.example.com/filenest-token'),
      headers: () async => {'Authorization': 'Bearer <your app session token>'},
    ),
  );

  try {
    final source = await uploadSourceFromFile(File('photo.jpg'));
    final cancel = CancelToken();

    final file = await fn.files.upload(
      source,
      tags: const ['profile'],
      cancelToken: cancel,
      onProgress: (p) => print('uploading ${p.percentage}%'),
    );
    print('Uploaded ${file.id} (${file.status.name})');
  } on FileNestException catch (e) {
    print('Upload failed: $e');
  } finally {
    fn.close();
  }
}
