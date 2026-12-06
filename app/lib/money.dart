/// Money, in integer kobo.
///
/// The catalogue carries whole-naira prices, which is fine for a price tag but
/// not for a percentage: 2.5% of ₦2,999 is ₦74.975, and in whole naira that
/// fraction has nowhere to go. Every figure derived from a price is computed in
/// kobo here and only turned into text at the edge.
///
/// This mirrors `quote_fees()` in migration 0002 and `_shared/fees.ts` in the
/// edge functions. The server's quote is authoritative — what the app shows is a
/// preview so the buyer is not surprised on the payment page, and `pay` returns
/// the real figures before the buyer is sent to Bachs.
library;

const int kKobo = 100;

/// Agora's schedule, approved 6 December 2026.
const int kBuyerRateBp = 250; // 2.5%
const int kSellerRateBp = 250; // 2.5%
const int kBuyerFlatKobo = 150 * kKobo; // ₦150

/// Days the money is held after a confirmed delivery before it releases itself.
const int kHoldDays = 7;

/// Half away from zero, matching the database and the edge functions, so the
/// three never round the same half-kobo in different directions.
int applyRate(int kobo, int basisPoints) {
  final exact = kobo * basisPoints / 10000;
  return exact < 0 ? -(-exact).round() : exact.round();
}

/// What Agora adds on top of the product price.
int buyerFeeKobo(int subtotalKobo) =>
    applyRate(subtotalKobo, kBuyerRateBp) + kBuyerFlatKobo;

/// What Agora deducts from the seller's proceeds.
int sellerFeeKobo(int subtotalKobo) => applyRate(subtotalKobo, kSellerRateBp);

/// ₦1,234 when the kobo are zero, ₦1,234.98 when they are not.
///
/// Printing ".00" on every price makes a catalogue look like a spreadsheet;
/// hiding a real 98 kobo makes a total look wrong when the buyer adds it up.
String nairaK(int kobo) {
  final neg = kobo < 0;
  final abs = kobo.abs();
  final whole = abs ~/ kKobo;
  final rem = abs % kKobo;
  final s = whole.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  final tail = rem == 0 ? '' : '.${rem.toString().padLeft(2, '0')}';
  return '${neg ? '-' : ''}₦$b$tail';
}

/// How the buyer pays. On Bachs a transfer is 1.5% capped at ₦2,000 and a card
/// is 2% with no published cap, so on a ₦1,000,000 order the card costs Agora
/// about ₦18,500 more. Transfer is the default for that reason alone.
enum PayMethod { bankTransfer, card }

extension PayMethodWire on PayMethod {
  String get wire => this == PayMethod.card ? 'card' : 'bank_transfer';
}
