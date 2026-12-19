/// Pack hierarchy for a product and exact integer conversion to/from base units.
///
/// Example: tablet (1) < strip (15) < box (150).
/// 49 base units -> "3 strips + 4 tablets".
class PackLevel {
  const PackLevel(this.name, this.unitsPer, {this.isDefaultSale = false})
      : assert(unitsPer > 0);

  final String name;
  final int unitsPer;
  final bool isDefaultSale;

  @override
  String toString() => 'PackLevel($name x$unitsPer)';
}

class PackUnits {
  PackUnits(List<PackLevel> levels)
      : levels = List.unmodifiable(
            [...levels]..sort((a, b) => a.unitsPer.compareTo(b.unitsPer))) {
    if (this.levels.isEmpty || this.levels.first.unitsPer != 1) {
      throw ArgumentError('A pack hierarchy needs exactly one base level (unitsPer = 1)');
    }
    for (var i = 1; i < this.levels.length; i++) {
      if (this.levels[i].unitsPer == this.levels[i - 1].unitsPer) {
        throw ArgumentError('Duplicate pack size ${this.levels[i].unitsPer}');
      }
    }
  }

  /// Convenience for the common tablet/strip/box case.
  factory PackUnits.standard({
    required String base,
    int? perStrip,
    String stripName = 'strip',
    int? stripsPerBox,
    String boxName = 'box',
  }) {
    final l = <PackLevel>[PackLevel(base, 1)];
    if (perStrip != null && perStrip > 1) {
      l.add(PackLevel(stripName, perStrip, isDefaultSale: true));
      if (stripsPerBox != null && stripsPerBox > 1) {
        l.add(PackLevel(boxName, perStrip * stripsPerBox));
      }
    }
    return PackUnits(l);
  }

  /// Sorted ascending by size; `levels.first` is the base unit.
  final List<PackLevel> levels;

  PackLevel get base => levels.first;

  PackLevel get defaultSale =>
      levels.firstWhere((l) => l.isDefaultSale, orElse: () => levels.length > 1 ? levels[1] : base);

  /// Finds a level by name or a known synonym ("patta" -> strip). Case-insensitive.
  PackLevel? level(String name) {
    final canonical = canonicalUnit(name);
    for (final l in levels) {
      if (canonicalUnit(l.name) == canonical) return l;
    }
    return null;
  }

  /// Name of the level holding exactly [unitsPer] base units ("strip"),
  /// e.g. for labelling a price "per strip". Falls back to "15 units".
  String levelName(int unitsPer) =>
      levels.where((l) => l.unitsPer == unitsPer).firstOrNull?.name ?? '$unitsPer units';

  /// Converts `qty` of `levelName` to base units. Throws if the level is unknown.
  int toBase(int qty, String levelName) {
    final l = level(levelName);
    if (l == null) {
      throw ArgumentError('Unknown pack "$levelName" (has: ${levels.map((e) => e.name).join(', ')})');
    }
    return qty * l.unitsPer;
  }

  /// Splits base units into (level, count) parts, largest first.
  /// Levels larger than [maxLevel] are not used (e.g. show strips, not boxes).
  List<(PackLevel, int)> split(int baseQty, {String? maxLevel}) {
    if (baseQty == 0) return [(base, 0)];
    final negative = baseQty < 0;
    var rest = baseQty.abs();
    final maxUnits = maxLevel == null ? null : level(maxLevel)?.unitsPer;
    final parts = <(PackLevel, int)>[];
    for (final l in levels.reversed) {
      if (maxUnits != null && l.unitsPer > maxUnits) continue;
      final n = rest ~/ l.unitsPer;
      if (n > 0) {
        parts.add((l, negative ? -n : n));
        rest -= n * l.unitsPer;
      }
    }
    return parts;
  }

  /// Human display: "3 strips + 4 tablets". Boxes are skipped by default
  /// because chemists count strips on the shelf.
  String format(int baseQty, {String? maxLevel, bool useBoxes = false}) {
    if (baseQty < 0) {
      final pos = format(-baseQty, maxLevel: maxLevel, useBoxes: useBoxes);
      return pos.contains('+') ? '−($pos)' : '−$pos';
    }
    final cap = maxLevel ?? (useBoxes || levels.length < 3 ? null : levels[levels.length - 2].name);
    final parts = split(baseQty, maxLevel: cap);
    return parts.map((p) => '${p.$2} ${pluralUnit(p.$1.name, p.$2)}').join(' + ');
  }
}

/// Medicine forms offered in the product form.
const kProductForms = [
  'tablet', 'capsule', 'syrup', 'suspension', 'drops', 'injection', 'vial', 'cream', 'ointment',
  'gel', 'powder', 'sachet', 'inhaler', 'respule', 'spray', 'balm', 'soap', 'piece',
];

/// Base (smallest sellable) unit for a form; syrups are sold by the bottle.
String baseUnitForForm(String form) => switch (form.toLowerCase()) {
      'tablet' => 'tablet',
      'capsule' => 'capsule',
      'syrup' || 'suspension' || 'drops' || 'spray' => 'bottle',
      'cream' || 'ointment' || 'gel' => 'tube',
      'balm' || 'powder' || 'soap' => 'piece',
      'injection' || 'vial' => 'vial',
      'sachet' => 'sachet',
      'inhaler' => 'inhaler',
      'respule' => 'respule',
      _ => 'piece',
    };

/// Builds a pack hierarchy from simple numbers:
/// [unitsPerPack] base units in one [packName] (15 tablets per strip, or 120
/// per bottle) and [packsPerBox] packs per box. For items with no inner pack
/// (syrups), [packsPerBox] is units per box.
PackUnits buildPackUnits({
  required String base,
  int unitsPerPack = 1,
  String packName = 'strip',
  int packsPerBox = 0,
}) {
  if (unitsPerPack > 1) {
    return PackUnits.standard(base: base, perStrip: unitsPerPack, stripName: packName, stripsPerBox: packsPerBox);
  }
  if (packsPerBox > 1) {
    return PackUnits([PackLevel(base, 1, isDefaultSale: true), PackLevel('box', packsPerBox)]);
  }
  return PackUnits([PackLevel(base, 1, isDefaultSale: true)]);
}

const _unitSynonyms = <String, String>{
  'tablet': 'tablet', 'tablets': 'tablet', 'tab': 'tablet', 'tabs': 'tablet',
  'goli': 'tablet', 'goliyan': 'tablet', 'goliya': 'tablet', 'golī': 'tablet',
  'capsule': 'capsule', 'capsules': 'capsule', 'cap': 'capsule', 'caps': 'capsule',
  'strip': 'strip', 'strips': 'strip', 'patta': 'strip', 'patte': 'strip',
  'pattey': 'strip', 'patti': 'strip', 'pata': 'strip', 'pate': 'strip', 'patha': 'strip',
  'box': 'box', 'boxes': 'box', 'dabba': 'box', 'dabbe': 'box', 'dibba': 'box',
  'dibbe': 'box', 'dabbi': 'box', 'carton': 'box', 'packet': 'box', 'pack': 'box',
  'bottle': 'bottle', 'bottles': 'bottle', 'shishi': 'bottle', 'sheeshi': 'bottle',
  'shishiyan': 'bottle', 'botal': 'bottle', 'bottal': 'bottle',
  'piece': 'piece', 'pieces': 'piece', 'pc': 'piece', 'pcs': 'piece', 'nag': 'piece',
  'tube': 'tube', 'tubes': 'tube', 'vial': 'vial', 'vials': 'vial',
  'sachet': 'sachet', 'sachets': 'sachet', 'puri': 'sachet', 'pudiya': 'sachet',
  'ml': 'ml', 'inhaler': 'inhaler', 'inhalers': 'inhaler',
};

/// Canonical unit name for a spoken/written unit word ("patta" -> "strip").
String canonicalUnit(String word) {
  final w = word.trim().toLowerCase();
  return _unitSynonyms[w] ?? w;
}

/// Is `word` a recognised unit word (any language)?
bool isUnitWord(String word) => _unitSynonyms.containsKey(word.trim().toLowerCase());

String pluralUnit(String unit, int count) {
  if (count.abs() == 1 || unit == 'ml') return unit;
  if (unit.endsWith('x') || unit.endsWith('s') || unit.endsWith('ch')) return '${unit}es';
  return '${unit}s';
}
