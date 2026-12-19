import 'dart:convert';

import '../../../core/db/app_database.dart';
import '../domain/shop_profile.dart';

const kSettingShopProfile = 'shop_profile';
const kSettingCurrentUser = 'current_user_id';
const kSettingBillDraft = 'bill_draft';

class SettingsRepository {
  SettingsRepository(this.db);
  final AppDatabase db;

  Future<ShopProfile> shopProfile() async {
    final raw = await db.getSetting(kSettingShopProfile);
    if (raw == null) return const ShopProfile();
    try {
      return ShopProfile.fromJson(jsonDecode(raw) as Map<String, Object?>);
    } on FormatException {
      return const ShopProfile();
    }
  }

  Future<void> saveShopProfile(ShopProfile p) => db.putSetting(
        kSettingShopProfile,
        jsonEncode(p.copyWith(invoicePrefix: ShopProfile.cleanPrefix(p.invoicePrefix)).toJson()),
      );

  Future<String?> billDraft() => db.getSetting(kSettingBillDraft);

  Future<void> saveBillDraft(String? json) async {
    if (json == null) {
      await (db.delete(db.settings)..where((s) => s.key.equals(kSettingBillDraft))).go();
    } else {
      await db.putSetting(kSettingBillDraft, json);
    }
  }
}
