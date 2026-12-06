/// Real sign-in. Email, a six-digit code, and you are in.
///
/// No password, because a password is one more thing to lose and one more thing
/// for us to store badly. The code is sent by Agora's backend and checked there.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;
import '../live.dart';
import '../nav.dart';
import '../theme.dart';
import '../widgets.dart';
import 'shop.dart';

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final name = TextEditingController();
  final email = TextEditingController();
  final password = TextEditingController();
  String role = 'buyer';
  bool sending = false;
  bool usePassword = false;
  bool returning = false;
  String? err;

  @override
  void dispose() {
    name.dispose();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  bool get _emailLooksRight =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email.text.trim());

  Future<void> _send() async {
    setState(() => err = null);
    if (name.text.trim().isEmpty) {
      setState(() => err = 'Tell us what to call you.');
      return;
    }
    if (!_emailLooksRight) {
      setState(() => err = 'That does not look like an email address.');
      return;
    }
    setState(() => sending = true);
    try {
      await sendCode(email.text, name: name.text, role: role);
      if (!mounted) return;
      go(CodeScreen(email: email.text.trim(), name: name.text.trim(), role: role));
    } catch (e) {
      if (mounted) {
        setState(() {
          err = _friendly(e);
          // Sending failed, so stop offering the thing that cannot work and
          // show the way in that needs no email.
          usePassword = true;
        });
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> _withPassword() async {
    setState(() => err = null);
    if (!returning && name.text.trim().isEmpty) {
      setState(() => err = 'Tell us what to call you.');
      return;
    }
    if (!_emailLooksRight) {
      setState(() => err = 'That does not look like an email address.');
      return;
    }
    if (password.text.length < 6) {
      setState(() => err = 'Use at least six characters.');
      return;
    }
    setState(() => sending = true);
    try {
      if (returning) {
        await signInWithPassword(email.text, password.text);
      } else {
        await signUpWithPassword(email.text, password.text,
            name: name.text, role: role);
      }
      if (!mounted) return;
      if (signedIn) {
        goReset(const HomeScreen());
      } else {
        setState(() => err =
            'Your account was made, but it needs the email confirmed before you can sign in.');
      }
    } catch (e) {
      if (mounted) setState(() => err = _friendly(e));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: '',
      bottom: Btn(
        sending
            ? 'Working…'
            : usePassword
                ? (returning ? 'Sign in' : 'Create my account')
                : 'Send my code',
        onTap: sending ? null : (usePassword ? _withPassword : _send),
      ),
      children: [
        const SizedBox(height: 10),
        Text('Create your Agora account', style: ts(25, w: w6, h: 1.2)),
        const SizedBox(height: 6),
        Text(
            usePassword
                ? 'Choose a password and you are in. No email needed.'
                : 'We will email you a six-digit code. No password to remember.',
            style: ts(14.5, c: C.muted, h: 1.5)),
        const SizedBox(height: 26),
        if (!returning) Field(label: 'Your name', ctrl: name, hint: 'Ada Obi'),
        if (!returning) const SizedBox(height: 16),
        Field(
          label: 'Email',
          ctrl: email,
          hint: 'you@example.com',
          keyboard: TextInputType.emailAddress,
        ),
        if (usePassword) ...[
          const SizedBox(height: 16),
          Field(label: 'Password', ctrl: password, password: true, hint: 'At least six characters'),
        ],
        const SizedBox(height: 22),
        if (!returning) Text('What brings you here?', style: ts(13, c: C.muted)),
        if (!returning) const SizedBox(height: 10),
        if (!returning) _Choice(
          picked: role == 'buyer',
          title: 'I want to buy',
          body: 'Shop from verified sellers, with your money held until it arrives.',
          onTap: () => setState(() => role = 'buyer'),
        ),
        if (!returning) const SizedBox(height: 10),
        if (!returning) _Choice(
          picked: role == 'seller',
          title: 'I want to sell',
          body: 'Open a shop, list what you sell and get paid after delivery.',
          onTap: () => setState(() => role = 'seller'),
        ),
        if (err != null) ...[const SizedBox(height: 16), ErrText(err)],
        const SizedBox(height: 18),
        TextBtn(
          usePassword ? 'Email me a code instead' : 'Use a password instead',
          onTap: () => setState(() { usePassword = !usePassword; err = null; }),
        ),
        if (usePassword) ...[
          const SizedBox(height: 10),
          TextBtn(
            returning ? 'I am new here' : 'I already have an account',
            onTap: () => setState(() { returning = !returning; err = null; }),
          ),
        ],
        const SizedBox(height: 18),
        Text(
          'Payments are switched off while we finish connecting the bank. '
          'Everything else is live.',
          style: ts(12.5, c: C.muted, h: 1.5),
        ),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  final bool picked;
  final String title, body;
  final VoidCallback onTap;
  const _Choice({required this.picked, required this.title, required this.body, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: picked ? C.blue.withValues(alpha: .06) : Colors.white,
            border: Border.all(color: picked ? C.blue : C.line, width: 1.5),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: ts(14.5, w: w6)),
            const SizedBox(height: 3),
            Text(body, style: ts(12.5, c: C.muted, h: 1.45)),
          ]),
        ),
      );
}

/// Six boxes that behave like one field.
class CodeScreen extends StatefulWidget {
  final String email, name, role;
  const CodeScreen({super.key, required this.email, required this.name, required this.role});
  @override
  State<CodeScreen> createState() => _CodeScreenState();
}

class _CodeScreenState extends State<CodeScreen> {
  final boxes = List.generate(6, (_) => TextEditingController());
  final nodes = List.generate(6, (_) => FocusNode());
  bool checking = false;
  String? err;

  @override
  void dispose() {
    for (final c in boxes) { c.dispose(); }
    for (final n in nodes) { n.dispose(); }
    super.dispose();
  }

  String get code => boxes.map((c) => c.text).join();

  Future<void> _confirm() async {
    if (code.length != 6) {
      setState(() => err = 'Enter all six digits.');
      return;
    }
    setState(() { checking = true; err = null; });
    try {
      await confirmCode(widget.email, code);
      if (!mounted) return;
      goReset(const HomeScreen());
    } catch (e) {
      if (!mounted) return;
      for (final c in boxes) { c.clear(); }
      nodes.first.requestFocus();
      setState(() => err = 'That code was not right. Check it and try again.');
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: '',
      bottom: Btn(checking ? 'Checking…' : 'Confirm', onTap: checking ? null : _confirm),
      children: [
        const SizedBox(height: 10),
        Text('Check your email', style: ts(25, w: w6, h: 1.2)),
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
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  maxLength: 1,
                  style: ts(21, w: w6),
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(counterText: ''),
                  onChanged: (v) {
                    if (v.isNotEmpty && i < 5) nodes[i + 1].requestFocus();
                    if (v.isEmpty && i > 0) nodes[i - 1].requestFocus();
                    if (code.length == 6) _confirm();
                    setState(() {});
                  },
                ),
              ),
          ],
        ),
        if (err != null) ...[const SizedBox(height: 14), ErrText(err)],
        const SizedBox(height: 18),
        TextBtn('Send it again', onTap: () async {
          try {
            await sendCode(widget.email, name: widget.name, role: widget.role);
            toast('Sent again. Check your email.', icon: 'check');
          } catch (e) {
            toast(_friendly(e), icon: 'info');
          }
        }),
        const SizedBox(height: 16),
        Text(
          'If the email has a link rather than a code, open the link on this '
          'phone and you will be signed in the same way.',
          style: ts(12.5, c: C.muted, h: 1.5),
        ),
      ],
    );
  }
}

/// Backend errors are written for developers, but hiding them behind a generic
/// line is worse: it sends people to check a connection that is fine. The plain
/// cause is shown, with a readable sentence in front of the cases we know.
String _friendly(Object e) {
  final raw = e is AuthException ? e.message : e.toString();
  final s = raw.toLowerCase();
  if (s.contains('rate limit') || s.contains('for security purposes')) {
    return 'Too many attempts for now. Wait a minute and try again.';
  }
  if (s.contains('expired') || s.contains('invalid token') || s.contains('otp')) {
    return 'That code has expired. Ask for a new one.';
  }
  if (s.contains('already registered')) {
    return 'That email already has an account. Use your password to sign in.';
  }
  if (s.contains('invalid login')) {
    return 'That email and password do not match.';
  }
  if (s.contains('email') && (s.contains('not') || s.contains('disabled') || s.contains('sending'))) {
    return 'Agora cannot send the email yet. Use a password instead, just below.';
  }
  return raw;
}
