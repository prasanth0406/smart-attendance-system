import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../models/report_models.dart';
import '../../providers/teacher_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

enum _ReportViewMode { students, sessions }

/// Teacher Reports tab showing per-student percentages (<75% flagged) and per-date history.
class TeacherReportsTab extends StatefulWidget {
  const TeacherReportsTab({super.key});

  @override
  State<TeacherReportsTab> createState() => _TeacherReportsTabState();
}

class _TeacherReportsTabState extends State<TeacherReportsTab> {
  _ReportViewMode _mode = _ReportViewMode.students;

  @override
  Widget build(BuildContext context) {
    final teacher = context.watch<TeacherProvider>();
    final classes = teacher.classes;
    final selectedClass = teacher.selectedReportClass;
    final report = teacher.classReport;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Attendance Reports'),
        actions: [
          if (selectedClass != null)
            IconButton(
              tooltip: 'Refresh Report',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => teacher.loadClassReport(selectedClass),
            ),
        ],
      ),
      body: classes.isEmpty
          ? const EmptyState(
              icon: Icons.analytics_outlined,
              title: 'No classes yet',
              subtitle:
                  'Create a class and run attendance sessions to view analytics here.',
            )
          : RefreshIndicator(
              onRefresh: () async {
                if (selectedClass != null) {
                  await teacher.loadClassReport(selectedClass);
                }
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: selectedClass?.id,
                    decoration: const InputDecoration(
                      labelText: 'Select Class',
                      prefixIcon: Icon(Icons.class_outlined),
                    ),
                    items: classes
                        .map(
                          (c) => DropdownMenuItem<String>(
                            value: c.id,
                            child: Text('${c.name} (${c.subject})'),
                          ),
                        )
                        .toList(),
                    onChanged: (id) {
                      if (id == null) return;
                      final cls = classes.firstWhere((c) => c.id == id);
                      teacher.selectReportClass(cls);
                    },
                  ),
                  const SizedBox(height: 14),
                  SegmentedButton<_ReportViewMode>(
                    segments: const [
                      ButtonSegment(
                        value: _ReportViewMode.students,
                        label: Text('By Student'),
                        icon: Icon(Icons.people_outline),
                      ),
                      ButtonSegment(
                        value: _ReportViewMode.sessions,
                        label: Text('By Date'),
                        icon: Icon(Icons.calendar_month_outlined),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (sel) =>
                        setState(() => _mode = sel.first),
                  ),
                  const SizedBox(height: 16),
                  if (teacher.isLoadingReport)
                    const LoadingSkeletonList(itemCount: 4, itemHeight: 84)
                  else if (report == null)
                    const EmptyState(
                      icon: Icons.bar_chart_rounded,
                      title: 'Select a class',
                      subtitle: 'Choose a class above to inspect attendance data.',
                    )
                  else ...[
                    Row(
                      children: [
                        Expanded(
                          child: _MiniSummaryCard(
                            label: 'Sessions',
                            value: '${report.sessionSummaries.length}',
                            color: AppTheme.primaryColor,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _MiniSummaryCard(
                            label: 'Students',
                            value: '${report.studentSummaries.length}',
                            color: AppTheme.secondaryColor,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _MiniSummaryCard(
                            label: '< 75% Alert',
                            value: '${report.lowAttendanceCount}',
                            color: report.lowAttendanceCount > 0
                                ? AppTheme.absentColor
                                : AppTheme.presentColor,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    if (_mode == _ReportViewMode.students)
                      ..._buildStudentBreakdown(context, theme, report)
                    else
                      ..._buildSessionBreakdown(
                        context,
                        theme,
                        report,
                        selectedClass!,
                      ),
                  ],
                ],
              ),
            ),
    );
  }

  List<Widget> _buildStudentBreakdown(
    BuildContext context,
    ThemeData theme,
    ClassAttendanceReport report,
  ) {
    if (report.studentSummaries.isEmpty) {
      return const [
        EmptyState(
          icon: Icons.group_off_outlined,
          title: 'No students enrolled',
          subtitle: 'Students who join this class will appear here.',
        ),
      ];
    }

    return report.studentSummaries.map((summary) {
      final isLow = summary.isLowAttendance;
      final pct = summary.percentage;
      final accent = isLow ? AppTheme.absentColor : AppTheme.presentColor;

      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: isLow
                  ? AppTheme.absentColor.withValues(alpha: 0.6)
                  : theme.dividerColor.withValues(alpha: 0.25),
              width: isLow ? 1.5 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  summary.student.fullName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              if (isLow) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.absentColor
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    'LOW (<75%)',
                                    style: TextStyle(
                                      color: AppTheme.absentColor,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Roll: ${summary.student.rollNumber ?? 'N/A'} • ${summary.attendedCount}/${summary.totalSessions} attended',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${pct.toStringAsFixed(0)}%',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w900,
                        color: accent,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 8,
                    value: (pct / 100).clamp(0.0, 1.0),
                    backgroundColor: accent.withValues(alpha: 0.14),
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Present: ${summary.presentCount}  •  Late: ${summary.lateCount}  •  Absent: ${summary.absentCount}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }).toList();
  }

  List<Widget> _buildSessionBreakdown(
    BuildContext context,
    ThemeData theme,
    ClassAttendanceReport report,
    Classroom selectedClass,
  ) {
    if (report.sessionSummaries.isEmpty) {
      return const [
        EmptyState(
          icon: Icons.event_busy_outlined,
          title: 'No sessions recorded',
          subtitle: 'Start an attendance session for this class to see date-wise logs.',
        ),
      ];
    }

    return report.sessionSummaries.map((item) {
      final session = item.session;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              await context.push(
                '/teacher/session/${session.id}',
                extra: session,
              );
              if (context.mounted) {
                context.read<TeacherProvider>().loadClassReport(selectedClass);
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppUtils.formatDate(session.startsAt),
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${AppUtils.formatTime(session.startsAt)} • Code ${session.sessionCode}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            _CountPill(
                              label: '${item.presentCount} Present',
                              color: AppTheme.presentColor,
                            ),
                            _CountPill(
                              label: '${item.lateCount} Late',
                              color: AppTheme.lateColor,
                            ),
                            _CountPill(
                              label: '${item.absentCount} Absent',
                              color: AppTheme.absentColor,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.edit_note_rounded),
                ],
              ),
            ),
          ),
        ),
      );
    }).toList();
  }
}

class _MiniSummaryCard extends StatelessWidget {
  const _MiniSummaryCard({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: color,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
