import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verbal/Models/user.dart';
import 'package:verbal/Screens/Pages/notification.dart';
import 'package:verbal/Screens/Pages/profile.dart';
import 'package:verbal/Services/auth.dart';
import 'package:verbal/Screens/Animation/animation.dart';
import 'package:verbal/Screens/Authentication/login.dart';
import 'package:verbal/Screens/Authentication/forgotpassword.dart';
import 'package:verbal/Screens/Authentication/onbording.dart';
import 'package:verbal/Screens/Pages/editor.dart';
import 'package:verbal/Screens/Pages/export.dart';
import 'package:verbal/Screens/Pages/homepage.dart';
import 'package:verbal/Screens/Pages/import.dart';
import 'package:verbal/Screens/Pages/queue.dart';
import 'package:verbal/Screens/Pages/recording.dart';
import 'package:verbal/Screens/Pages/transcription.dart';
import 'package:verbal/Screens/wrapper.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    // options: DefaultFirebaseOptions.currentPlatform,
  );

  final SharedPreferences prefs = await SharedPreferences.getInstance();

  // Must match the key saved in Onbording._finish()
  final bool onboardingCompleted =
      prefs.getBool('onboarding_completed') ?? false;

  runApp(
    MyApp(
      auth: AuthService(),
      onboardingCompleted: onboardingCompleted,
    ),
  );
}

class MyApp extends StatelessWidget {
  final AuthService auth;
  final bool onboardingCompleted;

  const MyApp({
    super.key,
    required this.auth,
    required this.onboardingCompleted,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AuthService>.value(value: auth),
        StreamProvider<User?>.value(
          value: auth.userChanges,
          initialData: auth.currentUser,
        ),
      ],
      child: MaterialApp(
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