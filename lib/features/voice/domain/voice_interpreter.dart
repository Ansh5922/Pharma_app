/// Joins the parser and the matcher and decides what the app may do on its
/// own. Rule (from the brief): nothing is written unless the match is
/// confident (>= 0.85 and clearly ahead), OR the user taps a choice.
library;

import '../../../core/search/fuzzy.dart';
import '../../inventory/domain/pack_units.dart';
import 'transliteration.dart';
import 'voice_intent.dart';
import 'voice_matcher.dart';
import 'voice_numbers.dart';

/// A spoken quantity turned into base units for one product.
class QtyResolution {
  const QtyResolution({
    required this.level,
    required this.count,
    required this.qtyBase,
    required this.spokenQty,
    required this.spokenUnit,
    this.problem,
  });

  final PackLevel level;
  final SpokenQty count;

  /// Null when the quantity cannot be used ([problem] says why).
  final int? qtyBase;
  final bool spokenQty;
  final bool spokenUnit;
  final String? problem;

  String get label => '$count ${pluralUnit(level.name, count.isWhole ? count.whole : 2)}';
  bool get isExplicit => spokenQty && spokenUnit;
}

/// Base units for [cmd] on a product packed as [pack]. A missing quantity
/// means 1; a missing unit means the product's usual sale pack (strip).
QtyResolution resolveQty(ParsedCommand cmd, PackUnits pack) {
  final count = cmd.qty ?? const SpokenQty(1);
  PackLevel level;
  String? problem;
  if (cmd.unit == null) {
    level = pack.defaultSale;
  } else {
    final l = pack.level(cmd.unit!);
    if (l != null) {
      level = l;
    } else if (const {'tablet', 'capsule', 'piece'}.contains(cmd.unit)) {
      // "goli" for a capsule: the loose unit, whatever this product calls it.
      level = pack.base;
    } else {
      level = pack.defaultSale;
      problem = 'This medicine is not kept in ${pluralUnit(cmd.unit!, 2)}. '
          'It is counted in ${pluralUnit(pack.base.name, 2)}'
          '${pack.levels.length > 1 ? ' and ${pluralUnit(pack.defaultSale.name, 2)}' : ''}.';
    }
  }
  final base = count.toBase(level.unitsPer);
  if (base == null && problem == null) {
    problem = '$count ${pluralUnit(level.name, 2)} is not a whole number of ${pluralUnit(pack.base.name, 2)}. '
        'Please say it in ${pluralUnit(pack.base.name, 2)}.';
  } else if (base != null && base <= 0 && problem == null) {
    problem = 'Quantity must be more than zero.';
  }
  return QtyResolution(
    level: level,
    count: count,
    qtyBase: problem == null ? base : null,
    spokenQty: cmd.qty != null,
    spokenUnit: cmd.unit != null,
    problem: problem,
  );
}

class Interpretation {
  const Interpretation(this.command, this.match);

  /// The command, after moving a misread "strength" to the quantity.
  final ParsedCommand command;
  final VoiceMatchResult match;
}

class VoiceInterpreter {
  const VoiceInterpreter({this.parser = const VoiceIntentParser()});
  final VoiceIntentParser parser;

  /// [billOpen]: a bill is on screen, so "Dolo do patta" (no verb, but a
  /// quantity and a medicine) means sell it on this bill.
  Interpretation interpret(String transcript, VoiceProductMatcher matcher, {bool billOpen = false}) {
    var cmd = parser.parse(transcript);
    final noVerb = cmd.intent == VoiceIntent.stockOf ||
        (cmd.intent == VoiceIntent.unknown && cmd.problem?.startsWith('Say what') == true);
    if (billOpen && noVerb && cmd.qty != null && cmd.productTokens.isNotEmpty) {
      cmd = ParsedCommand(
        transcript: cmd.transcript,
        normalized: cmd.normalized,
        intent: VoiceIntent.sell,
        qty: cmd.qty,
        unit: cmd.unit,
        productTokens: cmd.productTokens,
      );
    }
    if (!cmd.intent.needsProduct || cmd.productTokens.isEmpty) {
      return Interpretation(cmd, VoiceMatchResult.none);
    }
    var match = matcher.match(cmd.productTokens);

    // "Crocin 2 becha": was "2" the strength or the quantity? If no product
    // has that number and no quantity was said, it is the quantity.
    final numbers = cmd.productTokens.where(isNumeric).toList();
    if (cmd.qty == null && numbers.length == 1) {
      final n = numbers.single;
      final bestHasIt = match.best?.entry.tokens.contains(n) ?? false;
      if (!bestHasIt) {
        final without = [for (final t in cmd.productTokens) if (t != n) t];
        if (without.isNotEmpty) {
          final alt = matcher.match(without);
          if (alt.confidence >= match.confidence) {
            final qty = findNumbers([n]).firstOrNull?.value;
            return Interpretation(cmd.copyWith(qty: qty, productTokens: without), alt);
          }
        }
      }
    }
    return Interpretation(cmd, match);
  }

  /// May a stock change be applied without the user tapping anything?
  /// Only with a confident match, a quantity AND unit that were actually
  /// said, and a recogniser that was not unsure.
  static bool canAutoApply(Interpretation i, QtyResolution? q, {double? asrConfidence}) {
    final intent = i.command.intent;
    if (intent != VoiceIntent.addStock && intent != VoiceIntent.sell) return false;
    if (!i.match.isConfident || q == null || q.qtyBase == null || !q.isExplicit) return false;
    if (asrConfidence != null && asrConfidence < 0.5) return false;
    return true;
  }

  /// Should picking [chosenId] teach the app the heard phrase?
  /// Yes when we misheard (the phrase is not part of the product's own name:
  /// "kosin" for Crocin 650) or a confident match was wrong. No when the user
  /// only chose between variants ("crocin" -> which Crocin?), or "crocin"
  /// would always mean one of them.
  static bool shouldLearnAlias(Interpretation i, int chosenId, String chosenNorm) {
    final phrase = i.command.productTokens.where((t) => !isNumeric(t)).join(' ');
    if (phrase.isEmpty) return false;
    final best = i.match.best;
    if (best != null && i.match.isConfident && best.productId != chosenId) return true;
    final name = foldSpelling(chosenNorm.replaceAll(' ', ''));
    return !name.contains(foldSpelling(phrase.replaceAll(' ', '')));
  }
}
