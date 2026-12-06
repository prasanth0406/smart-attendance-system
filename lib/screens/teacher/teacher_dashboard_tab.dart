import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/attendance_analytics_models.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../services/export_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';
import '../../widgets/stat_card.dart';

/// Teacher Dashboard tab showing today's schedule, live stats, per-class cards, and attendance trend.
class TeacherDashboardTab extends StatefulWidget {
  const TeacherDashboardTab({
    super.key,
    required this.onSwitchTab,
  });

  final ValueChanged<int> onSwitchTab;

  @override
  State<TeacherDashboardTab> createState() => _TeacherDashboardTabState();
}

class _TeacherDashboardTabState extends State<TeacherDashboardTab> {
  int _trendDays = 7;
  bool _isExportingAll = false;

  Future<void> _exportAllClasses(String teacherId) async {
    setState(() => _isExportingAll = true);
    try {
      final teacher = context.read<TeacherProvider>();
      final sheets = await teacher.fetchAllClassSheets(teacherId);
      if (!mounted) return;
      if (sheets.isEmpty) {
        AppUtils.showSnackBar(
          context,
          'No classes available to export.',
          isError: true,
        );
        return;
      }
      final bytes = await ExportService.generateAllClassesSummaryExcelBytes(
        sheets,
      );
      final stamp = DateFormat('yyyy-MM-dd').format(DateTime.now());
      await ExportService.shareFileBytes(
        fileName: 'All_Classes_Attendance_Summary_$stamp.xlsx',
        bytes: bytes,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        shareText: 'All classes attendance summary ($stamp)',
      );
    } catch (e) {
      if (mounted) {
        AppUtils.showSnackBar(
          context,
          AppUtils.extractErrorMessage(e),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final teacher = context.watch<TeacherProvider>();
    final profile = auth.profile;
    final overview = teacher.dashboardOverview;
    final theme = Theme.of(context);

    final parsedDate = overview != null ? DateTime.tryParse(overview.date) : null;
    final dateLabel = parsedDate != null
        ? DateFormat('EEE, MMM d, yyyy').format(parsedDate)
        : DateFormat('EEE, MMM d, yyyy').format(DateTime.now());
    final lastUpdated = teacher.lastDashboardUpdated;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Teacher Dashboard'),
        actions: [
          if (profile != null &&
              (overview?.classCards.isNotEmpty ?? teacher.classes.isNotEmpty))
            IconButton(
              tooltip: 'Export all classes summary (.xlsx)',
              onPressed:
                  _isExportingAll ? null : () => _exportAllClasses(profile.id),
              icon: _isExportingAll
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_rounded),
            ),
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          dateLabel,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (lastUpdated != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            'Updated ${DateFormat('hh:mm a').format(lastUpdated)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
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
            const SizedBox(height: 20),
            if (teacher.isLoadingDashboard && overview == null)
              const LoadingSkeletonList(itemCount: 4, itemHeight: 100)
            else ...[
              // Core summary row + today P/L/A breakdown
              Row(
                children: [
                  Expanded(
                    child: StatCard(
                      label: 'Classes',
                      value: '${overview?.totalClasses ?? 0}',
                      icon: Icons.class_outlined,
                      color: AppTheme.primaryColor,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: StatCard(
                      label: 'Students',
                      value: '${overview?.totalStudents ?? 0}',
                      icon: Icons.groups_outlined,
                      color: AppTheme.secondaryColor,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: StatCard(
                      label: 'Today',
                      value: '${overview?.todaySessionsCount ?? 0}',
                      icon: Icons.today_rounded,
                      color: AppTheme.accentColor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _TodayCountPill(
                        label: 'Today Present',
                        count: overview?.todayPresent ?? 0,
                        color: AppTheme.presentColor,
                      ),
                      _TodayCountPill(
                        label: 'Today Late',
                        count: overview?.todayLate ?? 0,
                        color: AppTheme.lateColor,
                      ),
                      _TodayCountPill(
                        label: 'Today Absent',
                        count: overview?.todayAbsent ?? 0,
                        color: AppTheme.absentColor,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 22),

              // Today's scheduled classes
              Text(
                "Today's Schedule",
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              if (overview == null || overview.todayScheduledClasses.isEmpty)
                const Card(
                  child: EmptyState(
                    icon: Icons.event_available_outlined,
                    title: 'No Classes Scheduled Today',
                    subtitle:
                        'Classes configured for today will appear here with upcoming, live, and done status.',
                  ),
                )
              else
                ...overview.todayScheduledClasses.map(
                  (item) => Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      leading: CircleAvatar(
                        backgroundColor: _statusColor(
                          item.status,
                        ).withValues(alpha: 0.14),
                        child: Icon(
                          Icons.schedule_rounded,
                          color: _statusColor(item.status),
                        ),
                      ),
                      title: Text(
                        '${item.name} • ${item.subject}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '${item.timeRangeLabel} • ${item.enrolledCount} students',
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: _statusColor(
                            item.status,
                          ).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          item.status.label,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: _statusColor(item.status),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      onTap: () {
                        if (item.activeSessionId != null) {
                          context.push('/teacher/session/${item.activeSessionId}');
                        } else {
                          context.push('/teacher/class/${item.id}');
                        }
                      },
                    ),
                  ),
                ),

              // Active sessions if any
              if (overview != null && overview.activeSessions.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Icon(
                      Icons.sensors_rounded,
                      color: AppTheme.presentColor,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Live Active Sessions',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ...overview.activeSessions.map(
                  (session) => Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      leading: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppTheme.presentColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.qr_code_rounded,
                          color: AppTheme.presentColor,
                        ),
                      ),
                      title: Text(
                        session.className ?? 'Active Class',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        'Code: ${session.sessionCode} • Started ${AppUtils.formatTime(session.startsAt)}',
                      ),
                      trailing: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(84, 38),
                        ),
                        onPressed: () {
                          context.push(
                            '/teacher/start-attendance',
                            extra: session,
                          );
                        },
                        child: const Text('Resume'),
                      ),
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 22),
              // Attendance Trend Chart (7 / 30 days)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Attendance Trend',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment<int>(value: 7, label: Text('7d')),
                      ButtonSegment<int>(value: 30, label: Text('30d')),
                    ],
                    selected: {_trendDays},
                    onSelectionChanged: (sel) =>
                        setState(() => _trendDays = sel.first),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _AttendanceTrendCard(
                points: overview?.dailyTrend ?? const [],
                daysWindow: _trendDays,
              ),

              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Your Classes',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.onSwitchTab(1),
                    child: const Text('Manage'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (overview == null || overview.classCards.isEmpty)
                const Card(
                  child: EmptyState(
                    icon: Icons.class_outlined,
                    title: 'No Classes Yet',
                    subtitle:
                        'Create a class in the Classes tab to view attendance cards and student summaries.',
                  ),
                )
              else
                ...overview.classCards.map(
                  (card) => _DashboardClassCard(
                    card: card,
                    onTap: () => context.push(
                      '/teacher/class/${card.classroom.id}',
                      extra: card.classroom,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  static Color _statusColor(ScheduledClassStatus status) {
    switch (status) {
      case ScheduledClassStatus.live:
        return AppTheme.presentColor;
      case ScheduledClassStatus.done:
        return Colors.blueGrey;
      case ScheduledClassStatus.upcoming:
        return AppTheme.primaryColor;
    }
  }
}

class _TodayCountPill extends StatelessWidget {
  const _TodayCountPill({
    required this.label,
    required this.count,
    required this.color,
  });

  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$count',
          style: theme.textTheme.titleLarge?.copyWith(
            color: color,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _AttendanceTrendCard extends StatelessWidget {
  const _AttendanceTrendCard({
    required this.points,
    required this.daysWindow,
  });

  final List<DailyAttendancePoint> points;
  final int daysWindow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sliced = points.length > daysWindow
        ? points.sublist(points.length - daysWindow)
        : points;
    final hasAnyData = sliced.any((p) => p.totalRecords > 0);

    if (!hasAnyData) {
      return const Card(
        child: EmptyState(
          icon: Icons.show_chart_rounded,
          title: 'No Trend Data Yet',
          subtitle:
              'Once attendance sessions finish, daily percentages will plot here.',
        ),
      );
    }

    final spots = <FlSpot>[];
    for (int i = 0; i < sliced.length; i++) {
      final p = sliced[i];
      if (p.attendancePercentage != null) {
        spots.add(FlSpot(i.toDouble(), p.attendancePercentage!));
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 18, 18, 12),
        child: SizedBox(
          height: 190,
          child: LineChart(
            LineChartData(
              minY: 0,
              maxY: 100,
              gridData: FlGridData(
                show: true,
                horizontalInterval: 25,
                getDrawingHorizontalLine: (value) => FlLine(
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
                  strokeWidth: 1,
                ),
                drawVerticalLine: false,
              ),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: 25,
                    reservedSize: 36,
                    getTitlesWidget: (value, meta) => Text(
                      '${value.toInt()}%',
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: daysWindow <= 7 ? 1 : 6,
                    getTitlesWidget: (value, meta) {
                      final idx = value.toInt();
                      if (idx < 0 || idx >= sliced.length) {
                        return const SizedBox.shrink();
                      }
                      final dt = sliced[idx].parsedDate;
                      final label = dt != null
                          ? DateFormat('M/d').format(dt)
                          : sliced[idx].date;
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(label, style: theme.textTheme.labelSmall),
                      );
                    },
                  ),
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  isCurved: true,
                  preventCurveOverShooting: true,
                  color: AppTheme.primaryColor,
                  barWidth: 3,
                  dotData: FlDotData(show: spots.length <= 12),
                  belowBarData: BarAreaData(
                    show: true,
                    color: AppTheme.primaryColor.withValues(alpha: 0.14),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardClassCard extends StatelessWidget {
  const _DashboardClassCard({
    required this.card,
    required this.onTap,
  });

  final TeacherClassCard card;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cls = card.classroom;
    final pct = cls.attendancePercentage;
    final pctColor = pct == null
        ? AppTheme.primaryColor
        : (pct < 75 ? AppTheme.absentColor : AppTheme.presentColor);
    final last = card.lastSession;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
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
                        Text(
                          cls.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${cls.subject} • ${cls.enrolledCount} students',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: pctColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      pct != null ? '${pct.toStringAsFixed(1)}%' : 'No data',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: pctColor,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (last != null)
                    _CardInfoChip(
                      label:
                          'Last: ${last.presentCount}P / ${last.lateCount}L / ${last.absentCount}A',
                      color: AppTheme.secondaryColor,
                    )
                  else
                    const _CardInfoChip(
                      label: 'No sessions yet',
                      color: Colors.blueGrey,
                    ),
                  _CardInfoChip(
                    label: '<75%: ${card.lowAttendanceCount}',
                    color: card.lowAttendanceCount > 0
                        ? AppTheme.absentColor
                        : AppTheme.presentColor,
                  ),
                  if (cls.hasSchedule)
                    _CardInfoChip(
                      label: cls.scheduleSummary,
                      color: AppTheme.primaryColor,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CardInfoChip extends StatelessWidget {
  const _CardInfoChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
