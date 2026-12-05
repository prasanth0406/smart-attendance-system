import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/utils/app_utils.dart';
import '../../models/attendance_record.dart';
import '../../models/attendance_session.dart';
import '../../models/report_models.dart';
import '../../providers/teacher_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';
import '../../widgets/status_badge.dart';

/// Allows a teacher to view and manually edit student attendance statuses for a session.
class SessionDetailScreen extends StatefulWidget {
  const SessionDetailScreen({
    super.key,
    required this.sessionId,
    this.initialSession,
  });

  final String sessionId;
  final AttendanceSession? initialSession;

  @override
  State<SessionDetailScreen> createState() => _SessionDetailScreenState();
}

class _SessionDetailScreenState extends State<SessionDetailScreen> {
  AttendanceSession? _session;
  List<SessionStudentEntry> _entries = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _session = widget.initialSession;
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final teacher = context.read<TeacherProvider>();
      final session =
          _session ?? await teacher.fetchSessionById(widget.sessionId);
      final entries = await teacher.fetchSessionEntries(session);
      if (!mounted) return;
      setState(() {
        _session = session;
        _entries = entries;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = AppUtils.extractErrorMessage(e));
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _changeStatus(
    SessionStudentEntry entry,
    AttendanceStatus newStatus,
  ) async {
    final teacher = context.read<TeacherProvider>();
    final ok = await teacher.updateStudentStatus(
      sessionId: widget.sessionId,
      studentId: entry.student.id,
      status: newStatus,
    );

    if (!mounted) return;
    if (ok) {
      AppUtils.showSnackBar(
        context,
        '${entry.student.fullName} marked as ${newStatus.label}.',
        isSuccess: true,
      );
      await _loadData();
    } else {
      AppUtils.showSnackBar(
        context,
        teacher.errorMessage ?? 'Could not update attendance status.',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = _session;

    return Scaffold(
      appBar: AppBar(
        title: Text(session?.className ?? 'Session Attendance'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadData,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: _isLoading
            ? const LoadingSkeletonList()
            : _error != null
                ? EmptyState(
                    icon: Icons.error_outline_rounded,
                    title: 'Could not load session',
                    subtitle: _error!,
                    actionLabel: 'Retry',
                    onAction: _loadData,
                  )
                : ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (session != null)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  session.className ?? 'Class Session',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${session.subject ?? ''} • ${AppUtils.formatDateTime(session.startsAt)}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Tap any status button below to manually override attendance.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 16),
                      if (_entries.isEmpty)
                        const EmptyState(
                          icon: Icons.groups_outlined,
                          title: 'No enrolled students',
                          subtitle:
                              'Students enrolled in this class will appear here.',
                        )
                      else
                        ..._entries.map((entry) {
                          final status = entry.effectiveStatus;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                entry.student.fullName,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 15,
                                                ),
                                              ),
                                              Text(
                                                'Roll: ${entry.student.rollNumber ?? 'N/A'}',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                  color: theme.colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        StatusBadge(status: status, compact: true),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    SegmentedButton<AttendanceStatus>(
                                      segments: AttendanceStatus.values
                                          .map(
                                            (s) => ButtonSegment<AttendanceStatus>(
                                              value: s,
                                              label: Text(s.label),
                                            ),
                                          )
                                          .toList(),
                                      selected: {status},
                                      onSelectionChanged: (sel) {
                                        final picked = sel.first;
                                        if (picked != status) {
                                          _changeStatus(entry, picked);
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }),
                    ],
                  ),
      ),
    );
  }
}
