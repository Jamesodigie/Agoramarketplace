/// Getting into Agora: the welcome, the two seller paths, buyer signup, and
/// signing back in.
///
/// Three decisions shape the whole file.
///
/// A seller without CAC registration is not a lesser seller. The unregistered
/// path is shorter because it asks for less, not because it offers less, and
/// nothing on screen frames it as the second-best option.
///
/// Whether a business is registered is stored on the shop, not inferred from
/// whether a field happens to be filled in. The database enforces that a
/// registered shop carries a CAC number and an unregistered one does not, so
/// the two can never quietly blur.
///
/// Nothing is sent until the last step. Each step holds its own answers, Back
/// keeps them, and a half-finished signup leaves nothing behind.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;
import '../icons.dart';
import '../live.dart';
import '../nav.dart';
import '../theme.dart';
import '../widgets.dart';
import 'shop.dart';

// ── Shared pieces ─────────────────────────────────────────────────────

/// Backend errors are written for developers. These are the ones worth
/// rewording; anything else is shown as it came, because a vague message sends
/// people to fix the wrong thing.
String friendlyError(Object e) {
  final raw = e is AuthException ? e.message : e.toString();
  final s = raw.toLowerCase();
  if (s.contains('failed host lookup') || s.contains('socketexception')) {
    return 'Agora could not reach the internet. Check your connection and try again.';
  }
  if (s.contains('rate limit') || s.contains('for security purposes')) {
    return 'Too many attempts for now. Wait a minute and try again.';
  }
  if (s.contains('already registered') || s.contains('already been registered')) {
    return 'That email already has an account. Log in instead.';
  }
  if (s.contains('invalid login')) return 'That email and password do not match.';
  if (s.contains('expired') || s.contains('invalid token')) {
    return 'That code has expired. Ask for a new one.';
  }
  if (s.contains('profiles_one_account_per_phone')) {
    return 'That phone number is already on another account.';
  }
  if (s.contains('duplicate') && s.contains('handle')) {
    return 'That shop link is taken. Try another one.';
  }
  if (s.contains('weak password') || s.contains('at least 6')) {
    return 'Use at least six characters.';
  }
  return raw;
}

/// A thin bar that fills as the steps go by. Quiet on purpose: it tells you
/// where you are without becoming the loudest thing on screen.
class StepBar extends StatelessWidget {
  final int step, total;
  const StepBar({super.key, required this.step, required this.total});
  @override
  Widget build(BuildContext context) => Row(
        children: [
          for (var i = 0; i < total; i++) ...[
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOut,
                height: 4,
                decoration: BoxDecoration(
                  color: i <= step ? C.blue : C.line,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            if (i < total - 1) const SizedBox(width: 6),
          ],
        ],
      );
}

/// A tappable card. Used wherever a choice is the whole question.
class PathCard extends StatelessWidget {
  final String icon, title, body;
  final bool picked;
  final VoidCallback onTap;
  const PathCard({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
    this.picked = false,
  });
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        scale: 0.985,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: picked ? C.blue.withValues(alpha: .06) : Colors.white,
            border: Border.all(color: picked ? C.blue : C.line, width: picked ? 1.5 : 1),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(13)),
              child: Center(child: Ic(icon, size: 21, color: C.ink)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: ts(15.5, w: w6)),
                const SizedBox(height: 2),
                Text(body, style: ts(12.8, c: C.muted, h: 1.45)),
              ]),
            ),
            Ic('chev', size: 18, color: C.muted),
          ]),
        ),
      );
}

/// How strong a password looks, in words rather than a colour nobody reads.
({int score, String label, Color colour}) passwordStrength(String p) {
  if (p.isEmpty) return (score: 0, label: '', colour: C.muted);
  var score = 0;
  if (p.length >= 8) score++;
  if (p.length >= 12) score++;
  if (RegExp(r'[A-Z]').hasMatch(p) && RegExp(r'[a-z]').hasMatch(p)) score++;
  if (RegExp(r'\d').hasMatch(p)) score++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(p)) score++;
  if (p.length < 6) return (score: 0, label: 'Too short', colour: C.red);
  if (score <= 2) return (score: 1, label: 'Weak', colour: C.red);
  if (score == 3) return (score: 2, label: 'Fair', colour: const Color(0xFF9A6508));
  if (score == 4) return (score: 3, label: 'Good', colour: C.green);
  return (score: 4, label: 'Strong', colour: C.green);
}

class StrengthBar extends StatelessWidget {
  final String password;
  const StrengthBar(this.password, {super.key});
  @override
  Widget build(BuildContext context) {
    final s = passwordStrength(password);
    if (password.isEmpty) return const SizedBox(height: 18);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(children: [
        for (var i = 0; i < 4; i++) ...[
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              height: 3,
              decoration: BoxDecoration(
                color: i < s.score ? s.colour : C.line,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          const SizedBox(width: 5),
        ],
        SizedBox(width: 52, child: Text(s.label, style: ts(11.5, w: w5, c: s.colour))),
      ]),
    );
  }
}

// ── 1 · Welcome ───────────────────────────────────────────────────────

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});
  @override
  Widget build(BuildContext context) => AppPage(
        topbar: false,
        children: [
          const SizedBox(height: 44),
          const LogoTile(size: 52),
          const SizedBox(height: 22),
          Text('Buy and sell without\nhaving to trust anyone',
              style: ts(27, w: w6, h: 1.22)),
          const SizedBox(height: 10),
          Text(
            'Your money is held until your order arrives. Nobody is paid before that.',
            style: ts(15, c: C.muted, h: 1.55),
          ),
          const SizedBox(height: 34),
          PathCard(
            icon: 'bag',
            title: 'Continue as a buyer',
            body: 'Shop from verified sellers, with your payment held in escrow.',
            onTap: () => go(const BuyerSignupScreen()),
          ),
          const SizedBox(height: 12),
          PathCard(
            icon: 'store',
            title: 'Continue as a seller',
            body: 'Open a shop and get paid once your customer confirms delivery.',
            onTap: () => go(const SellerKindScreen()),
          ),
          const SizedBox(height: 26),
          Center(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('Already have an account?', style: ts(14, c: C.muted)),
              const SizedBox(width: 6),
              TextBtn('Log in', onTap: () => go(const LoginScreen())),
            ]),
          ),
          const SizedBox(height: 28),
          Text(
            'Payments are switched off while we finish connecting the bank. '
            'Everything else is live.',
            style: ts(12.5, c: C.muted, h: 1.5),
            textAlign: TextAlign.center,
          ),
        ],
      );
}

// ── 2 · Buyer ─────────────────────────────────────────────────────────

class BuyerSignupScreen extends StatefulWidget {
  const BuyerSignupScreen({super.key});
  @override
  State<BuyerSignupScreen> createState() => _BuyerSignupScreenState();
}

class _BuyerSignupScreenState extends State<BuyerSignupScreen> {
  final name = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  final pass = TextEditingController();
  final confirm = TextEditingController();
  bool terms = false, busy = false;
  String? err;

  @override
  void dispose() {
    for (final c in [name, email, phone, pass, confirm]) { c.dispose(); }
    super.dispose();
  }

  bool get ready =>
      name.text.trim().isNotEmpty &&
      looksLikeEmail(email.text) &&
      pass.text.length >= 6 &&
      confirm.text == pass.text &&
      terms;

  Future<void> _create() async {
    setState(() => err = null);
    if (confirm.text != pass.text) {
      setState(() => err = 'The two passwords do not match.');
      return;
    }
    setState(() => busy = true);
    try {
      await signUpWithPassword(email.text, pass.text, name: name.text, role: 'buyer');
      await savePhone(phone.text);
      if (!mounted) return;
      if (signedIn) {
        goReset(const HomeScreen());
      } else {
        // Only reachable if email confirmation is turned back on later.
        go(VerifyEmailScreen(email: email.text.trim()));
      }
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(busy ? 'Creating your account…' : 'Create my account',
            onTap: busy || !ready ? null : _create),
        children: [
          const StepBar(step: 0, total: 2),
          const SizedBox(height: 22),
          Text('Create your buyer account', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('Four things and you are shopping.', style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'Full name', ctrl: name, hint: 'Ada Obi', onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(
            label: 'Email address',
            ctrl: email,
            hint: 'you@example.com',
            keyboard: TextInputType.emailAddress,
            caps: TextCapitalization.none,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 16),
          Field(
            label: 'Phone number',
            ctrl: phone,
            hint: '0803 000 0000',
            keyboard: TextInputType.phone,
            optional: true,
            formatters: [FilteringTextInputFormatter.digitsOnly],
          ),
          const SizedBox(height: 16),
          Field(
            label: 'Password',
            ctrl: pass,
            password: true,
            hint: 'At least six characters',
            onChanged: (_) => setState(() {}),
          ),
          StrengthBar(pass.text),
          const SizedBox(height: 10),
          Field(
            label: 'Confirm password',
            ctrl: confirm,
            password: true,
            onChanged: (_) => setState(() {}),
          ),
          if (confirm.text.isNotEmpty && confirm.text != pass.text)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('The two do not match yet.', style: ts(12.5, c: C.red)),
            ),
          const SizedBox(height: 18),
          _Terms(value: terms, onChanged: (v) => setState(() => terms = v)),
          if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
          const SizedBox(height: 14),
          Center(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('Already have an account?', style: ts(13.5, c: C.muted)),
              const SizedBox(width: 6),
              TextBtn('Log in', size: 13.5, onTap: () => go(const LoginScreen())),
            ]),
          ),
        ],
      );
}

class _Terms extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  const _Terms({required this.value, required this.onChanged});
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: () => onChanged(!value),
        scale: 0.99,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 22,
            height: 22,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              color: value ? C.blue : Colors.white,
              border: Border.all(color: value ? C.blue : C.line, width: 1.5),
              borderRadius: BorderRadius.circular(7),
            ),
            child: value ? const Ic('check', size: 15, color: Colors.white) : null,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              'I agree to Agora’s terms of use and privacy policy.',
              style: ts(13.5, c: C.ink, h: 1.5),
            ),
          ),
        ]),
      );
}

/// Shown when the account exists but the address still needs confirming.
///
/// Six boxes rather than "go and click a link": the link opens a browser, and
/// coming back to the app afterwards is the step people drop out at.
class VerifyEmailScreen extends StatefulWidget {
  final String email;
  /// Where to go once the address is confirmed. A seller still has a shop to
  /// open; a buyer is finished.
  final VoidCallback? onConfirmed;
  const VerifyEmailScreen({super.key, required this.email, this.onConfirmed});
  @override
  State<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends State<VerifyEmailScreen> {
  final boxes = List.generate(6, (_) => TextEditingController());
  final nodes = List.generate(6, (_) => FocusNode());
  bool busy = false;
  String? err;

  @override
  void dispose() {
    for (final c in boxes) { c.dispose(); }
    for (final n in nodes) { n.dispose(); }
    super.dispose();
  }

  String get code => boxes.map((c) => c.text).join();

  Future<void> _confirm() async {
    if (code.length != 6 || busy) return;
    setState(() { busy = true; err = null; });
    try {
      await confirmSignup(widget.email, code);
      if (!mounted) return;
      final next = widget.onConfirmed;
      if (next != null) {
        next();
      } else {
        goReset(const HomeScreen());
      }
    } catch (e) {
      if (!mounted) return;
      for (final c in boxes) { c.clear(); }
      nodes.first.requestFocus();
      setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(busy ? 'Checking…' : 'Confirm',
            onTap: busy || code.length != 6 ? null : _confirm),
        children: [
          const StepBar(step: 1, total: 2),
          const SizedBox(height: 22),
          Text('Check your email', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('We sent a six-digit code to ${widget.email}. It expires in an hour.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 26),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i < 6; i++)
                SizedBox(
                  width: 46,
                  child: TextField(
                    controller: boxes[i],
                    focusNode: nodes[i],
                    autofocus: i == 0,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    maxLength: 1,
                    style: ts(21, w: w6),
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(counterText: ''),
                    onChanged: (v) {
                      if (v.isNotEmpty && i < 5) nodes[i + 1].requestFocus();
                      if (v.isEmpty && i > 0) nodes[i - 1].requestFocus();
                      setState(() {});
                      if (code.length == 6) _confirm();
                    },
                  ),
                ),
            ],
          ),
          if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
          const SizedBox(height: 18),
          TextBtn('Send it again', onTap: () async {
            try {
              await resendSignupCode(widget.email);
              toast('Sent again. Check your email.', icon: 'check');
            } catch (e) {
              toast(friendlyError(e), icon: 'info');
            }
          }),
          const SizedBox(height: 16),
          Text(
            'If the email has a link instead of a code, tap the link on this '
            'phone and you will be confirmed the same way.',
            style: ts(12.5, c: C.muted, h: 1.5),
          ),
        ],
      );
}

// ── 3 · Seller ────────────────────────────────────────────────────────

class SellerKindScreen extends StatelessWidget {
  const SellerKindScreen({super.key});
  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        children: [
          const StepBar(step: 0, total: 4),
          const SizedBox(height: 22),
          Text('Are you a registered business?', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text(
            'Either way you can sell on Agora today. This only changes what we ask you for.',
            style: ts(14.5, c: C.muted, h: 1.55),
          ),
          const SizedBox(height: 26),
          PathCard(
            icon: 'badge',
            title: 'Yes, my business is registered',
            body: 'You have a CAC number. We will take your business details.',
            onTap: () => go(const SellerSignupScreen(registered: true)),
          ),
          const SizedBox(height: 12),
          PathCard(
            icon: 'user',
            title: 'Not registered yet',
            body: 'You sell as yourself or a small business. Fewer questions, same shop.',
            onTap: () => go(const SellerSignupScreen(registered: false)),
          ),
          const SizedBox(height: 22),
          const NoteBox(
            kind: 'blue',
            icon: 'info',
            title: 'Registering later is easy',
            body: 'If you get a CAC number after joining, you can upgrade your '
                'shop from your settings without starting again.',
          ),
        ],
      );
}

/// Both seller paths, as one stepper. The registered path asks three extra
/// questions; everything else is identical, which is the point.
class SellerSignupScreen extends StatefulWidget {
  final bool registered;
  const SellerSignupScreen({super.key, required this.registered});
  @override
  State<SellerSignupScreen> createState() => _SellerSignupScreenState();
}

class _SellerSignupScreenState extends State<SellerSignupScreen> {
  int step = 0;

  // Account
  final name = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  final pass = TextEditingController();

  // Shop
  final shopName = TextEditingController();
  final handle = TextEditingController();
  final category = TextEditingController();
  final about = TextEditingController();

  // Business, registered only
  final cac = TextEditingController();
  final bizEmail = TextEditingController();
  final contactName = TextEditingController();
  final contactRole = TextEditingController();
  String bizType = 'Business Name';

  // Where
  final street = TextEditingController();
  final city = TextEditingController();
  final stateName = TextEditingController();
  final lga = TextEditingController();

  Uint8List? logo;
  String? logoName;
  bool busy = false;
  String? err;

  int get total => widget.registered ? 5 : 4;

  @override
  void dispose() {
    for (final c in [
      name, email, phone, pass, shopName, handle, category, about,
      cac, bizEmail, contactName, contactRole, street, city, stateName, lga,
    ]) { c.dispose(); }
    super.dispose();
  }

  bool get stepReady {
    switch (step) {
      case 0:
        return name.text.trim().isNotEmpty &&
            looksLikeEmail(email.text) &&
            pass.text.length >= 6;
      case 1:
        return shopName.text.trim().isNotEmpty &&
            RegExp(r'^[a-z0-9]{3,30}$').hasMatch(handle.text.trim().toLowerCase());
      case 2:
        if (widget.registered) {
          return cac.text.trim().length >= 3 && contactName.text.trim().isNotEmpty;
        }
        return stateName.text.trim().isNotEmpty;
      case 3:
        return widget.registered ? stateName.text.trim().isNotEmpty : true;
      default:
        return true;
    }
  }

  void _next() {
    if (step < total - 1) {
      setState(() { step++; err = null; });
    } else {
      _submit();
    }
  }

  void _back() {
    if (step == 0) { back(); return; }
    setState(() { step--; err = null; });
  }

  /// Creates the shop, once there is definitely an account to hang it on.
  Future<void> _finishShop() async {
    setState(() { busy = true; err = null; });
    try {
      await savePhone(phone.text);
      String? logoUrl;
      if (logo != null) {
        try {
          logoUrl = await uploadStoreLogo(logo!, logoName ?? 'logo.jpg');
        } catch (_) {
          if (mounted) toast('The logo did not upload. Your shop is still open.', icon: 'info');
        }
      }
      await openStore(
        handle: handle.text,
        name: shopName.text,
        registered: widget.registered,
        cacNumber: widget.registered ? cac.text : null,
        businessType: widget.registered ? bizType : 'individual',
        businessEmail: widget.registered ? bizEmail.text : null,
        description: about.text,
        category: category.text,
        street: street.text,
        city: city.text,
        state: stateName.text,
        lga: lga.text,
        phone: phone.text,
        contactName: widget.registered ? contactName.text : name.text,
        contactRole: widget.registered ? contactRole.text : 'Owner',
        logoUrl: logoUrl,
      );
      if (!mounted) return;
      goReset(SellerDoneScreen(registered: widget.registered, shop: shopName.text.trim()));
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _submit() async {
    setState(() { busy = true; err = null; });
    try {
      // The account first. Everything else hangs off it, and a shop with no
      // owner is not a thing the database will accept.
      await signUpWithPassword(email.text, pass.text, name: name.text, role: 'seller');
      if (!signedIn) {
        // The address needs confirming first. Once it is, the shop is created
        // from the answers already gathered — nothing is re-asked.
        if (mounted) {
          go(VerifyEmailScreen(
            email: email.text.trim(),
            onConfirmed: () { back(); _finishShop(); },
          ));
        }
        return;
      }
      await savePhone(phone.text);

      String? logoUrl;
      if (logo != null) {
        try {
          logoUrl = await uploadStoreLogo(logo!, logoName ?? 'logo.jpg');
        } catch (_) {
          if (mounted) toast('The logo did not upload. Your shop is still open.', icon: 'info');
        }
      }

      await openStore(
        handle: handle.text,
        name: shopName.text,
        registered: widget.registered,
        cacNumber: widget.registered ? cac.text : null,
        businessType: widget.registered ? bizType : 'individual',
        businessEmail: widget.registered ? bizEmail.text : null,
        description: about.text,
        category: category.text,
        street: street.text,
        city: city.text,
        state: stateName.text,
        lga: lga.text,
        phone: phone.text,
        contactName: widget.registered ? contactName.text : name.text,
        contactRole: widget.registered ? contactRole.text : 'Owner',
        logoUrl: logoUrl,
      );
      if (!mounted) return;
      goReset(SellerDoneScreen(registered: widget.registered, shop: shopName.text.trim()));
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = step == total - 1;
    return AppPage(
      title: '',
      onBack: _back,
      bottom: Btn(
        busy ? 'Opening your shop…' : (last ? 'Open my shop' : 'Continue'),
        onTap: busy || !stepReady ? null : _next,
      ),
      children: [
        StepBar(step: step, total: total),
        const SizedBox(height: 22),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: Column(
            key: ValueKey(step),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _stepBody(),
          ),
        ),
        if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
      ],
    );
  }

  List<Widget> _stepBody() {
    // Registered sellers get an extra business step at position 2; everything
    // after it shifts along by one.
    final s = widget.registered && step >= 2 ? step : (step >= 2 ? step + 1 : step);
    switch (s) {
      case 0:
        return [
          Text('Your account', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('This is how you sign in and how we reach you.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'Your full name', ctrl: name, hint: 'Ada Obi',
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'Email address', ctrl: email, hint: 'you@example.com',
              keyboard: TextInputType.emailAddress, caps: TextCapitalization.none,
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'Phone number', ctrl: phone, hint: '0803 000 0000',
              keyboard: TextInputType.phone, optional: true,
              formatters: [FilteringTextInputFormatter.digitsOnly]),
          const SizedBox(height: 16),
          Field(label: 'Password', ctrl: pass, password: true,
              hint: 'At least six characters', onChanged: (_) => setState(() {})),
          StrengthBar(pass.text),
        ];
      case 1:
        return [
          Text('Your shop', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('What buyers see when they find you.', style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'Shop name', ctrl: shopName, hint: 'Ìlú Leatherworks',
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'Your link', ctrl: handle, hint: 'iluleather',
              prefix: 'agoramarket.ng/', caps: TextCapitalization.none,
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'What do you sell?', ctrl: category, hint: 'Bags and leather goods',
              optional: true),
          const SizedBox(height: 16),
          Field(label: 'About your shop', ctrl: about, lines: 3, optional: true,
              hint: 'Hand-stitched leather bags made in Aba.'),
          const SizedBox(height: 20),
          Text('Shop logo', style: ts(13, c: C.muted)),
          const SizedBox(height: 8),
          _LogoPicker(
            bytes: logo,
            onPick: (b, n) => setState(() { logo = b; logoName = n; }),
          ),
        ];
      case 2:
        return [
          Text('Your business', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('Straight from your CAC certificate.', style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'CAC registration number', ctrl: cac, hint: 'RC 1234567',
              caps: TextCapitalization.characters, onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Text('Business type', style: ts(13, c: C.muted)),
          const SizedBox(height: 8),
          for (final t in const ['Business Name', 'Limited Liability Company', 'Incorporated Trustees'])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _Radio(
                label: t,
                picked: bizType == t,
                onTap: () => setState(() => bizType = t),
              ),
            ),
          const SizedBox(height: 10),
          Field(label: 'Business email', ctrl: bizEmail, hint: 'hello@yourbusiness.com',
              keyboard: TextInputType.emailAddress, caps: TextCapitalization.none, optional: true),
          const SizedBox(height: 16),
          Field(label: 'Contact person', ctrl: contactName, hint: 'Ada Obi',
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'Their position', ctrl: contactRole, hint: 'Director', optional: true),
          const SizedBox(height: 18),
          const NoteBox(
            kind: 'amber',
            icon: 'info',
            title: 'We have not checked this yet',
            body: 'Your CAC number is recorded as you entered it. Verification '
                'against the register comes later.',
          ),
        ];
      case 3:
        return [
          Text('Where do we collect from?', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('The courier picks parcels up from here.', style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 24),
          Field(label: 'Street address', ctrl: street, hint: '12 Allen Avenue', optional: true),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Field(label: 'City', ctrl: city, hint: 'Ikeja', optional: true)),
            const SizedBox(width: 12),
            Expanded(child: Field(label: 'State', ctrl: stateName, hint: 'Lagos',
                onChanged: (_) => setState(() {}))),
          ]),
          const SizedBox(height: 16),
          Field(label: 'LGA', ctrl: lga, hint: 'Ikeja', optional: true),
        ];
      default:
        return [
          Text('Check it over', style: ts(24, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('Nothing has been sent yet. Go back and change anything.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 22),
          _Review(rows: [
            ('Your name', name.text.trim()),
            ('Email', email.text.trim()),
            if (phone.text.trim().isNotEmpty) ('Phone', phone.text.trim()),
            ('Shop', shopName.text.trim()),
            ('Link', 'agoramarket.ng/${handle.text.trim().toLowerCase()}'),
            if (category.text.trim().isNotEmpty) ('Sells', category.text.trim()),
            (
              'Business',
              widget.registered ? '$bizType · ${cac.text.trim()}' : 'Not registered'
            ),
            if (widget.registered && contactName.text.trim().isNotEmpty)
              ('Contact', contactName.text.trim()),
            if (stateName.text.trim().isNotEmpty)
              ('Pickup', [city.text.trim(), stateName.text.trim()]
                  .where((x) => x.isNotEmpty).join(', ')),
          ]),
        ];
    }
  }
}

class _Radio extends StatelessWidget {
  final String label;
  final bool picked;
  final VoidCallback onTap;
  const _Radio({required this.label, required this.picked, required this.onTap});
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        scale: 0.99,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: picked ? C.blue.withValues(alpha: .06) : Colors.white,
            border: Border.all(color: picked ? C.blue : C.line, width: picked ? 1.5 : 1),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(children: [
            Container(
              width: 19,
              height: 19,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: picked ? C.blue : C.line, width: picked ? 5.5 : 1.5),
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(label, style: ts(14.5, w: picked ? w5 : FontWeight.w400))),
          ]),
        ),
      );
}

class _Review extends StatelessWidget {
  final List<(String, String)> rows;
  const _Review({required this.rows});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: C.line),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(children: [
          for (final (k, v) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 96, child: Text(k, style: ts(13, c: C.muted))),
                Expanded(child: Text(v, style: ts(14, w: w5), textAlign: TextAlign.right)),
              ]),
            ),
        ]),
      );
}

class _LogoPicker extends StatelessWidget {
  final Uint8List? bytes;
  final void Function(Uint8List, String) onPick;
  const _LogoPicker({required this.bytes, required this.onPick});

  Future<void> _pick() async {
    try {
      final x = await ImagePicker().pickImage(
          source: ImageSource.gallery, maxWidth: 900, imageQuality: 85);
      if (x == null) return;
      onPick(await x.readAsBytes(), x.name);
    } catch (_) {
      toast('Could not open your photos.', icon: 'info');
    }
  }

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: _pick,
        child: Container(
          height: 104,
          width: double.infinity,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: C.bg,
            border: Border.all(color: C.line),
            borderRadius: BorderRadius.circular(16),
          ),
          child: bytes == null
              ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Ic('camera', size: 22, color: C.muted),
                  const SizedBox(height: 6),
                  Text('Add a logo', style: ts(13.5, w: w5)),
                  Text('Optional', style: ts(12, c: C.muted)),
                ])
              : Image.memory(bytes!, fit: BoxFit.cover),
        ),
      );
}

class SellerDoneScreen extends StatelessWidget {
  final bool registered;
  final String shop;
  const SellerDoneScreen({super.key, required this.registered, required this.shop});
  @override
  Widget build(BuildContext context) => AppPage(
        topbar: false,
        bottom: Btn('Start listing', onTap: () => goReset(const HomeScreen())),
        children: [
          const SizedBox(height: 40),
          StatusHead(
            kind: 'green',
            icon: 'check',
            title: '$shop is open',
            body: 'Your shop is live on Agora.',
            confetti: true,
          ),
          const SizedBox(height: 22),
          Text(
            registered
                ? 'Your CAC details are on file. We have not checked them against '
                    'the register yet, and we will tell you when we have.'
                : 'You are selling as an unregistered business, which is a normal '
                    'way to trade here. If you register later you can upgrade your '
                    'shop from settings without starting again.',
            style: ts(14.5, c: C.muted, h: 1.6),
          ),
          const SizedBox(height: 18),
          const NoteBox(
            kind: 'blue',
            icon: 'info',
            title: 'Payments are not on yet',
            body: 'You can list products and take orders. Money starts moving '
                'once the bank connection is finished.',
          ),
        ],
      );
}

// ── 4 · Logging back in ───────────────────────────────────────────────

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final email = TextEditingController();
  final pass = TextEditingController();
  bool busy = false;
  String? err;

  @override
  void dispose() {
    email.dispose();
    pass.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    setState(() { busy = true; err = null; });
    try {
      await signInWithPassword(email.text, pass.text);
      if (!mounted) return;
      // The account knows what it is. Nobody is asked to pick again.
      goReset(const HomeScreen());
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(busy ? 'Signing you in…' : 'Log in',
            onTap: busy || !looksLikeEmail(email.text) || pass.text.isEmpty ? null : _login),
        children: [
          const SizedBox(height: 14),
          Text('Welcome back', style: ts(25, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('Sign in and pick up where you left off.', style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 26),
          Field(label: 'Email address', ctrl: email, hint: 'you@example.com',
              keyboard: TextInputType.emailAddress, caps: TextCapitalization.none,
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'Password', ctrl: pass, password: true,
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: TextBtn('Forgot password?', size: 13.5,
                onTap: () => go(ForgotPasswordScreen(email: email.text.trim()))),
          ),
          if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
          const SizedBox(height: 18),
          Center(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('New to Agora?', style: ts(13.5, c: C.muted)),
              const SizedBox(width: 6),
              TextBtn('Create an account', size: 13.5,
                  onTap: () => goReset(const WelcomeScreen())),
            ]),
          ),
        ],
      );
}

class ForgotPasswordScreen extends StatefulWidget {
  final String email;
  const ForgotPasswordScreen({super.key, this.email = ''});
  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  late final email = TextEditingController(text: widget.email);
  bool busy = false;
  String? err;

  @override
  void dispose() {
    email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() { busy = true; err = null; });
    try {
      await sendPasswordReset(email.text);
      if (!mounted) return;
      go(ResetPasswordScreen(email: email.text.trim()));
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(busy ? 'Sending…' : 'Send me a code',
            onTap: busy || !looksLikeEmail(email.text) ? null : _send),
        children: [
          const SizedBox(height: 14),
          Text('Reset your password', style: ts(25, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('We will email you a code to prove the address is yours.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 26),
          Field(label: 'Email address', ctrl: email, hint: 'you@example.com',
              keyboard: TextInputType.emailAddress, caps: TextCapitalization.none,
              onChanged: (_) => setState(() {})),
          if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
        ],
      );
}

class ResetPasswordScreen extends StatefulWidget {
  final String email;
  const ResetPasswordScreen({super.key, required this.email});
  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final code = TextEditingController();
  final pass = TextEditingController();
  bool busy = false;
  String? err;

  @override
  void dispose() {
    code.dispose();
    pass.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    setState(() { busy = true; err = null; });
    try {
      await resetPassword(widget.email, code.text.trim(), pass.text);
      if (!mounted) return;
      toast('Password changed.', icon: 'check');
      goReset(const HomeScreen());
    } catch (e) {
      if (mounted) setState(() => err = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: '',
        bottom: Btn(busy ? 'Saving…' : 'Save new password',
            onTap: busy || code.text.trim().length < 6 || pass.text.length < 6 ? null : _reset),
        children: [
          const SizedBox(height: 14),
          Text('Choose a new password', style: ts(25, w: w6, h: 1.22)),
          const SizedBox(height: 6),
          Text('Enter the code we sent to ${widget.email}.',
              style: ts(14.5, c: C.muted, h: 1.5)),
          const SizedBox(height: 26),
          Field(label: 'Code from the email', ctrl: code, hint: '000000',
              keyboard: TextInputType.number, maxLength: 6,
              formatters: [FilteringTextInputFormatter.digitsOnly],
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 16),
          Field(label: 'New password', ctrl: pass, password: true,
              hint: 'At least six characters', onChanged: (_) => setState(() {})),
          StrengthBar(pass.text),
          if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
        ],
      );
}

bool looksLikeEmail(String v) =>
    RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v.trim());
