import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'data.dart';
import 'links.dart';
import 'live.dart';
import 'nav.dart';
import 'screens/delivery_ui.dart';
import 'screens/intro.dart';
import 'screens/seller.dart';
import 'screens/shop.dart';
import 'screens/onboarding.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The backend comes up before the first frame so the app knows on launch
  // whether anyone is signed in, rather than flashing a signed-out screen at
  // somebody who is.
  await startLive();
  // Clean web addresses (agoramarket.ng/storebyella, not agoramarket.ng/#/storebyella).
  if (kIsWeb) usePathUrlStrategy();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
  runApp(const AgoraApp());
}

/// Builds the page for a link. "/" is the normal app start;
/// "/<handle>" opens that store, from the web or from an app link on the phone.
Route<dynamic> routeFor(String? name, {bool initial = false}) {
  if (Uri.tryParse(name ?? '')?.path == '/admin') {
    return initial ? fadeRoute(const AdminScreen(entry: true)) : softRoute(const AdminScreen());
  }
  final handle = handleFromPath(name);
  if (handle == null) {
    // Nobody reaches the shop without an account. Sign-in is the front door.
    if (liveConfigured && !signedIn) {
      return initial ? fadeRoute(const StartScreen()) : softRoute(const WelcomeScreen());
    }
    return initial ? fadeRoute(const SplashScreen()) : softRoute(const HomeScreen());
  }
  final store = storeByHandle(handle);
  final page = store == null ? StoreNotFoundScreen(handle) : StoreScreen(store, entry: true);
  return initial ? fadeRoute(page) : softRoute(page);
}

/// The splash, then straight to sign-in. Separate from SplashScreen so the
/// signed-out path does not depend on the prototype's intro tour.
class StartScreen extends StatefulWidget {
  const StartScreen({super.key});
  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted) goResetFade(const WelcomeScreen());
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
}

class AgoraApp extends StatelessWidget {
  const AgoraApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Agora Marketplace',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        navigatorKey: navKey,
        scaffoldMessengerKey: messengerKey,
        onGenerateInitialRoutes: (name) => [routeFor(name, initial: true)],
        onGenerateRoute: (settings) => routeFor(settings.name),
      );
}
