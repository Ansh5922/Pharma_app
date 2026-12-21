import 'dart:io';

import 'package:chemist_voice/app/providers.dart';
import 'package:chemist_voice/features/alerts/data/alert_notifier.dart';
import 'package:chemist_voice/features/alerts/presentation/alerts_screen.dart';
import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:chemist_voice/features/voice/presentation/voice_controller.dart';
import 'package:chemist_voice/app/router.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/purchase/data/invoice_importer.dart';
import 'package:chemist_voice/features/vision/presentation/vision_providers.dart';
import 'package:chemist_voice/features/purchase/domain/invoice_review.dart';
import 'package:chemist_voice/main.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

void main() {
  late AppDatabase db;
  late BootResult boot0;

  Future<void> start(WidgetTester tester) async {
    // A typical budget Android phone: 720x1600 px at 2.0 → 360x800 dp.
    tester.view.physicalSize = const Size(720, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      boot0 = await boot(database: db, seedJson: File('assets/seed/medicines.json').readAsStringSync());
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        alertPosterProvider.overrideWithValue(_SilentPoster()),
        actorProvider.overrideWith(
            () => ActorNotifier(ActorContext(userId: boot0.userId, deviceId: boot0.deviceId))),
      ],
      child: const ChemistVoiceApp(),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    if (find.text(text).evaluate().isEmpty) {
      // Lazily built list: scroll until the item exists.
      await tester.scrollUntilVisible(find.text(text), 200, scrollable: find.byType(Scrollable).first);
    }
    final f = find.text(text).first;
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10)); // let snackbars time out
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  }

  testWidgets('home shows the main actions and the shop setup prompt', (tester) async {
    await start(tester);
    expect(find.text('New bill'), findsOneWidget);
    expect(find.text('Quick sale'), findsOneWidget);
    expect(find.text('Stock'), findsOneWidget);
    expect(find.text('Add your shop details'), findsOneWidget);
    expect(find.text('Owner'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('stock list pages through the seeded catalogue', (tester) async {
    await start(tester);
    await tapText(tester, 'Stock');
    expect(find.text('A to Z NS'), findsOneWidget); // first alphabetically
    expect(find.text('Out of stock'), findsWidgets);
    await finish(tester);
  });

  /// Buys 2 strips (30 tablets) of Dolo 650 at MRP ₹30 a strip.
  Future<(int, InventoryService)> stockDolo(WidgetTester tester) async {
    late int dolo;
    late InventoryService inv;
    await tester.runAsync(() async {
      dolo = (await (db.select(db.products)..where((p) => p.name.equals('Dolo') & p.strength.equals('650')))
              .getSingle())
          .id;
      inv = InventoryService(db, ActorContext(userId: boot0.userId, deviceId: boot0.deviceId));
      await inv.recordPurchase(PurchaseDraft(
        uuid: const Uuid().v4(),
        totalPaise: 0,
        source: StockSource.manual,
        lines: [
          PurchaseLineDraft(productId: dolo, batchNo: 'T1', expiry: DateTime(2030, 1, 31), qtyBase: 30,
              ratePaise: 2000, mrpPaise: 3000, pricePackUnits: 15, amountPaise: 4000),
        ],
      ));
    });
    return (dolo, inv);
  }

  Future<int> stockOf(WidgetTester tester, InventoryService inv, int productId) async {
    int? stock;
    await tester.runAsync(() async => stock = await inv.productStock(productId));
    return stock!;
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump(const Duration(milliseconds: 300)); // search debounce
    await tester.pumpAndSettle();
  }

  testWidgets('quick sale: find, sell one strip, then undo', (tester) async {
    await start(tester);
    final (dolo, inv) = await stockDolo(tester);

    await tapText(tester, 'Quick sale');
    await search(tester, 'dolo 650');
    await tapText(tester, 'Dolo 650');
    expect(find.text('Sell 1 strip'), findsOneWidget);

    await tapText(tester, 'Sell 1 strip');
    expect(find.textContaining('Sold 1 strip Dolo 650'), findsOneWidget);
    expect(await stockOf(tester, inv, dolo), 15);

    await tester.tap(find.text('UNDO'));
    await tester.pumpAndSettle();
    expect(await stockOf(tester, inv, dolo), 30);
    expect(find.text('Undone'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('bill: add by search, bump qty, save, stock goes down', (tester) async {
    await start(tester);
    final (dolo, inv) = await stockDolo(tester);

    await tapText(tester, 'New bill');
    expect(find.text('Search or scan to add medicines'), findsOneWidget);
    await search(tester, 'dolo');
    await tapText(tester, 'Dolo 650');
    expect(find.text('Save bill   ₹30.00'), findsOneWidget);

    await search(tester, 'dolo 650');
    await tapText(tester, 'Dolo 650'); // same medicine again → 2 strips on one line
    expect(find.text('Save bill   ₹60.00'), findsOneWidget);
    expect(find.textContaining('1 item'), findsOneWidget);

    await tester.tap(find.text('Save bill   ₹60.00'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50)); // the PDF spinner never settles
    }
    expect(find.text('Bill saved · ₹60.00 · Cash'), findsOneWidget);
    expect(await stockOf(tester, inv, dolo), 0);
    await finish(tester);
  });

  testWidgets('large system font (130%): home and a bill line still fit', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await start(tester);
    await stockDolo(tester);
    await tapText(tester, 'New bill');
    await search(tester, 'dolo 650');
    await tapText(tester, 'Dolo 650');
    expect(find.text('Save bill   ₹30.00'), findsOneWidget);
    // Any RenderFlex overflow above fails this test.
    await finish(tester);
  });

  /// Lets real async work (isolate, database) and fake-time widget work
  /// interleave until the voice controller is done thinking.
  Future<void> settleVoice(WidgetTester tester, ProviderContainer c) async {
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
      final s = c.read(voiceControllerProvider);
      if (s is! VoiceThinking && i > 5) return;
    }
  }

  testWidgets('voice: card shows name, form and new stock; Undo reverses it; choices are tappable', (tester) async {
    await start(tester);
    final (dolo, inv) = await stockDolo(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(ChemistVoiceApp)));
    final voice = container.read(voiceControllerProvider.notifier);

    voice.handleTranscript('dolo 650 do patta becha');
    await settleVoice(tester, container);
    expect(find.text('Sold 2 strips Dolo 650'), findsOneWidget);
    expect(find.text('Dolo 650 · Tablet'), findsOneWidget);
    expect(find.text('Stock now: out of stock'), findsOneWidget);
    expect(await stockOf(tester, inv, dolo), 0);

    await tester.tap(find.text('Undo'));
    await settleVoice(tester, container);
    expect(await stockOf(tester, inv, dolo), 30);

    voice.handleTranscript('dolo kitna hai');
    await settleVoice(tester, container);
    if (container.read(voiceControllerProvider) is VoiceChoose) {
      // Several Dolo strengths in the seed: tap the 650 one.
      await tester.tap(find.text('Dolo 650').last);
      await settleVoice(tester, container);
    }
    expect(container.read(voiceControllerProvider), isA<VoiceAnswer>());
    expect(find.text('2 strips'), findsOneWidget);
    await finish(tester);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('bill photo review: red row must be fixed, then one purchase is saved', (tester) async {
    await start(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(ChemistVoiceApp)));
    late int dolo;
    await tester.runAsync(() async {
      dolo = (await (db.select(db.products)..where((p) => p.name.equals('Dolo') & p.strength.equals('650'))).getSingle()).id;
      final strip = PackLevel('strip', (await (db.select(db.packLevels)
                ..where((l) => l.productId.equals(dolo) & l.name.equals('strip')))
              .getSingle())
          .unitsPer);
      ReviewRow row(String batch) => ReviewRow(itemText: 'DOLO 650 TAB', matchConfident: true, batch: batch,
          expiry: DateTime(2030, 6, 30), qty: 2, ratePaise: 2400, mrpPaise: 3000, amountPaise: 4800)
        ..choose(dolo, 'Dolo 650', strip, byUser: false);
      await db.putSetting(kSettingInvoiceDraft, '');
      await container.read(invoiceImporterProvider).saveDraft(InvoiceReviewDraft(uuid: const Uuid().v4(), photoPath: '/none.jpg', rows: [row('A1'), row('')]));
    });
    container.read(routerProvider).push('/purchase/photo');
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tapText(tester, 'Continue the bill you were checking');
    expect(find.text('Batch number is missing'), findsOneWidget);
    expect(find.text('1 to fix'), findsOneWidget);

    await tester.tap(find.text('Save purchase'));
    await tester.pump();
    expect(find.textContaining('Fix row 2 first'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    final batchFields = find.widgetWithText(TextField, 'Batch');
    await tester.ensureVisible(batchFields.at(1));
    await tester.enterText(batchFields.at(1), 'b2');
    await tester.pump();
    expect(find.text('Batch number is missing'), findsNothing);

    await tester.tap(find.text('Save purchase'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    late int stock;
    late int purchases;
    await tester.runAsync(() async {
      stock = await container.read(inventoryServiceProvider).productStock(dolo);
      purchases = (await db.select(db.purchases).get()).length;
    });
    final perStrip = (await tester.runAsync(() => (db.select(db.packLevels)
              ..where((l) => l.productId.equals(dolo) & l.name.equals('strip')))
            .getSingle()))!
        .unitsPer;
    expect(purchases, 1);
    expect(stock, 4 * perStrip);
    expect(find.textContaining('Purchase saved'), findsOneWidget);
    await finish(tester);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('reports, alerts and audit log open from home and settings', (tester) async {
    await start(tester);
    await tapText(tester, 'Reports');
    expect(find.text('Today'), findsWidgets);
    expect(find.text('Sales'), findsOneWidget);
    expect(find.text('At purchase rate'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tapText(tester, 'Alerts');
    expect(find.text('Daily reminder'), findsOneWidget);
    expect(find.textContaining('Low stock'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Audit log');
    expect(find.textContaining(RegExp(r'^\d+ entries$')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    // The backup screen waits on path_provider (no plugin in tests): pump, don't settle.
    await tester.tap(find.text('Backup and restore'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Make backup and send'), findsOneWidget);
    await finish(tester);
  });
}

class _SilentPoster implements AlertPoster {
  @override
  Future<void> init(void Function(String? payload) onTap) async {}
  @override
  Future<String?> launchPayload() async => null;
  @override
  Future<bool> enabled() async => false;
  @override
  Future<bool> requestPermission() async => false;
  @override
  Future<void> post({required int id, required String title, required String body, String? payload}) async {}
}
