import 'dart:async';
import 'dart:math';

/// Only serially opened book ledgers may share this per-session allowance.
/// The active ledger reserves against both caps before each physical attempt.
class BatchBudget {
  BatchBudget({int limit = 0}) : _limit = max(0, limit);

  int _limit;
  int _spent = 0;
  bool _refused = false;

  int get limit => _limit;
  int get spent => _spent;
  bool get exhausted => limit > 0 && spent >= limit;
  bool get refused => _refused;

  /// A null balance means unlimited. A zero balance admits no further spend.
  int? get remaining => limit > 0 ? max(0, limit - spent) : null;

  void setLimit(int limit) {
    _limit = max(0, limit);
    resetRefusal();
  }

  void resetRefusal() => _refused = false;
  void refuse() => _refused = true;
  void record(int tokens) => _spent += max(0, tokens);

  static final Object _key = Object();
  static BatchBudget? get current => Zone.current[_key] as BatchBudget?;

  Future<T> run<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_key: this});
}
