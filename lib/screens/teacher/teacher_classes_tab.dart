import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

/// Teacher Classes tab: create classes, view join codes, and open class details.
class TeacherClassesTab extends StatelessWidget {
  const TeacherClassesTab({super.key});

  @override
  Widget build(BuildContext context) {
    final teacherId = context.watch<AuthProvider>().profile?.id;
    final teacher = context.watch<TeacherProvider>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Classes'),
        actions: [
          IconButton(
            tooltip: 'Create Class',
            icon: const Icon(Icons.add_circle_outline_rounded),
            onPressed: teacherId == null
                ? null
                : () => _showCreateClassDialog(context, teacherId),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: teacherId == null
            ? null
            : () => _showCreateClassDialog(context, teacherId),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Class'),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (teacherId != null) {
            await teacher.loadClasses(teacherId);
          }
        },
        child: teacher.isLoadingClasses && teacher.classes.isEmpty
            ? const LoadingSkeletonList()
            : teacher.classes.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 60),
                      EmptyState(
                        icon: Icons.class_outlined,
                        title: 'No classes created yet',
                        subtitle:
                            'Create a class to receive a unique 6-character join code to share with students.',
                        actionLabel: 'Create Class',
                        onAction: teacherId == null
                            ? null
                            : () => _showCreateClassDialog(context, teacherId),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                    itemCount: teacher.classes.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final cls = teacher.classes[index];
                      return Card(
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => context.push(
                            '/teacher/class/${cls.id}',
                            extra: cls,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                Container(
                                  width: 52,
                                  height: 52,
                                  decoration: BoxDecoration(
                                    gradient: AppTheme.teacherGradient,
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Center(
                                    child: Text(
                                      cls.name.isNotEmpty
                                          ? cls.name[0].toUpperCase()
                                          : 'C',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 20,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 14),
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
                                      const SizedBox(height: 2),
                                      Text(
                                        cls.subject,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          _PillChip(
                                            icon: Icons.groups_outlined,
                                            label: '${cls.enrolledCount} students',
                                          ),
                                          InkWell(
                                            onTap: () {
                                              Clipboard.setData(
                                                ClipboardData(text: cls.classCode),
                                              );
                                              AppUtils.showSnackBar(
                                                context,
                                                'Class code ${cls.classCode} copied!',
                                                isSuccess: true,
                                              );
                                            },
                                            child: _PillChip(
                                              icon: Icons.copy_rounded,
                                              label: 'Code: ${cls.classCode}',
                                              highlight: true,
                                            ),
                                          ),
                                          if (cls.hasSchedule)
                                            _PillChip(
                                              icon: Icons.schedule_rounded,
                                              label: cls.scheduleSummary,
                                            ),
                                          if (cls.attendanceMaxMarks != null)
                                            _PillChip(
                                              icon: Icons.grade_outlined,
                                              label:
                                                  'Marks: ${Classroom.formatCompactNumber(cls.attendanceMaxMarks!)}',
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const Icon(Icons.chevron_right_rounded),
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

  Future<void> _showCreateClassDialog(
    BuildContext context,
    String teacherId,
  ) async {
    final nameCtrl = TextEditingController();
    final subjectCtrl = TextEditingController();
    final maxMarksCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final selectedDays = <int>{1, 3, 5};
    TimeOfDay startTime = const TimeOfDay(hour: 9, minute: 0);
    TimeOfDay endTime = const TimeOfDay(hour: 10, minute: 0);
    String? scheduleError;

    String formatDbTime(TimeOfDay t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final startMins = startTime.hour * 60 + startTime.minute;
          final endMins = endTime.hour * 60 + endTime.minute;
          final validTime = endMins > startMins;

          return AlertDialog(
            title: const Text('Create New Class'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      controller: nameCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Class Name',
                        hintText: 'e.g. CS-301 Section A',
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Class name is required'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: subjectCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Subject',
                        hintText: 'e.g. Data Structures',
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Subject is required'
                          : null,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Class Days',
                      style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: Classroom.weekdayShortLabels.entries.map((e) {
                        final isSelected = selectedDays.contains(e.key);
                        return FilterChip(
                          label: Text(e.value),
                          selected: isSelected,
                          onSelected: (val) {
                            setDialogState(() {
                              scheduleError = null;
                              if (val) {
                                selectedDays.add(e.key);
                              } else {
                                selectedDays.remove(e.key);
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showTimePicker(
                                context: ctx,
                                initialTime: startTime,
                              );
                              if (picked != null) {
                                setDialogState(() {
                                  startTime = picked;
                                  scheduleError = null;
                                });
                              }
                            },
                            icon: const Icon(Icons.schedule_rounded, size: 18),
                            label: Text('Start\n${startTime.format(ctx)}'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final picked = await showTimePicker(
                                context: ctx,
                                initialTime: endTime,
                              );
                              if (picked != null) {
                                setDialogState(() {
                                  endTime = picked;
                                  scheduleError = null;
                                });
                              }
                            },
                            icon: const Icon(Icons.schedule_outlined, size: 18),
                            label: Text('End\n${endTime.format(ctx)}'),
                          ),
                        ),
                      ],
                    ),
                    if (scheduleError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        scheduleError!,
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: maxMarksCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Attendance marks (out of)',
                        hintText: 'Optional, e.g. 5 or 10',
                      ),
                      validator: (v) {
                        final raw = v?.trim() ?? '';
                        if (raw.isEmpty) return null;
                        final parsed = double.tryParse(raw);
                        if (parsed == null || parsed <= 0 || parsed > 1000) {
                          return 'Enter a valid positive number';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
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
                  final fieldsOk = formKey.currentState?.validate() ?? false;
                  if (selectedDays.isEmpty) {
                    setDialogState(() {
                      scheduleError = 'Select at least one day.';
                    });
                    return;
                  }
                  if (!validTime) {
                    setDialogState(() {
                      scheduleError = 'End time must be after start time.';
                    });
                    return;
                  }
                  if (fieldsOk) {
                    Navigator.of(ctx).pop(true);
                  }
                },
                child: const Text('Create'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true && context.mounted) {
      final teacher = context.read<TeacherProvider>();
      final sortedDays = selectedDays.toList()..sort();
      final rawMarks = maxMarksCtrl.text.trim();
      final maxMarks = rawMarks.isEmpty ? null : double.tryParse(rawMarks);
      final created = await teacher.createClass(
        teacherId: teacherId,
        name: nameCtrl.text,
        subject: subjectCtrl.text,
        daysOfWeek: sortedDays,
        startTime: formatDbTime(startTime),
        endTime: formatDbTime(endTime),
        attendanceMaxMarks: maxMarks,
      );
      if (context.mounted) {
        AppUtils.showSnackBar(
          context,
          created != null
              ? 'Class "${created.name}" created! Join code: ${created.classCode}'
              : (teacher.errorMessage ?? 'Could not create class.'),
          isSuccess: created != null,
          isError: created == null,
        );
      }
    }

    nameCtrl.dispose();
    subjectCtrl.dispose();
    maxMarksCtrl.dispose();
  }
}

class _PillChip extends StatelessWidget {
  const _PillChip({
    required this.icon,
    required this.label,
    this.highlight = false,
  });

  final IconData icon;
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = highlight
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: highlight ? 0.12 : 0.08),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
