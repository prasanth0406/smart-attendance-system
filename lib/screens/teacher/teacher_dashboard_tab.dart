import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';
import '../../widgets/stat_card.dart';

/// Teacher Dashboard tab showing summary metrics, quick Start Attendance CTA, and recent sessions.
class TeacherDashboardTab extends StatelessWidget {
  const TeacherDashboardTab({
    super.key,
    required this.onSwitchTab,
  });

  final ValueChanged<int> onSwitchTab;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final teacher = context.watch<TeacherProvider>();
    final profile = auth.profile;
    final stats = teacher.dashboardStats;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Teacher Dashboard'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: profile == null
                ? null
                : () => teacher.loadDashboard(profile.id),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (profile != null) {
            await Future.wait([
              teacher.loadDashboard(profile.id),
              teacher.loadClasses(profile.id),
            ]);
          }
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: AppTheme.teacherGradient,
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.primaryColor.withValues(alpha: 0.25),
                    blurRadius: 16,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${AppUtils.greetingForHour(DateTime.now().hour)},',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    profile?.fullName ?? 'Instructor',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: AppTheme.primaryColor,
                    ),
                    onPressed: () async {
                      await context.push('/teacher/start-attendance');
                      if (profile != null && context.mounted) {
                        teacher.loadDashboard(profile.id);
                      }
                    },
                    icon: const Icon(Icons.qr_code_2_rounded),
                    label: const Text('Start Attendance Session'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            if (teacher.isLoadingDashboard && stats == null)
              const LoadingSkeletonList(itemCount: 3, itemHeight: 96)
            else ...[
              LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth > 540;
                  final cards = [
                    StatCard(
                      label: 'Total Classes',
                      value: '${stats?.totalClasses ?? 0}',
                      icon: Icons.class_rounded,
                      color: AppTheme.primaryColor,
                      onTap: () => onSwitchTab(1),
                    ),
                    StatCard(
                      label: 'Total Students',
                      value: '${stats?.totalStudents ?? 0}',
                      icon: Icons.groups_rounded,
                      color: AppTheme.secondaryColor,
                      onTap: () => onSwitchTab(1),
                    ),
                    StatCard(
                      label: "Today's Sessions",
                      value: '${stats?.todaySessions ?? 0}',
                      icon: Icons.event_available_rounded,
                      color: AppTheme.accentColor,
                      onTap: () => onSwitchTab(2),
                    ),
                  ];

                  if (isWide) {
                    return Row(
                      children: cards
                          .map((c) => Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 5),
                                  child: c,
                                ),
                              ))
                          .toList(),
                    );
                  }

                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: cards[0]),
                          const SizedBox(width: 12),
                          Expanded(child: cards[1]),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SizedBox(width: double.infinity, child: cards[2]),
                    ],
                  );
                },
              ),
              if (stats != null && stats.activeSessions.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text(
                  'Live Active Sessions',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                ...stats.activeSessions.map(
                  (session) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      color: AppTheme.presentColor.withValues(alpha: 0.08),
                      child: ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppTheme.presentColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.sensors_rounded,
                            color: AppTheme.presentColor,
                          ),
                        ),
                        title: Text(
                          session.className ?? 'Class Session',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          'Code: ${session.sessionCode} • Ends ${AppUtils.formatTime(session.expiresAt)}',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () async {
                          await context.push(
                            '/teacher/start-attendance',
                            extra: session,
                          );
                          if (profile != null && context.mounted) {
                            teacher.loadDashboard(profile.id);
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Recent Sessions',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextButton(
                    onPressed: () => onSwitchTab(2),
                    child: const Text('View Reports'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (stats == null || stats.recentSessions.isEmpty)
                EmptyState(
                  icon: Icons.history_toggle_off_rounded,
                  title: 'No attendance sessions yet',
                  subtitle:
                      'Create a class and start your first QR or 6-digit code session.',
                  actionLabel: 'Start Session',
                  onAction: () => context.push('/teacher/start-attendance'),
                )
              else
                ...stats.recentSessions.map(
                  (session) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: (session.isCurrentlyActive
                                  ? AppTheme.presentColor
                                  : AppTheme.primaryColor)
                              .withValues(alpha: 0.12),
                          child: Icon(
                            session.isCurrentlyActive
                                ? Icons.play_circle_fill_rounded
                                : Icons.fact_check_outlined,
                            color: session.isCurrentlyActive
                                ? AppTheme.presentColor
                                : AppTheme.primaryColor,
                          ),
                        ),
                        title: Text(
                          session.className ?? 'Session ${session.sessionCode}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          '${session.subject ?? ''} • ${AppUtils.formatDateTime(session.startsAt)}',
                        ),
                        trailing: Chip(
                          label: Text(
                            session.isCurrentlyActive ? 'LIVE' : session.sessionCode,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                              color: session.isCurrentlyActive
                                  ? AppTheme.presentColor
                                  : null,
                            ),
                          ),
                        ),
                        onTap: () async {
                          await context.push(
                            '/teacher/session/${session.id}',
                            extra: session,
                          );
                          if (profile != null && context.mounted) {
                            teacher.loadDashboard(profile.id);
                          }
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
