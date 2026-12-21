import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:verbal/Models/User/user.dart';
import 'package:verbal/Screens/Authentication/login.dart';
import 'package:verbal/Screens/Authentication/onbording.dart';
import 'package:verbal/Screens/Pages/homepage.dart';
import 'package:verbal/Services/app_data.dart';

class Wrapper extends StatefulWidget {
  final bool onboardingCompleted;

  const Wrapper({super.key, required this.onboardingCompleted});

  @override
  State<Wrapper> createState() => _WrapperState();
}

class _WrapperState extends State<Wrapper> {
  String? _requestedUid;

  /// Loads the profile and recordings once per signed-in account, including
  /// when the app starts with a saved session.
  void _loadIfNeeded(User? user) {
    final String? uid = user?.uid;
    if (uid == null) {
      _requestedUid = null;
      return;
    }
    if (_requestedUid == uid) return;
    _requestedUid = uid;
    // Not inside build: loading notifies listeners.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppData.instance.loadCurrent();
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<User?>(); // watch, so it rebuilds on login/logout

    // First launch: show onboarding once
    if (!widget.onboardingCompleted) return const Onbording();

    _loadIfNeeded(user);

    // Afterwards: normal auth routing
    return user == null ? const LoginPage() : const HomePage();
  }
}