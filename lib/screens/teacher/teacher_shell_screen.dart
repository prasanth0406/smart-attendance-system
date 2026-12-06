import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../services/reminder_service.dart';
import '../../widgets/profile_tab.dart';
import 'teacher_classes_tab.dart';
import 'teacher_dashboard_tab.dart';
import 'teacher_reports_tab.dart';

/// Main Teacher shell with bottom navigation (Dashboard, Classes, Reports, Profile).
class TeacherShellScreen extends StatefulWidget {
  const TeacherShellScreen({super.key});

  @override
  State<TeacherShellScreen> createState() => _TeacherShellScreenState();
}

class _TeacherShellScreenState extends State<TeacherShellScreen>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  Timer? _midnightTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleMidnightRefresh();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initTeacherSession());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final teacherId = context.read<AuthProvider>().profile?.id;
      if (teacherId != null) {
        context.read<TeacherProvider>().loadDashboard(teacherId, silent: true);
      }
    }
  }

  void _scheduleMidnightRefresh() {
    _midnightTimer?.cancel();
    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1, 0, 0, 2);
    _midnightTimer = Timer(nextMidnight.difference(now), () {
      if (!mounted) return;
      final teacherId = context.read<AuthProvider>().profile?.id;
      if (teacherId != null) {
        context.read<TeacherProvider>().loadDashboard(teacherId, silent: true);
      }
      _scheduleMidnightRefresh();
    });
  }

  Future<void> _initTeacherSession() async {
    final teacherId = context.read<AuthProvider>().profile?.id;
    if (teacherId == null) return;
    await ReminderService.instance.handleNonStudentSignedIn(teacherId);
    if (!mounted) return;
    final teacher = context.read<TeacherProvider>();
    teacher.subscribeDashboardRealtime(teacherId);
    await Future.wait([
      teacher.loadDashboard(teacherId),
      teacher.loadClasses(teacherId),
    ]);
    if (teacher.selectedReportClass != null && mounted) {
      await teacher.loadClassReport(teacher.selectedReportClass!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      TeacherDashboardTab(
        onSwitchTab: (index) => setState(() => _currentIndex = index),
      ),
      const TeacherClassesTab(),
      const TeacherReportsTab(),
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
          final teacherId = context.read<AuthProvider>().profile?.id;
          if (teacherId == null) return;
          final teacher = context.read<TeacherProvider>();
          if (index == 0) {
            teacher.loadDashboard(teacherId);
          } else if (index == 1) {
            teacher.loadClasses(teacherId);
          } else if (index == 2 && teacher.selectedReportClass != null) {
            teacher.loadClassReport(teacher.selectedReportClass!);
          }
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Dashboard',
          ),
          NavigationDestination(
            icon: Icon(Icons.class_outlined),
            selectedIcon: Icon(Icons.class_rounded),
            label: 'Classes',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics_rounded),
            label: 'Reports',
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
