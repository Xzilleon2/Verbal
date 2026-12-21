import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthChangeEvent, Supabase;
import 'package:verbal/Services/Auth/auth.dart';
import 'package:verbal/Controllers/recording_controller.dart';
import 'package:verbal/Controllers/user_controller.dart';
import 'package:verbal/Services/app_data.dart';
import 'package:verbal/Models/User/user.dart';
import 'package:verbal/Screens/Pages/notification.dart';
import 'package:verbal/Screens/Pages/profile.dart';
import 'package:verbal/Screens/Animation/animation.dart';
import 'package:verbal/Screens/Authentication/login.dart';
import 'package:verbal/Screens/Authentication/forgotpassword.dart';
import 'package:verbal/Screens/Authentication/reset_password_page.dart';
import 'package:verbal/Screens/Authentication/onbording.dart';
import 'package:verbal/Screens/Pages/editor.dart';
import 'package:verbal/Screens/Pages/export.dart';
import 'package:verbal/Screens/Pages/homepage.dart';
import 'package:verbal/Screens/Pages/import.dart';
import 'package:verbal/Screens/Pages/queue.dart';
import 'package:verbal/Screens/Pages/recording.dart';
import 'package:verbal/Screens/Pages/transcription.dart';
import 'package:verbal/Screens/wrapper.dart';

/// Lets code outside the widget tree open a page.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Opens the new password screen when the app is opened from a reset link.
void _listenForPasswordRecovery() {
  Supabase.instance.client.auth.onAuthStateChange.listen(
    (data) {
      if (data.event != AuthChangeEvent.passwordRecovery) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const ResetPasswordPage()),
        );
      });
      WidgetsBinding.instance.scheduleFrame();
    },
    // An expired or already used link arrives here as an error.
    onError: (Object error) => debugPrint('Auth link error: $error'),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Must run first: the keys below come from the .env file.
  await dotenv.load(fileName: '.env');

  // Must finish before AuthController is created: its constructor reads the
  // saved session from Supabase.
  await Supabase.initialize(
    url: dotenv.get('SUPABASE_URL'),
    publishableKey: dotenv.get('SUPABASE_PUBLISHABLE_KEY'),
  );

  // Listen right away so the event from a reset link is not missed.
  _listenForPasswordRecovery();

  final SharedPreferences prefs = await SharedPreferences.getInstance();

  // Must match the key saved in Onbording._finish()
  final bool onboardingCompleted =
      prefs.getBool('onboarding_completed') ?? false;

  // One of each for the whole app. The UserController holds the user's data;
  // the AuthController talks to Supabase Auth and hands the data to it.
  final UserController users = UserController();
  final AuthController auth = AuthController(users);

  // The recordings of the signed-in user. Follows the UserController: loads
  // when someone signs in, empties when they sign out.
  final RecordingController recordings = RecordingController()
    ..bindToUser(users);

  // Bridge for the transcription queue and the pages that still use
  // AppData. It follows the signed-in account by itself.
  AppData.instance.attach(users: users, recordings: recordings);

  runApp(
    MyApp(
      auth: auth,
      users: users,
      recordings: recordings,
      onboardingCompleted: onboardingCompleted,
    ),
  );
}

class MyApp extends StatelessWidget {
  final AuthController auth;
  final UserController users;
  final RecordingController recordings;
  final bool onboardingCompleted;

  const MyApp({
    super.key,
    required this.auth,
    required this.users,
    required this.recordings,
    required this.onboardingCompleted,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // Sign in / sign up / logout, and the `busy` flag.
        ChangeNotifierProvider<AuthController>.value(value: auth),

        // The user's data (name, email, ...). Rebuilds listeners on change.
        ChangeNotifierProvider<UserController>.value(value: users),

        // The user's recordings (list + the one open in the detail pages).
        ChangeNotifierProvider<RecordingController>.value(value: recordings),

        // The plain User object for screens that only need `User?`
        // (context.watch<User?>()). It is read from the UserController, which
        // is the single source of truth, so it can never be out of date: no
        // separate stream, no initial value to keep in sync. Listeners are
        // rebuilt only when the user object is replaced (sign in, profile
        // loaded, rename, logout).
        ProxyProvider<UserController, User?>(
          update: (context, controller, previous) => controller.user,
        ),
      ],
      child: MaterialApp(
        navigatorKey: navigatorKey,
        title: 'Verbal',
        debugShowCheckedModeBanner: false,
        home: const AnimationPage(),
        routes: {
          '/home': (context) => const HomePage(),
          '/onbording': (context) => const Onbording(),
          '/login': (context) => const LoginPage(),
          '/animation': (context) => const AnimationPage(),
          '/record': (context) => const RecordPage(),
          '/import': (context) => const ImportPage(),
          '/transcript': (context) => const TranscriptPage(),
          '/queue': (context) => const QueuePage(),
          '/editor': (context) => const EditorPage(),
          '/export': (context) => const ExportPage(),
          '/profile': (context) => const ProfilePage(),
          '/forgot-password': (context) => const ForgotPasswordPage(),
          '/notifications': (context) => const NotificationsPage(),
          '/wrapper': (context) =>
              Wrapper(onboardingCompleted: onboardingCompleted),
        },
      ),
    );
  }
}