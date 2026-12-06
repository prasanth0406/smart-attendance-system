import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/attendance_analytics_models.dart';
import '../../models/attendance_record.dart';
import '../../models/classroom.dart';
import '../../providers/student_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

/// Student class detail screen showing own attendance, marks breakdown, and session history.
class StudentClassDetailScreen extends StatefulWidget {
  const StudentClassDetailScreen({
    super.key,
    required this.classId,
    this.initialClass,
  });

  final String classId;
  final Classroom? initialClass;

  @override
  State<StudentClassDetailScreen> createState() =>
      _StudentClassDetailScreenState();
}

class _StudentClassDetailScreenState extends State<StudentClassDetailScreen> {
  late Future<StudentClassDetailData> _detailFuture;

  @override
  void initState() {
    super.initState();
    _detailFuture = context.read<StudentProvider>().fetchMyClassDetail(
      widget.classId,
    );
  }

  void _reload() {
    setState(() {
      _detailFuture = context.read<StudentProvider>().fetchMyClassDetail(
        widget.classId,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.initialClass?.name ?? 'Class Attendance'),
      ),
      body: FutureBuilder<StudentClassDetailData>(
        future: _detailFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const LoadingSkeletonList(itemCount: 4, itemHeight: 100);
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline_rounded, size: 44),
                    const SizedBox(height: 12),
                    Text(
                      AppUtils.extractErrorMessage(snapshot.error!),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    FilledButton(
                      onPressed: _reload,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snapshot.data!;
          final cls = data.classroom;
          final isLow = data.totalSessions > 0 && data.percentage < 75.0;
          final pctColor = isLow ? AppTheme.absentColor : AppTheme.presentColor;

          return RefreshIndicator(
            onRefresh: () async => _reload(),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: AppTheme.studentGradient,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cls.name,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${cls.subject}${cls.teacherName?.isNotEmpty == true ? ' • ${cls.teacherName}' : ''}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: Colors.white.withValues(alpha: 0.9),
                        ),
                      ),
                      if (cls.hasSchedule) ...[
                        const SizedBox(height: 8),
                        Text(
                          cls.scheduleSummary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Your Attendance Summary',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: pctColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${data.percentage.toStringAsFixed(2)}%',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: pctColor,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            minHeight: 8,
                            value: (data.percentage / 100.0).clamp(0.0, 1.0),
                            backgroundColor: pctColor.withValues(alpha: 0.14),
                            valueColor: AlwaysStoppedAnimation<Color>(pctColor),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _CountTile(
                              label: 'Present',
                              value: data.presentCount,
                              color: AppTheme.presentColor,
                            ),
                            _CountTile(
                              label: 'Late',
                              value: data.lateCount,
                              color: AppTheme.lateColor,
                            ),
                            _CountTile(
                              label: 'Absent',
                              value: data.absentCount,
                              color: AppTheme.absentColor,
                            ),
                            _CountTile(
                              label: 'Total',
                              value: data.totalSessions,
                              color: theme.colorScheme.primary,
                            ),
                          ],
                        ),
                        if (data.attendanceMaxMarks != null &&
                            data.marks != null) ...[
                          const Divider(height: 24),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer
                                  .withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Attendance marks: ${Classroom.formatCompactNumber(data.marks!)} / ${Classroom.formatCompactNumber(data.attendanceMaxMarks!)}',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'How it is calculated:\n'
                                  '• Weighted attended = ${data.presentCount} + (${data.lateCount} × ${Classroom.formatCompactNumber(data.lateCountsAs)})\n'
                                  '• Percentage = Weighted / ${data.totalSessions} × 100 = ${data.percentage.toStringAsFixed(2)}%\n'
                                  '• Marks = (${data.percentage.toStringAsFixed(2)} / 100) × ${Classroom.formatCompactNumber(data.attendanceMaxMarks!)} = ${Classroom.formatCompactNumber(data.marks!)}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else ...[
                          const Divider(height: 24),
                          Text(
                            'Calculation: (${data.presentCount} Present + ${data.lateCount} Late × ${Classroom.formatCompactNumber(data.lateCountsAs)}) / ${data.totalSessions} sessions × 100',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Session History',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                if (data.sessions.isEmpty)
                  const Card(
                    child: EmptyState(
                      icon: Icons.history_rounded,
                      title: 'No Sessions Recorded Yet',
                      subtitle:
                          'Sessions held after you joined this class will appear here.',
                    ),
                  )
                else
                  ...data.sessions.map((s) {
                    final color = switch (s.status) {
                      AttendanceStatus.present => AppTheme.presentColor,
                      AttendanceStatus.late => AppTheme.lateColor,
                      AttendanceStatus.absent => AppTheme.absentColor,
                      null => Colors.blueGrey,
                    };
                    final label = s.status?.label ?? 'Active';
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: color.withValues(alpha: 0.14),
                          child: Icon(
                            s.status == AttendanceStatus.present
                                ? Icons.check_circle_outline
                                : (s.status == AttendanceStatus.late
                                      ? Icons.schedule_rounded
                                      : Icons.cancel_outlined),
                            color: color,
                          ),
                        ),
                        title: Text(
                          s.localDate.isNotEmpty
                              ? '${s.localDate} • ${AppUtils.formatTime(s.startsAt)}'
                              : AppUtils.formatDateTime(s.startsAt),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          s.markedAt != null
                              ? 'Recorded ${AppUtils.formatTime(s.markedAt!)}'
                              : 'Session started ${AppUtils.formatTime(s.startsAt)}',
                        ),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            label,
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CountTile extends StatelessWidget {
  const _CountTile({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$value',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: color,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
