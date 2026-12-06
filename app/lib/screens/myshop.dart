/// Opening a shop and listing what you sell, from inside the app.
///
/// Everything here writes to the real database. A shop created on this screen
/// is live the moment it is saved, and a product added to it is on the shop
/// front for everyone.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../data.dart';
import '../live.dart';
import '../icons.dart';
import '../nav.dart';
import '../state.dart';
import '../theme.dart';
import '../widgets.dart';

class MyShopScreen extends StatefulWidget {
  const MyShopScreen({super.key});
  @override
  State<MyShopScreen> createState() => _MyShopScreenState();
}

class _MyShopScreenState extends State<MyShopScreen> {
  bool loading = true;
  Map<String, dynamic>? store;
  List<Product> mine = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      store = await myStore();
      if (store != null) mine = await fetchMyProducts(store!['id'] as String);
    } catch (_) {
      // Keep whatever was on screen rather than blanking it.
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    }
    if (store == null) return OpenShopScreen(onOpened: _load);

    final s = store!;
    final verified = s['status'] == 'verified';
    return AppPage(
      title: 'My shop',
      bottom: Btn('Add a product', icon: 'plus', onTap: () async {
        await go(AddProductScreen(storeId: s['id'] as String));
        _load();
      }),
      children: [
        const SizedBox(height: 6),
        Text(s['name'] as String? ?? 'My shop', style: ts(24, w: w6, h: 1.2)),
        const SizedBox(height: 4),
        Row(children: [
          Text('agoramarket.ng/${s['handle']}', style: ts(13.5, c: C.muted)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: verified ? C.green50 : const Color(0xFFFDF4E4),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(verified ? 'Approved' : 'Under review',
                style: ts(11.5, w: w6, c: verified ? C.green : const Color(0xFF9A6508))),
          ),
        ]),
        const SizedBox(height: 22),
        if (mine.isEmpty)
          const NoteBox(
            kind: 'blue',
            icon: 'store',
            title: 'Nothing listed yet',
            body: 'Add your first product. It appears on the Agora shop front straight away.',
          )
        else ...[
          Text('${mine.length} product${mine.length == 1 ? '' : 's'}', style: ts(13, c: C.muted)),
          const SizedBox(height: 12),
          for (final p in mine) ...[
            Row(children: [
              ProductArt(p, width: 64, aspect: 1.15),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p.name, style: ts(14.5, w: w6), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('${p.cat} · ${p.stock} in stock', style: ts(12.5, c: C.muted)),
                ]),
              ),
              Text(naira(p.price), style: ts(15, w: w7)),
            ]),
            const SizedBox(height: 14),
          ],
        ],
      ],
    );
  }
}

/// The form that opens a shop. One screen, because a seller who has to tap
/// through four of them before selling anything usually does not finish.
class OpenShopScreen extends StatefulWidget {
  final VoidCallback onOpened;
  const OpenShopScreen({super.key, required this.onOpened});
  @override
  State<OpenShopScreen> createState() => _OpenShopScreenState();
}

class _OpenShopScreenState extends State<OpenShopScreen> {
  final name = TextEditingController();
  final handle = TextEditingController();
  final about = TextEditingController();
  final city = TextEditingController();
  final state = TextEditingController();
  final phone = TextEditingController();
  bool saving = false;
  String? err;

  @override
  void dispose() {
    for (final c in [name, handle, about, city, state, phone]) { c.dispose(); }
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => err = null);
    if (name.text.trim().isEmpty) {
      setState(() => err = 'Give your shop a name.');
      return;
    }
    if (!RegExp(r'^[a-z0-9]{3,30}$').hasMatch(handle.text.trim().toLowerCase())) {
      setState(() => err = 'Your link can use letters and numbers only, three or more.');
      return;
    }
    setState(() => saving = true);
    try {
      await openStore(
        handle: handle.text,
        name: name.text,
        description: about.text,
        city: city.text,
        state: state.text,
        phone: phone.text,
      );
      if (!mounted) return;
      toast('Your shop is open.', icon: 'check');
      widget.onOpened();
    } catch (e) {
      final s = e.toString();
      setState(() => err = s.contains('duplicate')
          ? 'That link is taken. Try another one.'
          : 'Could not open the shop. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(saving ? 'Opening…' : 'Open my shop', onTap: saving ? null : _open),
        children: [
          const SizedBox(height: 6),
          Text('Open your shop', style: ts(25, w: w6, h: 1.2)),
          const SizedBox(height: 6),
          Text('This is what buyers see. You can change any of it later.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'Shop name', ctrl: name, hint: 'Ìlú Leatherworks'),
          const SizedBox(height: 16),
          Field(
            label: 'Your link',
            ctrl: handle,
            hint: 'iluleather',
            prefix: 'agoramarket.ng/',
            caps: TextCapitalization.none,
          ),
          const SizedBox(height: 16),
          Field(label: 'What do you sell?', ctrl: about, lines: 3,
              hint: 'Hand-stitched leather bags from Aba.', optional: true),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Field(label: 'City', ctrl: city, hint: 'Aba', optional: true)),
            const SizedBox(width: 12),
            Expanded(child: Field(label: 'State', ctrl: state, hint: 'Abia', optional: true)),
          ]),
          const SizedBox(height: 16),
          Field(
            label: 'Pickup phone',
            ctrl: phone,
            hint: '0803 000 0000',
            keyboard: TextInputType.phone,
            optional: true,
          ),
          const SizedBox(height: 6),
          Text('The courier calls this number when collecting a parcel.',
              style: ts(12.5, c: C.muted, h: 1.45)),
          if (err != null) ...[const SizedBox(height: 16), ErrText(err)],
        ],
      );
}

class AddProductScreen extends StatefulWidget {
  final String storeId;
  const AddProductScreen({super.key, required this.storeId});
  @override
  State<AddProductScreen> createState() => _AddProductScreenState();
}

class _AddProductScreenState extends State<AddProductScreen> {
  final name = TextEditingController();
  final price = TextEditingController();
  final cat = TextEditingController();
  final stock = TextEditingController(text: '1');
  final about = TextEditingController();
  Uint8List? photo;
  String? photoName;
  bool saving = false;
  String? err;

  @override
  void dispose() {
    for (final c in [name, price, cat, stock, about]) { c.dispose(); }
    super.dispose();
  }

  Future<void> _pick() async {
    try {
      final x = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1400,
        imageQuality: 82,
      );
      if (x == null) return;
      final bytes = await x.readAsBytes();
      if (mounted) setState(() { photo = bytes; photoName = x.name; });
    } catch (_) {
      if (mounted) toast('Could not open your photos.', icon: 'info');
    }
  }

  Future<void> _add() async {
    setState(() => err = null);
    final naira = double.tryParse(price.text.replaceAll(RegExp(r'[^\d.]'), '')) ?? 0;
    if (name.text.trim().isEmpty) {
      setState(() => err = 'Give the product a name.');
      return;
    }
    if (naira <= 0) {
      setState(() => err = 'Enter a price above zero.');
      return;
    }
    setState(() => saving = true);
    try {
      var images = <String>[];
      if (photo != null) {
        try {
          images = [await uploadProductPhoto(photo!, photoName ?? 'photo.jpg')];
        } catch (_) {
          // The listing matters more than the picture. Say so and carry on.
          if (mounted) toast('The photo did not upload. Adding without it.', icon: 'info');
        }
      }
      await addProduct(
        storeId: widget.storeId,
        name: name.text,
        // Prices are typed in naira and stored in kobo, which is the only unit
        // the database knows.
        priceKobo: (naira * 100).round(),
        description: about.text,
        category: cat.text,
        stock: int.tryParse(stock.text.trim()) ?? 1,
        images: images,
      );
      if (!mounted) return;
      toast('Added to your shop.', icon: 'check');
      back();
    } catch (_) {
      if (mounted) {
        setState(() => err = 'Could not add it. Check your connection and try again.');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: 'Add a product',
        bottom: Btn(saving ? 'Adding…' : 'Add to my shop', onTap: saving ? null : _add),
        children: [
          const SizedBox(height: 6),
          Field(label: 'Product name', ctrl: name, hint: 'Leather tote bag'),
          const SizedBox(height: 16),
          Field(
            label: 'Price in naira',
            ctrl: price,
            hint: '32000',
            keyboard: TextInputType.number,
            prefix: '₦',
            formatters: [FilteringTextInputFormatter.digitsOnly],
          ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Field(label: 'Category', ctrl: cat, hint: 'Bags', optional: true)),
            const SizedBox(width: 12),
            Expanded(child: Field(
              label: 'How many?',
              ctrl: stock,
              keyboard: TextInputType.number,
              formatters: [FilteringTextInputFormatter.digitsOnly],
            )),
          ]),
          const SizedBox(height: 16),
          Field(label: 'Description', ctrl: about, lines: 3, optional: true,
              hint: 'Full-grain leather, hand-stitched, with an inner zip pocket.'),
          const SizedBox(height: 20),
          Text('Photo', style: ts(13, c: C.muted)),
          const SizedBox(height: 8),
          Pressable(
            onTap: _pick,
            child: Container(
              height: 150,
              width: double.infinity,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: C.bg,
                border: Border.all(color: C.line),
                borderRadius: BorderRadius.circular(16),
              ),
              child: photo == null
                  ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Ic('camera', size: 26, color: C.muted),
                      const SizedBox(height: 8),
                      Text('Add a photo', style: ts(14, w: w5)),
                      const SizedBox(height: 2),
                      Text('One clear photo in daylight sells better than five dark ones.',
                          style: ts(12, c: C.muted), textAlign: TextAlign.center),
                    ])
                  : Image.memory(photo!, fit: BoxFit.cover),
            ),
          ),
          if (photo != null) ...[
            const SizedBox(height: 8),
            TextBtn('Choose a different photo', onTap: _pick),
          ],
          if (err != null) ...[const SizedBox(height: 16), ErrText(err)],
        ],
      );
}
