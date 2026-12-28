import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../../shared/io/atomic_file_writer.dart';
import '../../../shared/platform/platform_utils.dart';

/// Opt-in, local queue data. No settings snapshot, credentials, book content,
/// style profile, or consent to make API calls is serialized.
class BatchDraft {
  const BatchDraft({
    required this.inputs,
    required this.output,
    required this.modelKey,
    required this.limit,
    required this.spent,
    required this.bookLimit,
  });
  final List<String> inputs;
  final String output, modelKey;
  final int limit, spent, bookLimit;

  Map<String, dynamic> toJson() => {
    'inputs': inputs,
    'output': output,
    'modelKey': modelKey,
    'limit': limit,
    'spent': spent,
    'bookLimit': bookLimit,
  };
}

class BatchDraftStore {
  BatchDraftStore({this.fileProvider});
  final Future<File> Function()? fileProvider;
  static const _maxBytes = 2 * 1024 * 1024;

  Future<File> _file() async => fileProvider != null
      ? await fileProvider!()
      : File(
          path.join(
            await PlatformUtils.appDocumentsDirectory(),
            'batch_draft.json',
          ),
        );

  Future<BatchDraft?> load() async {
    final file = await _file();
    if (!await file.exists()) return null;
    if (await file.length() > _maxBytes) {
      throw const FormatException('Batch draft too large');
    }
    final map = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final inputs = List<String>.unmodifiable(map['inputs'] as List);
    final key = map['modelKey'] as String;
    final output = map['output'] as String;
    if (inputs.isEmpty ||
        inputs.length > 10000 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(key) ||
        inputs.any((input) => input.isEmpty || input.contains('\u0000')) ||
        output.contains('\u0000')) {
      throw const FormatException('Invalid draft');
    }
    int tokens(String name) {
      final value = map[name] as int;
      if (value < 0) throw const FormatException('Invalid token amount');
      return value;
    }

    return BatchDraft(
      inputs: inputs,
      output: output,
      modelKey: key,
      limit: tokens('limit'),
      spent: tokens('spent'),
      bookLimit: tokens('bookLimit'),
    );
  }

  Future<void> save(BatchDraft? draft) async {
    final file = await _file();
    if (draft == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    final data = jsonEncode(draft.toJson());
    if (draft.inputs.length > 10000 || utf8.encode(data).length > _maxBytes) {
      throw const FormatException('Batch draft too large');
    }
    await file.parent.create(recursive: true);
    await writeFileAtomically(file, data);
  }
}
