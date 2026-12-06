import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

/// Student Home tab showing greeting, overall circular progress, and active sessions.
class StudentHomeTab extends StatelessWidget {
  const StudentHomeTab({
    super.key,
    required this.onSwitchTab,
  });

  final ValueChanged<int> onSwitchTab;

  @override
  Widget build(BuildContext context) {
    final profile = context.watch<AuthProvider>().profile;
    final student = context.watch<StudentProvider>();
    final theme = Theme.of(context);

    final overallPct = student.overallAttendancePercentage;
    final isLow = student.history.isNotEmpty &&
        overallPct < AppConstants.lowAttendanceThreshold;
    final ringColor = isLow ? AppTheme.absentColor : AppTheme.presentColor;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Student Home'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: profile == null
                ? null
                : () => student.loadAll(profile.id),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (profile != null) {
            await student.loadAll(profile.id);
          }
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: AppTheme.studentGradient,
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.secondaryColor.withValues(alpha: 0.25),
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
                    profile?.fullName ?? 'Student',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (profile?.rollNumber != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Roll No: ${profile!.rollNumber}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.white.withValues(alpha: 0.88),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: AppTheme.secondaryColor,
                    ),
                    onPressed: () async {
                      await context.push('/student/mark-attendance');
                      if (profile != null && context.mounted) {
                        student.loadAll(profile.id);
                      }
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('Scan QR / Enter Code'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            if (student.isLoading && student.classes.isEmpty)
              const LoadingSkeletonList(itemCount: 3, itemHeight: 96)
            else ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 92,
                        height: 92,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            CircularProgressIndicator(
                              value: (overallPct / 100).clamp(0.0, 1.0),
                              strokeWidth: 10,
                              strokeCap: StrokeCap.round,
                              backgroundColor: ringColor.withValues(alpha: 0.14),
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(ringColor),
                            ),
                            Center(
                              child: Text(
                                '${overallPct.toStringAsFixed(0)}%',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w900,
                                  color: ringColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Overall Attendance',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              (student.totalPresent +
                                          student.totalLate +
                                          student.totalAbsent) ==
                                      0
                                  ? 'No sessions recorded yet'
                                  : isLow
                                      ? 'Below 75% minimum requirement'
                                      : 'Great! Above 75% threshold',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: isLow
                                    ? AppTheme.absentColor
                                    : theme.colorScheme.onSurfaceVariant,
                                fontWeight:
                                    isLow ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 10,
                              children: [
                                _MiniStat(
                                  label: 'Present',
                                  value: student.totalPresent,
                                  color: AppTheme.presentColor,
                                ),
                                _MiniStat(
                                  label: 'Late',
                                  value: student.totalLate,
                                  color: AppTheme.lateColor,
                                ),
                                _MiniStat(
                                  label: 'Absent',
                                  value: student.totalAbsent,
                                  color: AppTheme.absentColor,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Active Sessions Now',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextButton(
                    onPressed: () => onSwitchTab(1),
                    child: const Text('My Classes'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (student.activeSessions.isEmpty)
                EmptyState(
                  icon: Icons.event_available_outlined,
                  title: 'No active sessions right now',
                  subtitle: student.classes.isEmpty
                      ? 'Join a class first using your teacher\'s 6-character code.'
                      : 'When a teacher starts an attendance session, it will appear here.',
                  actionLabel: student.classes.isEmpty ? 'Join a Class' : null,
                  onAction:
                      student.classes.isEmpty ? () => onSwitchTab(1) : null,
                )
              else
                ...student.activeSessions.map((session) {
                  final marked = session.alreadyMarked;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: (marked
                                  ? AppTheme.presentColor
                                  : AppTheme.secondaryColor)
                              .withValues(alpha: 0.14),
                          child: Icon(
                            marked
                                ? Icons.check_circle_rounded
                                : Icons.sensors_rounded,
                            color: marked
                                ? AppTheme.presentColor
                                : AppTheme.secondaryColor,
                          ),
                        ),
                        title: Text(
                          session.className ?? 'Class Session',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          '${session.subject ?? ''}'
                          '${session.requireBle ? ' • Bluetooth required' : ''}'
                          ' • Expires ${AppUtils.formatTime(session.expiresAt)}',
                        ),
                        trailing: marked
                            ? Chip(
                                label: Text(
                                  (session.markedStatus ?? 'present')
                                      .toUpperCase(),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.presentColor,
                                  ),
                                ),
                              )
                            : FilledButton(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(86, 38),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                ),
                                onPressed: () async {
                                  await context.push(
                                    '/student/mark-attendance?sessionId=${session.id}',
                                  );
                                  if (profile != null && context.mounted) {
                                    student.loadAll(profile.id);
                                  }
                                },
                                child: const Text('Mark'),
                              ),
                      ),
                    ),
                  );
                }),
              if (student.classes.isNotEmpty) ...[
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'My Classes & Marks',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    TextButton(
                      onPressed: () => onSwitchTab(1),
                      child: const Text('See All'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...student.classes.map((cls) {
                  final pct = cls.attendancePercentage ?? 0.0;
                  final isClsLow = (cls.totalSessions ?? 0) > 0 && pct < 75.0;
                  final color = isClsLow
                      ? AppTheme.absentColor
                      : AppTheme.presentColor;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => context.push(
                        '/student/class/${cls.id}',
                        extra: cls,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${cls.name} • ${cls.subject}',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${pct.toStringAsFixed(1)}%',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: color,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                Text(
                                  'P: ${cls.presentCount ?? 0}  L: ${cls.lateCount ?? 0}  A: ${cls.absentCount ?? 0}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (cls.attendanceMaxMarks != null &&
                                    cls.marks != null)
                                  Text(
                                    'Attendance marks: ${Classroom.formatCompactNumber(cls.marks!)} / ${Classroom.formatCompactNumber(cls.attendanceMaxMarks!)}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.primary,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          '$value $label',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
      ],
    );
  }
}
