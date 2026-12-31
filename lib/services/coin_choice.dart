/// Picks the coins for a payment so that an address is emptied when it pays:
/// what stays behind on it would be tied to the payment anyway.
///
/// Null when the coins do not cover [amountSats] and the fee. [feeFor] gives
/// the fee for a number of inputs, [feeOk] whether that fee is acceptable.
/// Coins the payment does not need are added only up to [maxInputs] inputs.
List<Map<String, dynamic>>? chooseCoins(
  List<Map<String, dynamic>> coins, {
  required int amountSats,
  required int Function(int inputs) feeFor,
  required bool Function(int inputs) feeOk,
  int maxInputs = 120,
}) {
  int sats(Map<String, dynamic> c) => ((c['amount'] as num).toDouble() * 1e8).round();
  int total(Iterable<Map<String, dynamic>> list) => list.fold(0, (sum, c) => sum + sats(c));

  final groups = <Object?, List<Map<String, dynamic>>>{};
  for (final c in coins) {
    (groups[c['address']] ??= []).add(c);
  }
  final sorted = groups.values.toList()..sort((a, b) => total(a).compareTo(total(b)));
  for (final g in sorted) {
    g.sort((a, b) => sats(b).compareTo(sats(a)));
  }

  /// The largest coins of [from], in order, until the payment is covered.
  ({List<Map<String, dynamic>> need, Set<Object?> touched})? cover(
      Iterable<List<Map<String, dynamic>>> from) {
    final need = <Map<String, dynamic>>[];
    var sum = 0;
    for (final g in from) {
      for (final c in g) {
        need.add(c);
        sum += sats(c);
        if (sum >= amountSats + feeFor(need.length)) {
          return (need: need, touched: {for (final n in need) n['address']});
        }
      }
    }
    return null;
  }

  // One address that can pay alone, the one with the least on it; otherwise
  // as few addresses as possible.
  var found = sorted.map((g) => cover([g])).where((f) => f != null).firstOrNull;
  found ??= cover(sorted.reversed);
  if (found == null) return null;

  final touched = found.touched;
  final all = [for (final c in coins) if (touched.contains(c['address'])) c];
  if (all.length <= found.need.length) return found.need;
  final covered = total(all) >= amountSats + feeFor(all.length);
  return covered && all.length <= maxInputs && feeOk(all.length) ? all : found.need;
}

/// Addresses that keep coins after a payment with exactly the [picked] coins
/// ("txid:vout").
int addressesLeftBehind(List<Map<String, dynamic>> coins, Set<String> picked) {
  bool isPicked(Map<String, dynamic> c) => picked.contains('${c['txid']}:${c['vout']}');
  final paying = {for (final c in coins) if (isPicked(c)) c['address']};
  return {
    for (final c in coins)
      if (!isPicked(c) && paying.contains(c['address'])) c['address'],
  }.length;
}
