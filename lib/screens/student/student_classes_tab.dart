import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../services/reminder_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

/// Student My Classes tab: join classes via 6-character code and view per-class attendance %.
class StudentClassesTab extends StatelessWidget {
  const StudentClassesTab({super.key});

  @override
  Widget build(BuildContext context) {
    final studentId = context.watch<AuthProvider>().profile?.id;
    final student = context.watch<StudentProvider>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Classes'),
        actions: [
          IconButton(
            tooltip: 'Join Class',
            icon: const Icon(Icons.add_circle_outline_rounded),
            onPressed: studentId == null
                ? null
                : () => _showJoinClassDialog(context, studentId),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: studentId == null
            ? null
            : () => _showJoinClassDialog(context, studentId),
        icon: const Icon(Icons.group_add_rounded),
        label: const Text('Join Class'),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (studentId != null) {
            await student.loadAll(studentId);
          }
        },
        child: student.isLoading && student.classes.isEmpty
            ? const LoadingSkeletonList()
            : student.classes.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 60),
                      EmptyState(
                        icon: Icons.menu_book_outlined,
                        title: 'No joined classes yet',
                        subtitle:
                            'Enter the 6-character class code provided by your teacher to enroll.',
                        actionLabel: 'Join a Class',
                        onAction: studentId == null
                            ? null
                            : () => _showJoinClassDialog(context, studentId),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                    itemCount: student.classes.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final cls = student.classes[index];
                      final pct = cls.attendancePercentage ?? 100.0;
                      final isLow = pct < AppConstants.lowAttendanceThreshold;
                      final accent =
                          isLow ? AppTheme.absentColor : AppTheme.presentColor;

                      return Card(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => context.push(
                            '/student/class/${cls.id}',
                            extra: cls,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        gradient: AppTheme.studentGradient,
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: Center(
                                        child: Text(
                                          cls.name.isNotEmpty
                                              ? cls.name[0].toUpperCase()
                                              : 'C',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 19,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            cls.name,
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '${cls.subject}${cls.teacherName != null ? ' • ${cls.teacherName}' : ''}',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              color: theme
                                                  .colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          '${pct.toStringAsFixed(1)}%',
                                          style: theme.textTheme.titleLarge
                                              ?.copyWith(
                                            fontWeight: FontWeight.w900,
                                            color: accent,
                                          ),
                                        ),
                                        Text(
                                          'Attendance',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            color: theme
                                                .colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    minHeight: 7,
                                    value: (pct / 100).clamp(0.0, 1.0),
                                    backgroundColor:
                                        accent.withValues(alpha: 0.14),
                                    valueColor:
                                        AlwaysStoppedAnimation<Color>(accent),
                                  ),
                                ),
                                const SizedBox(height: 10),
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
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      cls.hasSchedule
                                          ? cls.scheduleSummary
                                          : 'Class Code: ${cls.classCode}',
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const Icon(
                                      Icons.chevron_right_rounded,
                                      size: 18,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
      ),
    );
  }

  Future<void> _showJoinClassDialog(
    BuildContext context,
    String studentId,
  ) async {
    final codeCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Join a Class'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Enter the 6-character join code shared by your teacher.',
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: codeCtrl,
                textCapitalization: TextCapitalization.characters,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: 'Class Code',
                  hintText: 'e.g. A7B9K2',
                  prefixIcon: Icon(Icons.key_rounded),
                ),
                validator: (value) {
                  final v = value?.trim() ?? '';
                  if (v.length != 6) {
                    return 'Enter a 6-character class code';
                  }
                  return null;
                },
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
            style: FilledButton.styleFrom(minimumSize: const Size(100, 42)),
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.of(ctx).pop(true);
              }
            },
            child: const Text('Join'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final student = context.read<StudentProvider>();
      final joined = await student.joinClass(
        studentId: studentId,
        classCode: codeCtrl.text,
      );
      if (joined != null && context.mounted) {
        await ReminderService.instance.syncStudentReminders(
          userId: studentId,
          classes: student.classes,
          requestPermissionsIfNeeded: true,
        );
      }
      if (context.mounted) {
        AppUtils.showSnackBar(
          context,
          joined != null
              ? 'Joined "${joined.name}"!'
              : (student.errorMessage ?? 'Could not join class.'),
          isSuccess: joined != null,
          isError: joined == null,
        );
      }
    }

    codeCtrl.dispose();
  }
}
