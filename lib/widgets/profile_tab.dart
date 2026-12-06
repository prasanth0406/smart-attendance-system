import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme/app_theme.dart';
import '../core/utils/app_utils.dart';
import '../models/user_profile.dart';
import '../providers/auth_provider.dart';
import '../providers/student_provider.dart';
import '../providers/teacher_provider.dart';
import '../services/reminder_service.dart';

/// Shared profile tab for both Teacher and Student portals.
class ProfileTab extends StatelessWidget {
  const ProfileTab({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final profile = auth.profile;
    final theme = Theme.of(context);

    if (profile == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final isTeacher = profile.role == UserRole.teacher;
    final gradient = isTeacher ? AppTheme.teacherGradient : AppTheme.studentGradient;
    final initials = profile.fullName.trim().isEmpty
        ? '?'
        : profile.fullName
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((part) => part[0].toUpperCase())
            .join();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          IconButton(
            tooltip: 'Edit profile',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _showEditProfileDialog(context, profile),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              gradient: gradient,
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: (isTeacher ? AppTheme.primaryColor : AppTheme.secondaryColor)
                      .withValues(alpha: 0.25),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 38,
                  backgroundColor: Colors.white.withValues(alpha: 0.22),
                  child: Text(
                    initials,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  profile.fullName,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    profile.role.label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.email_outlined),
                  title: const Text('Email Address'),
                  subtitle: Text(profile.email),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(
                    isTeacher ? Icons.badge_outlined : Icons.numbers_rounded,
                  ),
                  title: Text(isTeacher ? 'Employee ID' : 'Roll Number'),
                  subtitle: Text(
                    (profile.identifier?.isNotEmpty ?? false)
                        ? profile.identifier!
                        : 'Not set',
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.calendar_today_outlined),
                  title: const Text('Member Since'),
                  subtitle: Text(AppUtils.formatShortDate(profile.createdAt)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: SwitchListTile(
              secondary: Icon(
                auth.themeMode == ThemeMode.dark
                    ? Icons.dark_mode_rounded
                    : Icons.light_mode_rounded,
              ),
              title: const Text('Dark Mode'),
              subtitle: Text(
                auth.themeMode == ThemeMode.system
                    ? 'Following system theme'
                    : (auth.themeMode == ThemeMode.dark ? 'Dark' : 'Light'),
              ),
              value: auth.themeMode == ThemeMode.dark ||
                  (auth.themeMode == ThemeMode.system &&
                      Theme.of(context).brightness == Brightness.dark),
              onChanged: (enabled) {
                auth.setThemeMode(enabled ? ThemeMode.dark : ThemeMode.light);
              },
            ),
          ),
          if (!isTeacher) ...[
            const SizedBox(height: 16),
            _StudentRemindersCard(userId: profile.id),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.absentColor,
              foregroundColor: Colors.white,
            ),
            onPressed: auth.isLoading ? null : () => _confirmLogout(context),
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Log Out'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text('Are you sure you want to log out of your account?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.absentColor,
              minimumSize: const Size(90, 42),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      context.read<TeacherProvider>().reset();
      context.read<StudentProvider>().reset();
      await context.read<AuthProvider>().signOut();
    }
  }

  Future<void> _showEditProfileDialog(
    BuildContext context,
    UserProfile profile,
  ) async {
    final nameCtrl = TextEditingController(text: profile.fullName);
    final idCtrl = TextEditingController(text: profile.identifier ?? '');
    final formKey = GlobalKey<FormState>();
    final isTeacher = profile.role == UserRole.teacher;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Profile'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Full Name'),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: idCtrl,
                decoration: InputDecoration(
                  labelText: isTeacher ? 'Employee ID' : 'Roll Number',
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Enter your ${isTeacher ? 'Employee ID' : 'Roll Number'}'
                    : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 42)),
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(ctx).pop(true);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (saved == true && context.mounted) {
      final auth = context.read<AuthProvider>();
      final ok = await auth.updateProfile(
        fullName: nameCtrl.text,
        rollNumber: isTeacher ? null : idCtrl.text,
        employeeId: isTeacher ? idCtrl.text : null,
      );
      if (context.mounted) {
        AppUtils.showSnackBar(
          context,
          ok
              ? 'Profile updated successfully.'
              : (auth.errorMessage ?? 'Could not update profile.'),
          isSuccess: ok,
          isError: !ok,
        );
      }
    }

    nameCtrl.dispose();
    idCtrl.dispose();
  }
}

class _StudentRemindersCard extends StatefulWidget {
  const _StudentRemindersCard({required this.userId});

  final String userId;

  @override
  State<_StudentRemindersCard> createState() => _StudentRemindersCardState();
}

class _StudentRemindersCardState extends State<_StudentRemindersCard> {
  bool _enabled = true;
  bool _notificationsAllowed = true;
  bool _showBlockedCard = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final enabled = await ReminderService.instance.isEnabledForUser(
      widget.userId,
    );
    final allowed = await ReminderService.instance.areNotificationsAllowed();
    final showBlocked = !allowed &&
        enabled &&
        await ReminderService.instance.consumeOneTimeBlockedNotice(
          widget.userId,
        );
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _notificationsAllowed = allowed;
      _showBlockedCard = showBlocked || (!allowed && enabled);
      _loading = false;
    });
  }

  Future<void> _toggle(bool value) async {
    setState(() => _enabled = value);
    final classes = context.read<StudentProvider>().classes;
    await ReminderService.instance.setEnabledForUser(
      userId: widget.userId,
      enabled: value,
      classes: classes,
    );
    final allowed = await ReminderService.instance.areNotificationsAllowed();
    if (!mounted) return;
    setState(() {
      _notificationsAllowed = allowed;
      _showBlockedCard = value && !allowed;
    });
    AppUtils.showSnackBar(
      context,
      value
          ? 'Class reminders enabled (15 min & 10 min before class).'
          : 'Class reminders turned off.',
      isSuccess: value,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.notifications_active_outlined),
            title: const Text('Class reminders'),
            subtitle: const Text(
              'Alerts 15 min and 10 min before scheduled classes',
            ),
            value: _enabled,
            onChanged: _loading ? null : _toggle,
          ),
        ),
        if (_enabled && !_notificationsAllowed && _showBlockedCard) ...[
          const SizedBox(height: 12),
          BlockedNotificationsNoticeCard(
            onOpenSettings: () async {
              await ReminderService.instance.openSystemNotificationSettings();
              await _loadState();
            },
            onDismiss: () => setState(() => _showBlockedCard = false),
          ),
        ],
      ],
    );
  }
}
