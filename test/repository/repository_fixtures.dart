import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_cache_store.dart';
import 'package:epub_translator_flutter/features/translation/domain/planning/footnote_batch_planner.dart';
import 'package:flutter_test/flutter_test.dart';

class RetryOnceBatchAdapter implements HttpClientAdapter {
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    if (fetchCount == 1) {
      return ResponseBody.fromString(
        jsonEncode(<String, Object?>{'error': 'temporary overload'}),
        500,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        },
      );
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': <Object?>[
                  <String, Object?>{
                    'id': 'block-1',
                    'html': '<p>Translated text.</p>',
                  },
                ],
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

/// Every request answers with a non-JSON gateway error page: a proxy that
/// returns HTML instead of the chat-completions object. Both the batch and
/// the per-block request path must treat this as a deterministic parse
/// failure (TranslationParseException), not a transport error.
class GatewayHtmlAdapter implements HttpClientAdapter {
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    return ResponseBody.fromString(
      '<html><body><h1>502 Bad Gateway</h1></body></html>',
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/html'],
      },
    );
  }
}

class RateLimitThenSuccessBatchAdapter implements HttpClientAdapter {
  RateLimitThenSuccessBatchAdapter({required this.rateLimitResponses});

  final int rateLimitResponses;
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    if (fetchCount <= rateLimitResponses) {
      return ResponseBody.fromString(
        jsonEncode(<String, Object?>{'error': 'rate limit'}),
        429,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        },
      );
    }

    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final Map<String, dynamic> payload =
        jsonDecode((messages.last as Map<String, dynamic>)['content'] as String)
            as Map<String, dynamic>;
    final List<dynamic> blocks = payload['blocks'] as List<dynamic>;

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': blocks
                    .cast<Map<String, dynamic>>()
                    .map(
                      (Map<String, dynamic> block) => <String, Object?>{
                        'id': block['id'],
                        'html': '<p>Translated after rate limit.</p>',
                      },
                    )
                    .toList(),
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class RecordingBatchAdapter implements HttpClientAdapter {
  Map<String, dynamic>? lastRequestBody;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    lastRequestBody =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final Map<String, dynamic> request = lastRequestBody!;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final Map<String, dynamic> payload =
        jsonDecode((messages.last as Map<String, dynamic>)['content'] as String)
            as Map<String, dynamic>;
    final List<dynamic> blocks = payload['blocks'] as List<dynamic>;

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': blocks
                    .cast<Map<String, dynamic>>()
                    .map(
                      (Map<String, dynamic> block) => <String, Object?>{
                        'id': block['id'],
                        'html': '<p>Translated ${block['id']}</p>',
                      },
                    )
                    .toList(),
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class FootnoteResponseAdapter implements HttpClientAdapter {
  FootnoteResponseAdapter(this.responseBlocks);

  final List<Map<String, Object?>> responseBlocks;
  Map<String, dynamic>? lastPayload;
  Map<String, dynamic>? lastRequestBody;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    lastRequestBody = request;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;
    try {
      lastPayload = jsonDecode(userContent) as Map<String, dynamic>;
    } on FormatException {
      return ResponseBody.fromString(
        jsonEncode(<String, Object?>{
          'choices': <Object?>[
            <String, Object?>{
              'message': <String, Object?>{
                'content': '```text\nunsafe fallback wrapper\n```',
              },
            },
          ],
        }),
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        },
      );
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': responseBlocks,
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

/// A cache store whose writes always fail, simulating a full disk or a
/// revoked permission. Reads fall through to the real store.
class AlwaysFailingCacheStore extends TranslationCacheStore {
  @override
  Future<void> putBlockTranslation(
    String cacheKey,
    String translatedHtml,
  ) async {
    throw const FileSystemException('disk is full (test double)');
  }
}

class MixedProtocolAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final Map<String, dynamic> payload =
        jsonDecode((messages.last as Map<String, dynamic>)['content'] as String)
            as Map<String, dynamic>;
    payloads.add(payload);
    final List<Map<String, dynamic>> blocks =
        (payload['blocks'] as List<dynamic>).cast<Map<String, dynamic>>();
    final List<Map<String, Object?>> responseBlocks = blocks
        .map((block) {
          final String id = block['id'] as String;
          if (block.containsKey('slots')) {
            return <String, Object?>{
              'id': id,
              'slots': (block['slots'] as List<dynamic>)
                  .cast<Map<String, dynamic>>()
                  .map(
                    (Map<String, dynamic> slot) => <String, Object?>{
                      'id': slot['id'],
                      'text': slot['id'] == 's1'
                          ? '<script>alert("slot")</script>尾部译文'
                          : '$id 译文',
                    },
                  )
                  .toList(growable: false),
            };
          }
          return <String, Object?>{'id': id, 'html': '<p>普通译文</p>'};
        })
        .toList(growable: false);
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': responseBlocks,
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class ResidualDegradeAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final String rawRequest = utf8.decode(builder.takeBytes());
    final Map<String, dynamic> request =
        jsonDecode(rawRequest) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last['content'] as String?)?.trim() ?? '';
    final bool batchMode = userContent.startsWith('{');
    final Object? content;
    if (batchMode) {
      final Map<String, dynamic> payload =
          jsonDecode(userContent) as Map<String, dynamic>;
      final List<dynamic> blocks =
          payload['blocks'] as List<dynamic>? ?? <dynamic>[];
      content = jsonEncode(<String, Object?>{
        'blocks': <Object?>[
          for (final dynamic block in blocks)
            <String, Object?>{
              'id': block['id'],
              'html': _htmlFor(block['html']),
            },
        ],
      });
      payloads.add(<String, dynamic>{'mode': 'batch'});
    } else {
      content = _htmlFor(userContent);
      payloads.add(<String, dynamic>{'mode': 'single'});
    }
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': content},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }

  String _htmlFor(Object? sourceHtml) {
    final String source = '$sourceHtml'.toLowerCase();
    if (source.contains('sovereign individual') ||
        source.contains('untranslated')) {
      return '<p>This sentence still has many English words remaining '
          'untranslated in the result.</p>';
    }
    return '<p>已翻译。</p>';
  }
}

class ProtectedSlotSplitAdapter implements HttpClientAdapter {
  final List<List<String>> requestIds = <List<String>>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final Map<String, dynamic> payload =
        jsonDecode((messages.last as Map<String, dynamic>)['content'] as String)
            as Map<String, dynamic>;
    final List<Map<String, dynamic>> blocks =
        (payload['blocks'] as List<dynamic>).cast<Map<String, dynamic>>();
    requestIds.add(
      blocks
          .map((Map<String, dynamic> block) => block['id'] as String)
          .toList(growable: false),
    );

    final bool dropLast = blocks.length > 1;
    final Iterable<Map<String, dynamic>> returned = dropLast
        ? blocks.take(blocks.length - 1)
        : blocks;
    final List<Map<String, Object?>> responseBlocks = returned
        .map((block) {
          final String blockId = block['id'] as String;
          return <String, Object?>{
            'id': blockId,
            'slots': (block['slots'] as List<dynamic>)
                .map((Object? rawSlot) {
                  final Map<String, dynamic> slot =
                      rawSlot as Map<String, dynamic>;
                  return <String, Object?>{
                    'id': slot['id'],
                    'text': blockId == 'protected-a' ? '第一段译文' : '第二段译文',
                  };
                })
                .toList(growable: false),
          };
        })
        .toList(growable: false);

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': responseBlocks,
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class ProtectedSlotPlainFallbackAdapter implements HttpClientAdapter {
  ProtectedSlotPlainFallbackAdapter({
    this.plainResponses = const <String>['第一段译文', '结尾译文'],
  });

  final List<String> plainResponses;
  final List<String> plainInputs = <String>[];
  final List<String> plainSystemPrompts = <String>[];
  int strictRequestCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String systemPrompt =
        (messages.first as Map<String, dynamic>)['content'] as String;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    Object? responseContent;
    try {
      final Object? decoded = jsonDecode(userContent);
      if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
        strictRequestCount += 1;
        responseContent = jsonEncode(<String, Object?>{
          'blocks': const <Object?>[],
        });
      }
    } on FormatException {
      // Individual-slot fallback intentionally sends plain source text.
    }

    if (responseContent == null) {
      plainInputs.add(userContent);
      plainSystemPrompts.add(systemPrompt);
      final int responseIndex = plainInputs.length - 1;
      responseContent = responseIndex < plainResponses.length
          ? plainResponses[responseIndex]
          : plainResponses.last;
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': responseContent},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class ProtectedSlotQualityRetryAdapter implements HttpClientAdapter {
  int strictRequestCount = 0;
  final List<String> plainInputs = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    Object responseContent;
    try {
      final Object? decoded = jsonDecode(userContent);
      if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
        strictRequestCount += 1;
        responseContent = jsonEncode(<String, Object?>{
          'blocks': const <Object?>[],
        });
      } else {
        throw const FormatException();
      }
    } on FormatException {
      plainInputs.add(userContent);
      final int index = plainInputs.length - 1;
      responseContent = switch (index) {
        0 => 'Read this sentence right now.',
        1 => '第二段已经翻译。',
        2 => '第一段已经翻译。',
        _ => '第二段已经翻译。',
      };
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': responseContent},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

/// The strict batch reply is always empty (forcing the individual-slot
/// fallback); the second slot's first attempt fails with a transient 429.
class ProtectedSlotFlakySecondSlotAdapter implements HttpClientAdapter {
  int strictRequestCount = 0;
  final Map<String, int> plainRequestCounts = <String, int>{};
  bool secondSlotFailedOnce = false;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    Object responseContent;
    try {
      final Object? decoded = jsonDecode(userContent);
      if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
        strictRequestCount += 1;
        responseContent = jsonEncode(<String, Object?>{
          'blocks': const <Object?>[],
        });
      } else {
        throw const FormatException();
      }
    } on FormatException {
      plainRequestCounts.update(
        userContent,
        (int count) => count + 1,
        ifAbsent: () => 1,
      );
      if (userContent == 'Translate this tail too.' && !secondSlotFailedOnce) {
        secondSlotFailedOnce = true;
        return ResponseBody.fromString(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{'message': 'rate limited'},
          }),
          429,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>[Headers.jsonContentType],
          },
        );
      }
      responseContent = userContent == 'Read this sentence right now.'
          ? '第一段已经翻译。'
          : '第二段已经翻译。';
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': responseContent},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

/// The strict batch endpoint answers with a JSON array instead of the
/// chat-completions object (as a misbehaving gateway might); plain slot
/// requests translate normally.
class ProtectedSlotNonJsonBatchAdapter implements HttpClientAdapter {
  final List<int> strictBlockCounts = <int>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    Object? decoded;
    try {
      decoded = jsonDecode(userContent);
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
      strictBlockCounts.add((decoded['blocks'] as List<dynamic>).length);
      // A JSON array: not a chat-completions object, so the client reports a
      // deterministic TranslationParseException instead of a TypeError.
      return ResponseBody.fromString(
        '["not", "a", "map"]',
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        },
      );
    }

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': '该槽位已经翻译。'},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class ProtectedSlotAlwaysResidualAdapter implements HttpClientAdapter {
  int strictRequestCount = 0;
  int plainRequestCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    try {
      final Object? decoded = jsonDecode(userContent);
      if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
        strictRequestCount += 1;
        final List<dynamic> blocks = decoded['blocks'] as List<dynamic>;
        return ResponseBody.fromString(
          jsonEncode(<String, Object?>{
            'choices': <Object?>[
              <String, Object?>{
                'message': <String, Object?>{
                  'content': jsonEncode(<String, Object?>{
                    'blocks': <Object?>[
                      for (final dynamic block in blocks)
                        <String, Object?>{
                          'id': block['id'],
                          'slots': <Object?>[
                            for (final dynamic slot
                                in block['slots'] as List<dynamic>)
                              <String, Object?>{
                                'id': slot['id'],
                                'text':
                                    'This English sentence never gets translated.',
                              },
                          ],
                        },
                    ],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>[Headers.jsonContentType],
          },
        );
      }
      throw const FormatException();
    } on FormatException {
      plainRequestCount += 1;
      // Individual-slot fallback: keep the source English so the rendered
      // block still fails the residual-quality gate on every attempt.
      return ResponseBody.fromString(
        jsonEncode(<String, Object?>{
          'choices': <Object?>[
            <String, Object?>{
              'message': <String, Object?>{
                'content': 'This English sentence never gets translated.',
              },
            },
          ],
        }),
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>[Headers.jsonContentType],
        },
      );
    }
  }
}

class ProtectedSlotPayloadTooLargeAdapter implements HttpClientAdapter {
  int strictRequestCount = 0;
  int plainRequestCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;

    try {
      final Object? decoded = jsonDecode(userContent);
      if (decoded is Map<String, dynamic> && decoded.containsKey('blocks')) {
        strictRequestCount += 1;
        return ResponseBody.fromString(
          jsonEncode(<String, Object?>{
            'choices': <Object?>[
              <String, Object?>{
                'message': <String, Object?>{
                  'content': jsonEncode(<String, Object?>{
                    'blocks': const <Object?>[],
                  }),
                },
              },
            ],
          }),
          200,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>[Headers.jsonContentType],
          },
        );
      }
    } on FormatException {
      // Individual-slot fallback uses plain text rather than JSON.
    }

    plainRequestCount += 1;
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{'error': 'payload too large'}),
      413,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class HtmlFootnotePayloadTooLargeAdapter implements HttpClientAdapter {
  int requestCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount += 1;
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{'error': 'payload too large'}),
      413,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class ResidualThenTranslatedBatchAdapter extends SequencedHtmlBatchAdapter {
  ResidualThenTranslatedBatchAdapter()
    : super(
        const <String>[
          '<p>This sentence still has many English words remaining untranslated in the result.</p>',
          '<p>这句话已经翻译完成。</p>',
        ],
        translatedById: const <String, String>{
          'block-2': '<p>这一段首次翻译就通过了。</p>',
        },
      );
}

class ProperNounBatchAdapter implements HttpClientAdapter {
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(<String, Object?>{
                'blocks': <Object?>[
                  <String, Object?>{
                    'id': 'block-1',
                    'html': '<p>Alice 在 EPUB 和 API 文档中找到了线索。</p>',
                  },
                ],
              }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class SequencedHtmlBatchAdapter implements HttpClientAdapter {
  SequencedHtmlBatchAdapter(
    this.responses, {
    this.translatedById = const <String, String>{},
  });

  final List<String> responses;
  final Map<String, String> translatedById;
  final List<String> userContents = <String>[];
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;
    userContents.add(userContent);
    final List<dynamic>? blocks = userContent.startsWith('{')
        ? (jsonDecode(userContent) as Map<String, dynamic>)['blocks']
              as List<dynamic>
        : null;

    fetchCount += 1;
    final int responseIndex = fetchCount <= responses.length
        ? fetchCount - 1
        : responses.length - 1;
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': blocks == null
                  ? responses[responseIndex]
                  : jsonEncode(<String, Object?>{
                      'blocks': <Object?>[
                        for (final dynamic block in blocks)
                          <String, Object?>{
                            'id': block['id'],
                            'html':
                                translatedById[block['id']] ??
                                responses[responseIndex],
                          },
                      ],
                    }),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class EmptyThenValidHtmlAdapter implements HttpClientAdapter {
  EmptyThenValidHtmlAdapter({this.alwaysEmpty = false});

  final bool alwaysEmpty;
  int fetchCount = 0;
  int batchRequestCount = 0;
  int singleRequestCount = 0;
  final List<String> userContents = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final String userContent =
        (messages.last as Map<String, dynamic>)['content'] as String;
    userContents.add(userContent);
    fetchCount += 1;
    final bool batchMode = userContent.trimLeft().startsWith('{');
    final Object content;
    if (batchMode) {
      batchRequestCount += 1;
      final Map<String, dynamic> payload =
          jsonDecode(userContent) as Map<String, dynamic>;
      final List<dynamic> blocks = payload['blocks'] as List<dynamic>;
      content = jsonEncode(<String, Object?>{
        'blocks': <Object?>[
          <String, Object?>{
            'id': (blocks.single as Map<String, dynamic>)['id'],
            'html': '',
          },
        ],
      });
    } else {
      singleRequestCount += 1;
      content = alwaysEmpty || singleRequestCount == 1
          ? ''
          : '<p>这句话已经翻译完成。</p>';
    }
    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': content},
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

class AlwaysReceiveTimeoutAdapter implements HttpClientAdapter {
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    if (requestStream != null) {
      await for (final Uint8List _ in requestStream) {}
    }
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.receiveTimeout,
      message: 'simulated receive timeout',
    );
  }
}

class AlwaysConnectionTimeoutAdapter implements HttpClientAdapter {
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount += 1;
    if (requestStream != null) {
      await for (final Uint8List _ in requestStream) {}
    }
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionTimeout,
      message: 'simulated connection timeout',
    );
  }
}

class RecordingMemoryAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final BytesBuilder builder = BytesBuilder();
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        builder.add(chunk);
      }
    }
    final Map<String, dynamic> request =
        jsonDecode(utf8.decode(builder.takeBytes())) as Map<String, dynamic>;
    final List<dynamic> messages = request['messages'] as List<dynamic>;
    final Map<String, dynamic> payload =
        jsonDecode((messages.last as Map<String, dynamic>)['content'] as String)
            as Map<String, dynamic>;
    payloads.add(payload);

    final Object responsePayload = switch (payload['kind']) {
      'initialBookMemory' => <String, Object?>{
        'bookSummary': 'A mystery about a locked hallway.',
        'styleGuide': <String>['Keep character names consistent.'],
        'glossary': <Object?>[
          <String, String>{'source': 'Alice', 'target': '艾丽丝'},
        ],
        'recentChapters': <Object?>[],
      },
      'chapterMemory' => <String, Object?>{
        'title': (payload['chapter'] as Map<String, dynamic>)['title'],
        'summary': 'Alice found a brass key.',
        'continuityNotes': <String>['The brass key should stay important.'],
        'glossary': <Object?>[
          <String, String>{'source': 'brass key', 'target': '黄铜钥匙'},
        ],
      },
      _ => throw StateError('Unexpected memory payload: ${payload['kind']}'),
    };

    return ResponseBody.fromString(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{
              'content': jsonEncode(responsePayload),
            },
          },
        ],
      }),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      },
    );
  }
}

InspectedChapter fixtureChapter({
  required String path,
  required String title,
  required ChapterCategory category,
  required String text,
  bool includeInTranslation = true,
}) {
  return InspectedChapter(
    path: path,
    title: title,
    body: text,
    originalHtml: '<html><body><p>$text</p></body></html>',
    blocks: <ExtractedBlock>[
      ExtractedBlock(
        id: '$path#0',
        tagName: 'p',
        sourceHtml: '<p>$text</p>',
        sourceText: text,
      ),
    ],
    category: category,
    recommendedForTranslation: true,
    includeInTranslation: includeInTranslation,
  );
}

/// One malformed footnote-batch case: the model's reply plus the map the
/// translator is expected to produce for it (model replies keyed by their
/// exact request ids, degraded blocks falling back to source HTML).
class MalformedFootnoteCase {
  const MalformedFootnoteCase({required this.response, required this.expected});

  final List<Map<String, Object?>> response;
  final Map<String, String> expected;
}

FootnoteBlockReference footnoteReference(
  int chapterIndex,
  String text, {
  String? sourceHtml,
}) {
  final InspectedChapter chapter = fixtureChapter(
    path: 'OPS/Text/note-$chapterIndex-fn.xhtml',
    title: 'Footnote ${chapterIndex + 1}',
    category: ChapterCategory.reference,
    text: text,
  );
  return FootnoteBlockReference(
    chapterIndex: chapterIndex,
    chapter: chapter,
    block: ExtractedBlock(
      id: 'p-1',
      tagName: 'p',
      sourceHtml: sourceHtml ?? '<p>$text</p>',
      sourceText: text,
    ),
  );
}
