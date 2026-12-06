import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../services/reminder_service.dart';
import '../../widgets/profile_tab.dart';
import 'student_classes_tab.dart';
import 'student_history_tab.dart';
import 'student_home_tab.dart';

/// Main Student shell with bottom navigation (Home, My Classes, History, Profile).
class StudentShellScreen extends StatefulWidget {
  const StudentShellScreen({super.key});

  @override
  State<StudentShellScreen> createState() => _StudentShellScreenState();
}

class _StudentShellScreenState extends State<StudentShellScreen>
    with WidgetsBindingObserver {
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initStudentSession());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReminderService.instance.stopRealtimeSync();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadData(requestPermissionsIfNeeded: false);
    }
  }

  Future<void> _initStudentSession() async {
    final studentId = context.read<AuthProvider>().profile?.id;
    if (studentId == null) return;
    await _loadData(requestPermissionsIfNeeded: true);
    if (!mounted) return;
    ReminderService.instance.startRealtimeSync(
      studentId: studentId,
      onChange: () => _loadData(requestPermissionsIfNeeded: false),
    );
  }

  Future<void> _loadData({bool requestPermissionsIfNeeded = false}) async {
    final studentId = context.read<AuthProvider>().profile?.id;
    if (studentId == null) return;
    final studentProvider = context.read<StudentProvider>();
    await studentProvider.loadAll(studentId);
    if (!mounted) return;

    await ReminderService.instance.syncStudentReminders(
      userId: studentId,
      classes: studentProvider.classes,
      requestPermissionsIfNeeded: requestPermissionsIfNeeded,
    );

    if (requestPermissionsIfNeeded && mounted) {
      final shouldShowNotice = await ReminderService.instance
          .consumeOneTimeBlockedNotice(studentId);
      if (shouldShowNotice && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 7),
            content: const Text(
              'Notifications are blocked. Enable them to receive class reminders.',
            ),
            action: SnackBarAction(
              label: 'Settings',
              onPressed: ReminderService.instance.openSystemNotificationSettings,
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      StudentHomeTab(
        onSwitchTab: (index) => setState(() => _currentIndex = index),
      ),
      const StudentClassesTab(),
      const StudentHistoryTab(),
      const ProfileTab(),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: pages,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() => _currentIndex = index);
          if (index < 3) {
            _loadData();
          }
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book_rounded),
            label: 'My Classes',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history_rounded),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline_rounded),
            selectedIcon: Icon(Icons.person_rounded),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}
