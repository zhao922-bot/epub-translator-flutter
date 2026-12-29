/// Proves a depth bound for a narrow subset of XHTML. A false result requests
/// the regular token scanner, including for malformed or unfamiliar markup.
/// This does not validate XML, parse the document, or construct a DOM.
///
/// Every tag accepted here must be one whole token of epubMarkupTokens.
/// Opening and closing names must balance exactly. Counting even HTML void
/// elements as normal elements can only overestimate depth on this subset.
bool hasSimpleXhtmlNesting(String text, int maxDepth) {
  if (maxDepth < 0) return false;
  final stack = <String>[];
  var position = -1;
  while ((position = text.indexOf('<', position + 1)) >= 0) {
    if (++position == text.length) return false;
    if (text.startsWith('?xml ', position)) {
      position = text.indexOf('>', position + 5);
      if (position < 1 || text.codeUnitAt(position - 1) != 63) return false;
      continue;
    }
    const doctype = '!DOCTYPE html>';
    if (text.startsWith(doctype, position)) {
      position += doctype.length - 1;
      continue;
    }
    final closing = text.codeUnitAt(position) == 47;
    if (closing) position++;
    final start = position;
    var local = position;
    // ASCII NCName with at most one namespace prefix. Full XML names,
    // comments, CDATA and other declarations go through the token parser.
    for (var part = 0; part < 2; part++) {
      if (position >= text.length) return false;
      local = position;
      final lead = text.codeUnitAt(position++);
      if (!_letter(lead) && lead != 95) return false;
      while (position < text.length) {
        final c = text.codeUnitAt(position);
        if (!_letter(c) &&
            !(c >= 48 && c <= 57) &&
            c != 95 &&
            c != 46 &&
            c != 45) {
          break;
        }
        position++;
      }
      if (position >= text.length) return false;
      if (text.codeUnitAt(position) != 58) break;
      if (part == 1) return false;
      position++;
    }
    final name = text.substring(start, position);
    if (position - local == 5 || position - local == 6) {
      final tag = text.substring(local, position).toLowerCase();
      if (tag == 'script' || tag == 'style') return false;
    }
    final boundary = text.codeUnitAt(position);
    if (boundary != 62 &&
        boundary != 47 &&
        boundary != 32 &&
        boundary != 9 &&
        boundary != 10 &&
        boundary != 13) {
      return false;
    }
    // Only an unquoted '>' ends a tag. An unquoted '<' would put the
    // original scanner back into token search, so we cannot skip it.
    while (position < text.length) {
      final c = text.codeUnitAt(position);
      if (c == 62) break;
      if (c == 60) return false;
      if (c == 39 || c == 34) {
        position = text.indexOf(c == 34 ? '"' : "'", position + 1);
        if (position < 0) return false;
      }
      position++;
    }
    if (position >= text.length) return false;
    if (closing) {
      if (stack.isEmpty || stack.removeLast() != name) return false;
    } else if (text.codeUnitAt(position - 1) != 47) {
      if (stack.length >= maxDepth) return false;
      stack.add(name);
    }
  }
  return stack.isEmpty;
}

bool _letter(int unit) => (unit | 32) >= 97 && (unit | 32) <= 122;
