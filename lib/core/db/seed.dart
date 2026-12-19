import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../features/inventory/domain/pack_units.dart';
import '../text_normalizer.dart';
import 'app_database.dart';

const kSettingDeviceId = 'device_id';
const kSettingSeededVersion = 'seed_version';
const kSeedVersion = 1;

/// Base unit name for a product form ("syrup" is sold by the bottle).
String baseUnitForForm(String form) => switch (form.toLowerCase()) {
      'tablet' => 'tablet',
      'capsule' => 'capsule',
      'syrup' || 'drops' || 'spray' => 'bottle',
      'cream' || 'ointment' || 'gel' => 'tube',
      'balm' || 'powder' => 'piece',
      'injection' || 'vial' => 'vial',
      'sachet' => 'sachet',
      'inhaler' => 'inhaler',
      'respule' => 'respule',
      _ => 'piece',
    };

/// Builds pack levels from a seed row's numbers.
/// `unitsPerPack` = tablets per strip (or bottle of 120 tablets),
/// `packsPerBox` = strips per box; for non-strip items `packsPerBox` = units per box.
PackUnits packUnitsForSeed(String form, int unitsPerPack, int packsPerBox, String packName) {
  final base = baseUnitForForm(form);
  if (unitsPerPack > 1) {
    return PackUnits.standard(
      base: base,
      perStrip: unitsPerPack,
      stripName: packName,
      stripsPerBox: packsPerBox,
    );
  }
  if (packsPerBox > 1) {
    return PackUnits([PackLevel(base, 1, isDefaultSale: true), PackLevel('box', packsPerBox)]);
  }
  return PackUnits([PackLevel(base, 1, isDefaultSale: true)]);
}

String hashPin(String pin) => sha256.convert(utf8.encode('chemistvoice-pin:$pin')).toString();

/// Idempotent first-launch setup: device id, default users, medicine catalogue.
class Seeder {
  Seeder(this.db);
  final AppDatabase db;

  Future<String> ensureDeviceId() async {
    final existing = await db.getSetting(kSettingDeviceId);
    if (existing != null) return existing;
    final id = const Uuid().v4();
    await db.putSetting(kSettingDeviceId, id);
    return id;
  }

  /// Demo PINs: owner 1234, staff 0000 (changeable later in Settings).
  Future<void> ensureUsers() async {
    final count = await db.users.count().getSingle();
    if (count > 0) return;
    await db.batch((b) => b.insertAll(db.users, [
          UsersCompanion.insert(name: 'Owner', role: UserRole.owner, pinHash: hashPin('1234')),
          UsersCompanion.insert(name: 'Staff', role: UserRole.staff, pinHash: hashPin('0000')),
        ]));
  }

  /// Inserts the bundled catalogue once. [json] is the asset content.
  Future<int> seedProducts(String json) async {
    final done = await db.getSetting(kSettingSeededVersion);
    if (done != null) return 0;
    final rows = (jsonDecode(json) as Map<String, dynamic>)['rows'] as List;
    var inserted = 0;
    await db.transaction(() async {
      for (final raw in rows) {
        final r = raw as List;
        final name = r[0] as String;
        final strength = r[1] as String;
        final form = r[2] as String;
        final composition = r[3] as String;
        final perPack = (r[4] as num).toInt();
        final perBox = (r[5] as num).toInt();
        final packName = r.length > 6 ? r[6] as String : 'strip';
        final gst = r.length > 7 ? (r[7] as num) : 5;
        final pid = await db.into(db.products).insert(ProductsCompanion.insert(
              name: name,
              nameNorm: productSearchKey(name, strength),
              strength: Value(strength),
              form: form,
              composition: Value(composition),
              compositionNorm: Value(normalizeText(composition)),
              gstBp: Value((gst * 100).round()),
            ));
        final pack = packUnitsForSeed(form, perPack, perBox, packName);
        for (final l in pack.levels) {
          await db.into(db.packLevels).insert(PackLevelsCompanion.insert(
                productId: pid,
                name: l.name,
                unitsPer: l.unitsPer,
                isDefaultSale: Value(l.isDefaultSale),
              ));
        }
        inserted++;
      }
      await db.putSetting(kSettingSeededVersion, '$kSeedVersion');
    });
    return inserted;
  }
}
