import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

import '../../../shared/io/strip_bom.dart';
import '../../../shared/platform/native_platform_bridge.dart';
import '../../../shared/platform/platform_utils.dart';
import 'glossary_library_store.dart';

enum GlossaryFormat { txt, tsv, json }

typedef ImportedGlossary = ({String name, String content});

class GlossaryFiles {
  const GlossaryFiles();
  static const maxBytes = 1 << 20;

  static ImportedGlossary decode(String fileName, List<int> bytes) {
    if (bytes.length > maxBytes) throw const FormatException();
    // The codec consumes one UTF-8 signature. Some exports also put a BOM in the text.
    final text = stripLeadingBom(
      utf8.decode(bytes),
    ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    var name = path.basenameWithoutExtension(fileName);
    String content;
    switch (path.extension(fileName).toLowerCase()) {
      case '.txt':
        content = text;
      case '.tsv':
        content = const LineSplitter()
            .convert(text)
            .map((line) {
              final cells = line.split('\t');
              if (cells.length == 1) return line;
              if (cells.length != 2 || cells.last.trim().isEmpty) {
                throw const FormatException();
              }
              if (cells.first.isEmpty) return cells.last;
              return '${cells.first.trim()} => ${cells.last.trim()}';
            })
            .join('\n');
      case '.json':
        if (jsonDecode(text) case {'name': String n, 'content': String c}) {
          name = n;
          content = c;
        } else {
          throw const FormatException();
        }
      default:
        throw const FormatException();
    }
    if (content.contains('\x00') || !GlossaryLibrary.validContent(content)) {
      throw const FormatException();
    }
    return (
      name: GlossaryLibrary.validName(name) ? name.trim() : '',
      content: content.trim(),
    );
  }

  static Uint8List encode(GlossaryLibrary library, GlossaryFormat format) {
    final text = switch (format) {
      GlossaryFormat.txt => library.content,
      GlossaryFormat.json => jsonEncode({
        'name': library.name,
        'content': library.content,
      }),
      GlossaryFormat.tsv =>
        const LineSplitter()
            .convert(library.content)
            .map((line) {
              if (line.contains('\t')) throw const FormatException();
              final at = line.indexOf('=>');
              if (at <= 0 || line.substring(at + 2).trim().isEmpty) return line;
              return '${line.substring(0, at).trim()}\t${line.substring(at + 2).trim()}';
            })
            .join('\n'),
    };
    final data = utf8.encode(text);
    if (data.length > maxBytes) throw const FormatException();
    return data;
  }

  Future<ImportedGlossary?> pick() async {
    if (Platform.isAndroid) {
      final item = await NativePlatformBridge.importGlossary();
      if (item == null) return null;
      return decode(item['name'] as String, item['data'] as Uint8List);
    }
    final selected = await NativePlatformBridge.pickGlossaryPath();
    if (selected == null) return null;
    final data = await File(selected)
        .openRead(0, maxBytes + 1)
        .fold(
          BytesBuilder(copy: false),
          (builder, bytes) => builder..add(bytes),
        );
    return decode(selected, data.takeBytes());
  }

  Future<String?> save(GlossaryLibrary library, GlossaryFormat format) async {
    final bytes = encode(library, format);
    final safe = library.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final stem = 'FolioFerry-$safe';
    final name = '$stem.${format.name}';
    if (Platform.isAndroid) {
      return await NativePlatformBridge.exportGlossary(name, bytes)
          ? name
          : null;
    }
    final folder = await PlatformUtils.pickDirectory();
    if (folder == null) return null;
    for (int n = 1; n <= 1000; n++) {
      final file = File(
        path.join(folder, n == 1 ? name : '$stem ($n).${format.name}'),
      );
      try {
        await file.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      } catch (_) {
        await file.delete();
        rethrow;
      }
    }
    throw const FileSystemException('No available filename');
  }
}
