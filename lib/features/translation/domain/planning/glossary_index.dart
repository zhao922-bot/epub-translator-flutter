/// Selects glossary rules whose mandatory literal occurs in the input.
/// The caller still performs the exact word-boundary and markup checks.
/// An empty literal keeps a rule eligible for every input.
final class GlossaryIndex {
  static String longestPart(Iterable<String> parts) {
    var best = '';
    for (final part in parts) {
      if (part.length > best.length) best = part;
    }
    return best;
  }

  GlossaryIndex(Iterable<String> literals)
    : _literals = List.unmodifiable(literals) {
    if (_literals.length < 12) return;
    // Index a rare three-unit slice of each literal. Counting a bounded
    // prefix prevents long notes from building an index of the whole text.
    final frequency = <int, int>{};
    for (final word in _literals) {
      for (var i = 0; i + 2 < word.length && i < 32; i++) {
        final key = _key(word, i);
        frequency[key] = (frequency[key] ?? 0) + 1;
      }
    }
    for (var j = 0; j < _literals.length; j++) {
      final word = _literals[j];
      if (word.length < 3) {
        _short.add(j);
        continue;
      }
      var key = _key(word, 0);
      for (
        var i = 1;
        i + 2 < word.length && i < 32 && frequency[key]! > 1;
        i++
      ) {
        final other = _key(word, i);
        if (frequency[other]! < frequency[key]!) key = other;
      }
      (_byKey[key] ??= []).add(j);
    }
  }

  final List<String> _literals;
  final _byKey = <int, List<int>>{};
  final _short = <int>[];

  // Collisions only add candidates, never remove them. Use a small integer
  // on both 32- and 64-bit hosts, without allocating substrings per position.
  static int _key(String text, int i) =>
      ((text.codeUnitAt(i) * 257 + text.codeUnitAt(i + 1)) * 257 +
          text.codeUnitAt(i + 2)) &
      0x3fffffff;

  /// Sorted indices retain priority, alias grouping and duplicate entries.
  List<int> candidates(String text) {
    if (_byKey.isEmpty) {
      return [
        for (var i = 0; i < _literals.length; i++)
          if (text.contains(_literals[i])) i,
      ];
    }
    // Each entry belongs to a single bucket. Collect each bucket once,
    // even when the same slice repeats thousands of times.
    final matches = <int>[..._short];
    Set<int>? seen;
    for (var i = 0; i + 2 < text.length; i++) {
      final key = _key(text, i);
      final bucket = _byKey[key];
      if (bucket != null && (seen ??= <int>{}).add(key)) {
        matches.addAll(bucket);
      }
    }
    return [
      for (final i in matches)
        if (text.contains(_literals[i])) i,
    ]..sort();
  }
}
