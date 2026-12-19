/// Shop details printed on invoices. Stored as JSON in the settings table.
class ShopProfile {
  const ShopProfile({
    this.name = 'My Medical Store',
    this.address = '',
    this.phone = '',
    this.gstin = '',
    this.dlNumbers = '',
    this.invoicePrefix = 'CV',
    this.footer = 'Thank you. Get well soon!',
  });

  final String name;
  final String address;
  final String phone;
  final String gstin;

  /// Drug licence numbers (Form 20B / 21B), printed on every bill.
  final String dlNumbers;

  /// Invoice number prefix: PREFIX/2627/00001.
  final String invoicePrefix;
  final String footer;

  bool get isGstRegistered => gstin.trim().isNotEmpty;

  /// False until the owner has filled in the shop details once.
  bool get isConfigured => name != const ShopProfile().name || address.isNotEmpty || phone.isNotEmpty;

  ShopProfile copyWith({
    String? name,
    String? address,
    String? phone,
    String? gstin,
    String? dlNumbers,
    String? invoicePrefix,
    String? footer,
  }) =>
      ShopProfile(
        name: name ?? this.name,
        address: address ?? this.address,
        phone: phone ?? this.phone,
        gstin: gstin ?? this.gstin,
        dlNumbers: dlNumbers ?? this.dlNumbers,
        invoicePrefix: invoicePrefix ?? this.invoicePrefix,
        footer: footer ?? this.footer,
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'address': address,
        'phone': phone,
        'gstin': gstin,
        'dl': dlNumbers,
        'prefix': invoicePrefix,
        'footer': footer,
      };

  static ShopProfile fromJson(Map<String, Object?> j) => ShopProfile(
        name: j['name'] as String? ?? 'My Medical Store',
        address: j['address'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        gstin: j['gstin'] as String? ?? '',
        dlNumbers: j['dl'] as String? ?? '',
        invoicePrefix: j['prefix'] as String? ?? 'CV',
        footer: j['footer'] as String? ?? '',
      );

  /// Keeps invoice numbers within GST's 16-character limit: PREFIX/2627/00001.
  static String cleanPrefix(String p) {
    final s = p.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (s.isEmpty) return 'CV';
    return s.length > 4 ? s.substring(0, 4) : s;
  }
}
