import 'package:material_ui/material_ui.dart';

import '../../../core/db/app_database.dart';

extension MovementTypeLabel on MovementType {
  String get label => switch (this) {
        MovementType.purchase => 'Purchase',
        MovementType.sale => 'Bill',
        MovementType.quickSale => 'Quick sale',
        MovementType.adjustment => 'Adjustment',
        MovementType.returned => 'Return',
        MovementType.undo => 'Undo',
      };

  IconData get icon => switch (this) {
        MovementType.purchase => Icons.move_to_inbox,
        MovementType.sale => Icons.receipt_long,
        MovementType.quickSale => Icons.flash_on,
        MovementType.adjustment => Icons.tune,
        MovementType.returned => Icons.assignment_return,
        MovementType.undo => Icons.undo,
      };
}

extension StockSourceLabel on StockSource {
  String get label => switch (this) {
        StockSource.manual => 'Manual',
        StockSource.voice => 'Voice',
        StockSource.image => 'Photo',
        StockSource.barcode => 'Barcode',
        StockSource.system => 'System',
      };
}
