/// Identify an explicit billing denial before ordinary rate-limit handling.
/// The returned flag never exposes provider messages to logs or UI.
bool isApiBillingFailure(int? status, Object? body) {
  if (status == 402) return true;
  if (!const {400, 403, 422, 429}.contains(status)) return false;
  return mentionsBillingDenial(body);
}

bool mentionsBillingDenial(Object? body) {
  return RegExp(
    r'insufficient[ _-]?(?:quota|balance|credits?|funds)|billing[ _-]?hard[ _-]?limit|(?:quota|credits?|balance)[ _-]?(?:exhausted|depleted)|exceeded your current quota|payment[ _-]?required|余额不足|余额或可用额度不足|额度不足|额度已用尽',
  ).hasMatch((body ?? '').toString().toLowerCase());
}
