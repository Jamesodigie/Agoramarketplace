/// The live backend: real accounts, real shops, real products.
///
/// Everything in here talks to Agora's Supabase project. The catalogue the app
/// shows is whatever sellers have actually listed, not the sample products the
/// prototype carried.
///
/// The URL and key are compiled in by CI (`--dart-define`). The key is the
/// publishable one and is meant to ship inside a client; row-level security is
/// what protects the data, which is why every table has it.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'data.dart';

const String kApiUrl = String.fromEnvironment('AGORA_API');
const String kApiKey = String.fromEnvironment('AGORA_KEY');

/// False when the app was built without the backend compiled in. The app then
/// says so plainly rather than showing empty screens and letting people guess.
bool get liveConfigured => kApiUrl.isNotEmpty && kApiKey.isNotEmpty;

SupabaseClient get db => Supabase.instance.client;

Future<void> startLive() async {
  if (!liveConfigured) return;
  await Supabase.initialize(url: kApiUrl, anonKey: kApiKey);
}

Session? get session => liveConfigured ? db.auth.currentSession : null;
bool get signedIn => session != null;
String? get myId => session?.user.id;

// ───────────────────────────────────────────────────────── accounts

/// Sends the six-digit code. The name and role ride along as metadata so the
/// database trigger can create the profile at the moment the account is made.
Future<void> sendCode(String email, {required String name, required String role}) =>
    db.auth.signInWithOtp(
      email: email.trim(),
      shouldCreateUser: true,
      data: {'full_name': name.trim(), 'role': role},
    );

Future<void> confirmCode(String email, String code) => db.auth.verifyOTP(
      email: email.trim(),
      token: code,
      type: OtpType.email,
    );

Future<void> signOutLive() => db.auth.signOut();

/// Email and password, for when the code cannot be emailed.
///
/// Supabase's built-in sender is rate limited and, on a new project, refuses
/// addresses outside the project's own team until custom SMTP is configured.
/// That is an infrastructure limit, not something the app can retry its way
/// out of, so there has to be a way in that sends no email at all.
Future<void> signUpWithPassword(String email, String password,
    {required String name, required String role}) async {
  await db.auth.signUp(
    email: email.trim(),
    password: password,
    data: {'full_name': name.trim(), 'role': role},
  );
  // When "Confirm email" is on, signUp returns no session. Signing in straight
  // after succeeds only once the address is confirmed, so the caller is told
  // plainly rather than being left on a spinner.
  if (db.auth.currentSession == null) {
    await db.auth.signInWithPassword(email: email.trim(), password: password);
  }
}

Future<void> signInWithPassword(String email, String password) =>
    db.auth.signInWithPassword(email: email.trim(), password: password);

/// The signed-in person's profile row, or null before the trigger has run.
Future<Map<String, dynamic>?> myProfile() async {
  final id = myId;
  if (id == null) return null;
  return await db.from('profiles').select().eq('id', id).maybeSingle();
}

/// The shop this person owns, if they have opened one.
Future<Map<String, dynamic>?> myStore() async {
  final id = myId;
  if (id == null) return null;
  return await db.from('stores').select().eq('owner_id', id).maybeSingle();
}

Future<void> openStore({
  required String handle,
  required String name,
  String description = '',
  String city = '',
  String state = '',
  String phone = '',
}) async {
  await db.from('stores').insert({
    'owner_id': myId,
    'handle': handle.trim().toLowerCase(),
    'name': name.trim(),
    'description': description.trim(),
    'city': city.trim(),
    'state': state.trim(),
    'pickup_phone': phone.trim(),
  });
}

Future<void> addProduct({
  required String storeId,
  required String name,
  required int priceKobo,
  String description = '',
  String category = 'General',
  int stock = 1,
  List<String> images = const [],
}) async {
  await db.from('products').insert({
    'store_id': storeId,
    'name': name.trim(),
    'description': description.trim(),
    'category': category.trim().isEmpty ? 'General' : category.trim(),
    'price_kobo': priceKobo,
    'stock': stock,
    'images': images,
  });
}

/// Uploads a product photo and returns its public URL.
///
/// The path starts with the seller's own id because the storage policy only
/// lets somebody write into a folder named after themselves.
Future<String> uploadProductPhoto(Uint8List bytes, String filename) async {
  final safe = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final path = '$myId/${DateTime.now().millisecondsSinceEpoch}-$safe';
  await db.storage.from('product-images').uploadBinary(path, bytes);
  return db.storage.from('product-images').getPublicUrl(path);
}

// ───────────────────────────────────────────────────────── catalogue

/// Everything on sale, newest first. Row-level security means this returns only
/// products of verified shops, so there is no filtering to get wrong here.
Future<List<Product>> fetchCatalogue() async {
  if (!liveConfigured) return const [];
  final rows = await db
      .from('products')
      .select('*, stores(name, handle)')
      .eq('active', true)
      .order('created_at', ascending: false)
      .limit(120);
  return [for (final r in rows as List) _toProduct(r as Map<String, dynamic>)];
}

Future<List<Product>> fetchMyProducts(String storeId) async {
  final rows = await db
      .from('products')
      .select('*, stores(name, handle)')
      .eq('store_id', storeId)
      .order('created_at', ascending: false);
  return [for (final r in rows as List) _toProduct(r as Map<String, dynamic>)];
}

Product _toProduct(Map<String, dynamic> r) {
  final images = (r['images'] as List?)?.cast<String>() ?? const <String>[];
  final shop = (r['stores'] as Map?)?['name'] as String? ?? 'Agora seller';
  return Product(
    id: r['id'] as String,
    name: r['name'] as String,
    short: r['name'] as String,
    // The catalogue is priced in kobo; the prototype's Product carries naira.
    // Dividing here keeps one unit inside the app and avoids a thousand-fold
    // price on every screen that already formats `price`.
    price: ((r['price_kobo'] as num).toInt() / 100).round(),
    cat: r['category'] as String? ?? 'General',
    seller: shop,
    rating: 0,
    stock: (r['stock'] as num?)?.toInt() ?? 1,
    art: 'tote', // only used when there is no photo
    color: '#6b7684',
    bg: const Color(0xFFF4F6F9),
    sales: 0,
    about: r['description'] as String? ?? '',
    imageUrl: images.isEmpty ? null : images.first,
  );
}
