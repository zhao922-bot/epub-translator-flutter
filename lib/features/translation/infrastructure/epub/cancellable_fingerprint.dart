import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../../shared/io/file_fingerprint.dart';
import '../../domain/repositories/translation_repository.dart';
import 'cancellation_listener.dart';

/// Keep cancellation active during open and slow reads. Accelerated file
/// scans also check between native chunks and before the Dart fallback.
Future<String> fingerprintFile(
  File file, {
  CancelToken? cancelToken,
  void Function()? throwIfCancelled,
}) async {
  final token = cancelToken ?? CancelToken();
  if (!Platform.isWindows && !Platform.isAndroid) {
    final digest = await cancellableFingerprint(
      file.openRead(),
      cancelToken: token,
      throwIfCancelled: throwIfCancelled,
    );
    return digest.toString();
  }

  Stream<String> scan() async* {
    // Only a regular large file benefits from random-access reads. A stream
    // provider may support openRead without exposing file metadata or seeks.
    FileStat? stat;
    try {
      stat = await file.stat();
    } catch (_) {
      // Metadata is optional. The stream still reports actual read failures.
    }
    if (stat == null ||
        stat.type != FileSystemEntityType.file ||
        !FileFingerprint.canAccelerate(stat.size)) {
      yield* sha256.bind(file.openRead()).map((hash) => hash.toString());
      return;
    }
    yield await FileFingerprint.digestFile(
      file,
      checkCancelled: () {
        if (token.isCancelled) throw const TranslationCancelledException();
        throwIfCancelled?.call();
      },
    );
  }

  return _cancellableDigest(scan(), token, throwIfCancelled);
}

/// Cancel the digest subscription, which closes the upstream file read too.
Future<Digest> cancellableFingerprint(
  Stream<List<int>> bytes, {
  required CancelToken cancelToken,
  void Function()? throwIfCancelled,
}) => _cancellableDigest(sha256.bind(bytes), cancelToken, throwIfCancelled);

Future<T> _cancellableDigest<T>(
  Stream<T> values,
  CancelToken cancelToken,
  void Function()? throwIfCancelled,
) async {
  if (cancelToken.isCancelled) {
    throw const TranslationCancelledException();
  }
  throwIfCancelled?.call();
  final completed = Completer<T>();
  final subscription = values.listen(
    (digest) {
      if (!completed.isCompleted) completed.complete(digest);
    },
    onError: (Object error, StackTrace stack) {
      if (!completed.isCompleted) completed.completeError(error, stack);
    },
  );
  var cancelling = false;
  Future<void> cancel(Object error, [StackTrace? stack]) async {
    if (completed.isCompleted || cancelling) return;
    cancelling = true;
    try {
      await subscription.cancel();
    } catch (_) {
      // An async generator checking the same token may throw while closing
      // the file. Report the original cancellation to the caller only once.
    } finally {
      if (!completed.isCompleted) completed.completeError(error, stack);
    }
  }

  final detach = CancellationListener.listen(
    cancelToken,
    () => unawaited(cancel(const TranslationCancelledException())),
  );
  // The invocation also supports a callback cancellation API. Poll it even
  // when a slow filesystem has not delivered another chunk yet.
  final poll = throwIfCancelled == null
      ? null
      : Timer.periodic(const Duration(milliseconds: 50), (_) {
          try {
            throwIfCancelled();
          } catch (error, stack) {
            unawaited(cancel(error, stack));
          }
        });
  try {
    return await completed.future;
  } finally {
    poll?.cancel();
    detach();
    if (!cancelling) await subscription.cancel();
  }
}
