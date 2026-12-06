import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/attendance_analytics_models.dart';
import '../../models/attendance_record.dart';
import '../../models/classroom.dart';
import '../../models/enrollment.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../services/export_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';
import 'class_settings_screen.dart';

/// Detailed Teacher Class screen with Today, Students, Sheet (Excel/CSV) tabs & Class Settings.
class ClassDetailScreen extends StatefulWidget {
  const ClassDetailScreen({
    super.key,
    required this.classId,
    this.classroom,
  });

  final String classId;
  final Classroom? classroom;

  @override
  State<ClassDetailScreen> createState() => _ClassDetailScreenState();
}

class _ClassDetailScreenState extends State<ClassDetailScreen> {
  late Future<List<Enrollment>> _studentsFuture;
  String? _selectedSessionId;
  DateTime? _filterDate;
  bool _isExporting = false;

  @override
  void initState() {
    super.initState();
    _studentsFuture = context.read<TeacherProvider>().fetchClassStudents(
      widget.classId,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadSheet());
  }

  Future<void> _loadSheet() async {
    final sheet = await context.read<TeacherProvider>().loadClassSheet(
      widget.classId,
    );
    if (!mounted || sheet == null) return;
    if (sheet.sessions.isNotEmpty && _selectedSessionId == null) {
      setState(() {
        _selectedSessionId = sheet.sessions.last.id;
      });
    }
  }

  void _reloadAll() {
    setState(() {
      _studentsFuture = context.read<TeacherProvider>().fetchClassStudents(
        widget.classId,
      );
    });
    _loadSheet();
  }

  Future<void> _exportExcel(ClassAttendanceSheet sheet) async {
    setState(() => _isExporting = true);
    try {
      final bytes = await ExportService.generateClassAttendanceExcelBytes(sheet);
      final fileName = ExportService.buildClassFileName(
        sheet.classroom.name,
        extension: 'xlsx',
      );
      await ExportService.shareFileBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        shareText: '${sheet.classroom.name} Attendance Sheet',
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
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportCsv(ClassAttendanceSheet sheet) async {
    setState(() => _isExporting = true);
    try {
      final csvText = await ExportService.generateClassAttendanceCsv(sheet);
      final fileName = ExportService.buildClassFileName(
        sheet.classroom.name,
        extension: 'csv',
      );
      await ExportService.shareFileBytes(
        fileName: fileName,
        bytes: utf8.encode(csvText),
        mimeType: 'text/csv',
        shareText: '${sheet.classroom.name} Attendance Sheet (CSV)',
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
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _confirmDelete(Classroom cls) async {
    final teacherId = context.read<AuthProvider>().profile?.id;
    if (teacherId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Class'),
        content: Text(
          'Delete "${cls.name}" and all its attendance sessions and records? This cannot be undone.',
        ),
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
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      final teacher = context.read<TeacherProvider>();
      final ok = await teacher.deleteClass(
        teacherId: teacherId,
        classId: cls.id,
      );
      if (mounted) {
        if (ok) {
          AppUtils.showSnackBar(
            context,
            'Class deleted.',
            isSuccess: true,
          );
          context.pop();
        } else {
          AppUtils.showSnackBar(
            context,
            teacher.errorMessage ?? 'Could not delete class.',
            isError: true,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final teacher = context.watch<TeacherProvider>();
    final sheet =
        teacher.classSheet?.classroom.id == widget.classId
            ? teacher.classSheet
            : null;
    final fallbackMatches = teacher.classes.where(
      (c) => c.id == widget.classId,
    );
    final cls =
        sheet?.classroom ??
        (fallbackMatches.isNotEmpty
            ? fallbackMatches.first
            : widget.classroom);

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(cls?.name ?? 'Class Details'),
          actions: [
            if (cls != null)
              IconButton(
                tooltip: 'Class settings & schedule',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () async {
                  final updated = await Navigator.of(context).push<Classroom>(
                    MaterialPageRoute(
                      builder: (_) => ClassSettingsScreen(classroom: cls),
                    ),
                  );
                  if (updated != null && mounted) {
                    _reloadAll();
                  }
                },
              ),
            if (cls != null)
              IconButton(
                tooltip: 'Delete class',
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: () => _confirmDelete(cls),
              ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Today'),
              Tab(text: 'Students'),
              Tab(text: 'Sheet'),
            ],
          ),
        ),
        body: cls == null && teacher.isLoadingSheet
            ? const LoadingSkeletonList()
            : cls == null
            ? const Center(child: Text('Class not found.'))
            : TabBarView(
                children: [
                  _buildTodayTab(context, cls, sheet),
                  _buildStudentsTab(context, cls, sheet, teacher.isLoadingSheet),
                  _buildSheetTab(context, cls, sheet, teacher.isLoadingSheet),
                ],
              ),
      ),
    );
  }

  Widget _buildTodayTab(
    BuildContext context,
    Classroom cls,
    ClassAttendanceSheet? sheet,
  ) {
    final theme = Theme.of(context);
    final todayIso = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final todaySessions = (sheet?.sessions ?? const <SheetSessionColumn>[])
        .where((s) => s.localDate == todayIso)
        .toList();

    return RefreshIndicator(
      onRefresh: () async => _reloadAll(),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: AppTheme.teacherGradient,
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
                  cls.subject,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.9),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  cls.scheduleSummary,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (cls.attendanceMaxMarks != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Max attendance marks: ${Classroom.formatCompactNumber(cls.attendanceMaxMarks!)} • Late = ${cls.lateCountsAs.toStringAsFixed(2)} present',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: Colors.white.withValues(alpha: 0.9),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.key_rounded,
                            color: Colors.white,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            cls.classCode,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppTheme.primaryColor,
                      ),
                      tooltip: 'Copy Join Code',
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: cls.classCode));
                        AppUtils.showSnackBar(
                          context,
                          'Join code ${cls.classCode} copied!',
                          isSuccess: true,
                        );
                      },
                      icon: const Icon(Icons.copy_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () async {
                    await context.push('/teacher/start-attendance?classId=${cls.id}');
                    if (mounted) _reloadAll();
                  },
                  icon: const Icon(Icons.qr_code_2_rounded),
                  label: const Text('Start Attendance'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 52),
                ),
                onPressed: () async {
                  final updated = await Navigator.of(context).push<Classroom>(
                    MaterialPageRoute(
                      builder: (_) => ClassSettingsScreen(classroom: cls),
                    ),
                  );
                  if (updated != null && mounted) {
                    _reloadAll();
                  }
                },
                icon: const Icon(Icons.tune_rounded),
                label: const Text('Settings'),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Text(
            "Today's Sessions",
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          if (todaySessions.isEmpty)
            const Card(
              child: EmptyState(
                icon: Icons.event_note_outlined,
                title: 'No Sessions Today',
                subtitle:
                    'Tap "Start Attendance" above to begin taking attendance for this class.',
              ),
            )
          else
            ...todaySessions.map(
              (s) => Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: Icon(
                    s.isActive ? Icons.sensors_rounded : Icons.check_circle_outline,
                    color: s.isActive ? AppTheme.presentColor : AppTheme.primaryColor,
                  ),
                  title: Text(
                    'Session at ${AppUtils.formatTime(s.startsAt)}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    '${s.presentCount} Present • ${s.lateCount} Late • ${s.absentCount} Absent',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => context.push('/teacher/session/${s.id}'),
                ),
              ),
            ),
          const SizedBox(height: 20),
          Text(
            'Enrolled Roster',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          FutureBuilder<List<Enrollment>>(
            future: _studentsFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const LoadingSkeletonList(itemCount: 3, itemHeight: 68);
              }
              final students = snapshot.data ?? [];
              if (students.isEmpty) {
                return Card(
                  child: EmptyState(
                    icon: Icons.groups_outlined,
                    title: 'No Students Enrolled Yet',
                    subtitle:
                        'Share join code ${cls.classCode} with your students.',
                  ),
                );
              }
              return Column(
                children: students
                    .map(
                      (e) => Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: AppTheme.primaryColor.withValues(
                              alpha: 0.12,
                            ),
                            child: Text(
                              (e.student?.fullName ?? 'S').isNotEmpty
                                  ? (e.student?.fullName ?? 'S')[0].toUpperCase()
                                  : 'S',
                              style: const TextStyle(
                                color: AppTheme.primaryColor,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          title: Text(
                            e.student?.fullName ?? 'Student',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            e.student?.rollNumber?.isNotEmpty == true
                                ? 'Roll No: ${e.student!.rollNumber}'
                                : (e.student?.email ?? ''),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildStudentsTab(
    BuildContext context,
    Classroom cls,
    ClassAttendanceSheet? sheet,
    bool isLoading,
  ) {
    if (isLoading && sheet == null) {
      return const LoadingSkeletonList(itemCount: 5, itemHeight: 90);
    }
    if (sheet == null || sheet.students.isEmpty) {
      return const EmptyState(
        icon: Icons.groups_outlined,
        title: 'No Student Records Yet',
        subtitle: 'Enrolled students and their percentages will appear here.',
      );
    }

    final theme = Theme.of(context);
    final sessions = sheet.sessions;
    final matchingSessions = _filterDate == null
        ? sessions
        : sessions
            .where(
              (s) => s.localDate == DateFormat('yyyy-MM-dd').format(_filterDate!),
            )
            .toList();

    final selectedSession = matchingSessions.any((s) => s.id == _selectedSessionId)
        ? matchingSessions.firstWhere((s) => s.id == _selectedSessionId)
        : (matchingSessions.isNotEmpty ? matchingSessions.last : null);

    return RefreshIndicator(
      onRefresh: () async => _loadSheet(),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Overall Student Standing',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          ...sheet.students.map((student) {
            final isLow = student.isLowAttendance;
            final pctColor =
                isLow ? AppTheme.absentColor : AppTheme.presentColor;
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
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
                                student.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                student.rollNumber?.isNotEmpty == true
                                    ? 'Roll No: ${student.rollNumber}'
                                    : student.email,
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
                            '${student.percentage.toStringAsFixed(1)}%',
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
                      spacing: 10,
                      runSpacing: 6,
                      children: [
                        Text(
                          'P: ${student.presentCount}',
                          style: const TextStyle(
                            color: AppTheme.presentColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'L: ${student.lateCount}',
                          style: const TextStyle(
                            color: AppTheme.lateColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'A: ${student.absentCount}',
                          style: const TextStyle(
                            color: AppTheme.absentColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text('Total: ${student.totalSessions}'),
                        if (cls.attendanceMaxMarks != null &&
                            student.marks != null)
                          Text(
                            'Marks: ${Classroom.formatCompactNumber(student.marks!)} / ${Classroom.formatCompactNumber(cls.attendanceMaxMarks!)}',
                            style: TextStyle(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Session-Wise View',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              Row(
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                    ),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _filterDate ?? DateTime.now(),
                        firstDate: DateTime(2024),
                        lastDate: DateTime.now().add(const Duration(days: 30)),
                      );
                      if (picked != null) {
                        setState(() => _filterDate = picked);
                      }
                    },
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(
                      _filterDate == null
                          ? 'Pick Date'
                          : DateFormat('MMM d').format(_filterDate!),
                    ),
                  ),
                  if (_filterDate != null)
                    IconButton(
                      tooltip: 'Clear date filter',
                      onPressed: () => setState(() => _filterDate = null),
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (matchingSessions.isEmpty)
            const Card(
              child: EmptyState(
                icon: Icons.event_busy_outlined,
                title: 'No Sessions For Selected Date',
                subtitle: 'Choose another date or clear the filter.',
              ),
            )
          else ...[
            DropdownButtonFormField<String>(
              initialValue: selectedSession?.id,
              decoration: const InputDecoration(
                labelText: 'Session',
                prefixIcon: Icon(Icons.history_rounded),
              ),
              items: matchingSessions
                  .map(
                    (s) => DropdownMenuItem<String>(
                      value: s.id,
                      child: Text(
                        '${s.localDate} • ${AppUtils.formatTime(s.startsAt)} (${s.presentCount}P/${s.lateCount}L/${s.absentCount}A)',
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (val) => setState(() => _selectedSessionId = val),
            ),
            const SizedBox(height: 12),
            if (selectedSession != null)
              ...sheet.students.map((student) {
                final status = student.sessionStatuses[selectedSession.id];
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    title: Text(
                      student.name,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      student.rollNumber?.isNotEmpty == true
                          ? 'Roll: ${student.rollNumber}'
                          : student.email,
                    ),
                    trailing: _sessionStatusChip(status),
                    onTap: () => context.push(
                      '/teacher/session/${selectedSession.id}',
                    ),
                  ),
                );
              }),
          ],
        ],
      ),
    );
  }

  Widget _sessionStatusChip(AttendanceStatus? status) {
    final Color color;
    final String text;
    switch (status) {
      case AttendanceStatus.present:
        color = AppTheme.presentColor;
        text = 'Present';
      case AttendanceStatus.late:
        color = AppTheme.lateColor;
        text = 'Late';
      case AttendanceStatus.absent:
        color = AppTheme.absentColor;
        text = 'Absent';
      case null:
        color = Colors.blueGrey;
        text = 'N/A';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12),
      ),
    );
  }

  Widget _buildSheetTab(
    BuildContext context,
    Classroom cls,
    ClassAttendanceSheet? sheet,
    bool isLoading,
  ) {
    if (isLoading && sheet == null) {
      return const LoadingSkeletonList(itemCount: 4, itemHeight: 80);
    }
    if (sheet == null) {
      return const EmptyState(
        icon: Icons.table_chart_outlined,
        title: 'Sheet Unavailable',
        subtitle: 'Pull to refresh or check your connection.',
      );
    }

    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _isExporting ? null : () => _exportExcel(sheet),
                    icon: const Icon(Icons.table_view_rounded),
                    label: const Text('Download Excel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isExporting ? null : () => _exportCsv(sheet),
                    icon: const Icon(Icons.description_outlined),
                    label: const Text('Download CSV'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (sheet.students.isEmpty)
          const Card(
            child: EmptyState(
              icon: Icons.groups_outlined,
              title: 'No Enrolled Students',
              subtitle:
                  'Students enrolled in this class will appear in the sheet.',
            ),
          )
        else
          Card(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowColor: WidgetStatePropertyAll(
                  theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
                ),
                columns: [
                  const DataColumn(label: Text('Roll No')),
                  const DataColumn(label: Text('Student Name')),
                  ...sheet.sessions.map(
                    (s) => DataColumn(label: Text(s.localDate)),
                  ),
                  const DataColumn(label: Text('P'), numeric: true),
                  const DataColumn(label: Text('L'), numeric: true),
                  const DataColumn(label: Text('A'), numeric: true),
                  const DataColumn(label: Text('Total'), numeric: true),
                  const DataColumn(label: Text('%'), numeric: true),
                  DataColumn(
                    label: Text(
                      cls.attendanceMaxMarks != null
                          ? 'Marks (/${Classroom.formatCompactNumber(cls.attendanceMaxMarks!)})'
                          : 'Marks',
                    ),
                    numeric: true,
                  ),
                ],
                rows: sheet.students.map((st) {
                  final rowColor = st.isLowAttendance
                      ? WidgetStatePropertyAll(
                          AppTheme.absentColor.withValues(alpha: 0.08),
                        )
                      : null;
                  return DataRow(
                    color: rowColor,
                    cells: [
                      DataCell(Text(st.rollNumber ?? '-')),
                      DataCell(Text(st.name)),
                      ...sheet.sessions.map((s) {
                        final stStatus = st.sessionStatuses[s.id];
                        final code = switch (stStatus) {
                          AttendanceStatus.present => 'P',
                          AttendanceStatus.late => 'L',
                          AttendanceStatus.absent => 'A',
                          null => '-',
                        };
                        return DataCell(Text(code));
                      }),
                      DataCell(Text('${st.presentCount}')),
                      DataCell(Text('${st.lateCount}')),
                      DataCell(Text('${st.absentCount}')),
                      DataCell(Text('${st.totalSessions}')),
                      DataCell(
                        Text(
                          '${st.percentage.toStringAsFixed(2)}%',
                          style: TextStyle(
                            color: st.isLowAttendance
                                ? AppTheme.absentColor
                                : null,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      DataCell(
                        Text(
                          st.marks != null
                              ? st.marks!.toStringAsFixed(2)
                              : 'N/A',
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
          ),
      ],
    );
  }
}
