/// A prefix bounded by UTF-16 code units without splitting a surrogate pair.
/// Existing malformed input is retained for the caller's normal validation.
String unicodeSafePrefix(String value, int maxCodeUnits) {
  if (maxCodeUnits <= 0) return '';
  if (value.length <= maxCodeUnits) return value;
  var end = maxCodeUnits;
  final previous = value.codeUnitAt(end - 1);
  final next = value.codeUnitAt(end);
  if (previous >= 0xD800 &&
      previous <= 0xDBFF &&
      next >= 0xDC00 &&
      next <= 0xDFFF) {
    end--;
  }
  return value.substring(0, end);
}

/// A window bounded by `[start, end)` UTF-16 code units without splitting
/// a surrogate pair at either edge.
String unicodeSafeSlice(String value, int start, int end) {
  int safeStart = start < 0 ? 0 : start;
  int safeEnd = end > value.length ? value.length : end;
  if (safeStart > 0 && safeStart < value.length) {
    final prev = value.codeUnitAt(safeStart - 1);
    final curr = value.codeUnitAt(safeStart);
    if (prev >= 0xD800 && prev <= 0xDBFF && curr >= 0xDC00 && curr <= 0xDFFF) {
      safeStart++;
    }
  }
  if (safeEnd > safeStart && safeEnd < value.length) {
    final prev = value.codeUnitAt(safeEnd - 1);
    final curr = value.codeUnitAt(safeEnd);
    if (prev >= 0xD800 && prev <= 0xDBFF && curr >= 0xDC00 && curr <= 0xDFFF) {
      safeEnd--;
    }
  }
  if (safeEnd <= safeStart) return '';
  return value.substring(safeStart, safeEnd);
}
