import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../models/enrollment.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';

/// Displays class metadata, join code, enrolled students, and quick actions.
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

  @override
  void initState() {
    super.initState();
    _studentsFuture =
        context.read<TeacherProvider>().fetchClassStudents(widget.classId);
  }

  void _reload() {
    setState(() {
      _studentsFuture =
          context.read<TeacherProvider>().fetchClassStudents(widget.classId);
    });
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
    final cls = widget.classroom ??
        teacher.classes.where((c) => c.id == widget.classId).firstOrNull;
    final theme = Theme.of(context);

    if (cls == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Class Details')),
        body: const EmptyState(
          icon: Icons.error_outline,
          title: 'Class not found',
          subtitle: 'Return to Classes and select a valid class.',
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(cls.name),
        actions: [
          IconButton(
            tooltip: 'Delete class',
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () => _confirmDelete(cls),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => _reload(),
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
                    cls.subject,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    cls.name,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'JOIN CODE',
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.78),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                  Text(
                                    cls.classCode,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 2.2,
                                    ),
                                  ),
                                ],
                              ),
                              IconButton(
                                tooltip: 'Copy join code',
                                icon: const Icon(
                                  Icons.copy_rounded,
                                  color: Colors.white,
                                ),
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: cls.classCode),
                                  );
                                  AppUtils.showSnackBar(
                                    context,
                                    'Join code ${cls.classCode} copied!',
                                    isSuccess: true,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: AppTheme.primaryColor,
                    ),
                    onPressed: () => context.push(
                      '/teacher/start-attendance?classId=${cls.id}',
                    ),
                    icon: const Icon(Icons.qr_code_2_rounded),
                    label: const Text('Start Attendance for This Class'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Text(
              'Enrolled Students',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 10),
            FutureBuilder<List<Enrollment>>(
              future: _studentsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const LoadingSkeletonList(itemCount: 3, itemHeight: 70);
                }
                if (snapshot.hasError) {
                  return EmptyState(
                    icon: Icons.error_outline_rounded,
                    title: 'Could not load students',
                    subtitle: AppUtils.extractErrorMessage(snapshot.error!),
                    actionLabel: 'Retry',
                    onAction: _reload,
                  );
                }

                final enrollments = snapshot.data ?? [];
                if (enrollments.isEmpty) {
                  return EmptyState(
                    icon: Icons.group_add_outlined,
                    title: 'No students enrolled yet',
                    subtitle:
                        'Share class code ${cls.classCode} with your students so they can join.',
                  );
                }

                return Column(
                  children: enrollments.map((enrollment) {
                    final student = enrollment.student;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Card(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor:
                                AppTheme.secondaryColor.withValues(alpha: 0.14),
                            child: Text(
                              (student?.fullName.isNotEmpty ?? false)
                                  ? student!.fullName[0].toUpperCase()
                                  : 'S',
                              style: const TextStyle(
                                color: AppTheme.secondaryColor,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          title: Text(
                            student?.fullName ?? 'Student',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            'Roll: ${student?.rollNumber ?? 'N/A'} • ${student?.email ?? ''}',
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
