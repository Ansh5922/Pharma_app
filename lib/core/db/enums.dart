/// Enums persisted as TEXT via drift `textEnum`. Never rename a value:
/// the enum name is what is stored in the database.
library;

enum MovementType { purchase, sale, quickSale, adjustment, returned, undo }

enum StockSource { manual, voice, image, barcode, system }

enum UserRole { owner, staff }

enum PaymentMode { cash, upi, credit }

enum SaleStatus { completed, cancelled }

enum PurchaseStatus { completed, cancelled }

enum KhataKind { creditSale, payment, adjustment }

/// Mandatory reasons for manual stock adjustment (feature G).
enum AdjustReason { damage, expiry, countCorrection, other }

extension AdjustReasonLabel on AdjustReason {
  String get label => switch (this) {
        AdjustReason.damage => 'Damaged',
        AdjustReason.expiry => 'Expired',
        AdjustReason.countCorrection => 'Count correction',
        AdjustReason.other => 'Other',
      };
}
